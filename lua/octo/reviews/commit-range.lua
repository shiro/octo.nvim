---Multi-line review comments in a commit-level review.
---
---GitHub cannot anchor a line range to a single commit of a PR: the thread mutations
---(addPullRequestReviewThread, addPullRequestReview's threads) take startLine/line with
---no commit argument and always target the PR's diff (merge base..head), and the only
---commit-anchored mutation (the deprecated addPullRequestReviewComment with commitOID)
---takes a single diff position. REST POST /pulls/{n}/comments does take a commit_id
---with start_line/line, but it has no review argument, so it cannot add the comment to
---the viewer's pending review.
---
---So a range selected while reviewing one commit is mapped onto the PR's diff instead:
---each selected line must exist unchanged on the same side of the PR's diff (RIGHT: the
---file at the commit vs at the PR head; LEFT: the file at the commit's parent vs at the
---PR's merge base), and the mapped range must lie within one hunk of the PR's diff.
---The thread is then created with addPullRequestReviewThread in the pending review, at
---the mapped lines. Its originalCommit is the PR head, not the commit, so the review
---remembers where it was made (`Review.commit_anchors`) to show it in that commit view.

local config = require "octo.config"
local utils = require "octo.utils"

local M = {}

M.MSG_CHANGED = "Can't place this multi-line comment: the selected lines were changed later in the PR, "
  .. "and GitHub only takes comment ranges on the PR's diff. Comment on one line, or review the whole PR"
M.MSG_NOT_IN_DIFF = "Can't place this multi-line comment: the selected lines are not part of the PR's diff, "
  .. "and GitHub only takes comment ranges there. Comment on one line, or review the whole PR"
M.MSG_UNAVAILABLE =
  "Can't place this multi-line comment: failed to load the PR's diff to map the selected lines onto it"

---Map the lines `line1..line2` of `src` onto `dst`, the same file at another revision.
---Every line must be unchanged between the two, and the lines must stay contiguous
---(nothing inserted between them), so the range covers the same text in `dst`.
---@param src string[]
---@param dst string[]
---@param line1 integer
---@param line2 integer
---@return integer? start_line, integer? end_line nil when a line changed or the range split
function M.map_lines(src, dst, line1, line2)
  if line1 < 1 or line2 < line1 or line2 > #src then
    return nil
  end
  local a = table.concat(src, "\n") .. "\n"
  local b = table.concat(dst, "\n") .. "\n"
  ---@type [integer, integer, integer, integer][]
  local hunks = vim.diff(a, b, { result_type = "indices" }) --[[@as [integer, integer, integer, integer][] ]]

  ---@param l integer
  ---@return integer?
  local function map(l)
    local offset = 0
    for _, h in ipairs(hunks) do
      local start_a, count_a, _, count_b = h[1], h[2], h[3], h[4]
      if count_a > 0 and l >= start_a and l < start_a + count_a then
        return nil -- changed (or deleted) in dst
      end
      -- a pure insertion (count_a == 0) goes after line start_a
      local before = (count_a == 0 and start_a < l) or (count_a > 0 and start_a + count_a - 1 < l)
      if before then
        offset = offset + count_b - count_a
      end
    end
    return l + offset
  end

  local first = map(line1)
  if not first then
    return nil
  end
  for l = line1 + 1, line2 do
    local mapped = map(l)
    if mapped ~= first + (l - line1) then
      return nil
    end
  end
  for l = line1, line2 do
    if src[l] ~= dst[first + (l - line1)] then
      return nil
    end
  end
  return first, first + (line2 - line1)
end

---Map a range selected in a commit view onto the PR's diff.
---@param src string[] the file on the selected side of the commit view
---@param dst string[] the file on the same side of the PR's diff
---@param dst_ranges [integer, integer][] commentable line ranges of that side of the PR's diff
---@param line1 integer
---@param line2 integer
---@return integer? start_line, integer|string end_line_or_error mapped lines, or nil and a message
function M.map_range(src, dst, dst_ranges, line1, line2)
  local first, last = M.map_lines(src, dst, line1, line2)
  if not first or not last then
    return nil, M.MSG_CHANGED
  end
  for _, range in ipairs(dst_ranges or {}) do
    if range[1] <= first and range[2] >= last then
      return first, last
    end
  end
  return nil, M.MSG_NOT_IN_DIFF
end

---Run `fetch(done)` and wait (bounded by `timeout`) for it to call `done(value)`.
---@generic T
---@param fetch fun(done: fun(value: T))
---@return T?
local function wait_for(fetch)
  local result ---@type any
  local finished = false
  fetch(function(value)
    result = value
    finished = true
  end)
  vim.wait(config.values.timeout, function()
    return finished
  end, 10)
  return result
end

---The PR's changed files (as returned by PullRequest:get_changed_files) by path, and
---the file contents fetched so far, cached on the review per PR head.
---@param review Review
local function pr_cache(review)
  local pr = review.pull_request
  local cache = review.commit_range_cache
  if not cache or cache.head ~= pr.right.commit then
    cache = { head = pr.right.commit, contents = {} }
    review.commit_range_cache = cache
  end
  if not cache.files then
    local files = wait_for(function(done)
      pr:get_changed_files(done)
    end)
    if files then
      cache.files = {}
      for _, f in ipairs(files) do
        cache.files[f.path] = f
      end
    end
  end
  return cache
end

---@param review Review
---@param cache table
---@param side "LEFT"|"RIGHT"
---@param path string
---@return string[]?
local function pr_file_lines(review, cache, side, path)
  local pr = review.pull_request
  local key = side .. ":" .. path
  if cache.contents[key] == nil then
    local commit = side == "RIGHT" and pr.right.commit or pr.left.commit
    local is_local = side == "RIGHT" and pr.local_right or pr.local_left
    cache.contents[key] = wait_for(function(done)
      if is_local then
        utils.get_file_at_commit(path, commit, done)
      else
        utils.get_file_contents(pr.repo, commit, path, done)
      end
    end) or false
  end
  return cache.contents[key] or nil
end

---Where a range selected in a commit view goes in the PR's diff.
---@param review Review
---@param file FileEntry the file of the commit view
---@param side "LEFT"|"RIGHT"
---@param line1 integer
---@param line2 integer
---@return { path: string, side: string, start_line: integer, line: integer }? target
---@return string? err message for the user when the range can't be placed
function M.resolve(review, file, side, line1, line2)
  local src = side == "RIGHT" and file.right_lines or file.left_lines
  local cache = pr_cache(review)
  if not cache.files or not src or #src == 0 then
    return nil, M.MSG_UNAVAILABLE
  end
  -- the file at the commit is the file at the PR head when nothing renamed it since
  local pr_file = cache.files[file.path]
  if not pr_file then
    return nil, M.MSG_NOT_IN_DIFF
  end
  local dst_path = pr_file.path
  if side == "LEFT" and pr_file.status == "R" and pr_file.previous_path then
    dst_path = pr_file.previous_path
  end
  local dst_ranges = side == "RIGHT" and pr_file.right_comment_ranges or pr_file.left_comment_ranges
  if not dst_ranges then
    return nil, M.MSG_NOT_IN_DIFF
  end
  local dst = pr_file_lines(review, cache, side, dst_path)
  if not dst then
    return nil, M.MSG_UNAVAILABLE
  end
  local first, last = M.map_range(src, dst, dst_ranges, line1, line2)
  if not first then
    return nil, last --[[@as string]]
  end
  return {
    path = pr_file.path,
    side = side,
    start_line = first,
    line = last --[[@as integer]],
  }
end

---@class octo.CommitAnchor
---@field commit string the commit view (layout.right.commit) the thread was made in
---@field startLine integer
---@field line integer

---Lines a thread is shown on in the commit view of `commit`, when it was created there
---through a mapped range (its own lines are on the PR's diff).
---@param thread octo.ReviewThread
---@param commit string?
---@return octo.CommitAnchor?
function M.anchor(thread, commit)
  local anchor = thread.commitAnchor
  if anchor and commit and anchor.commit == commit then
    return anchor
  end
end

return M
