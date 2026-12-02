---Delete a whole review thread. GitHub has no "delete thread" mutation: a thread
---disappears once all of its comments are deleted, so this deletes them one by one
---with deletePullRequestReviewComment, replies first and the root comment last.
local gh = require "octo.gh"
local mutations = require "octo.gh.mutations"
local utils = require "octo.utils"
local vim = vim

local M = {}

---@class octo.DeleteThreadTarget
---@field thread octo.ReviewThread
---@field bufnr integer buffer the action was triggered from
---@field kind "diff"|"popup"|"thread_buffer"|"pull_request"

---@param id string?
---@param ... octo.ReviewThread[]? thread lists to search, in order
---@return octo.ReviewThread?
local function find_thread_by_id(id, ...)
  if not id then
    return
  end
  for i = 1, select("#", ...) do
    for _, thread in ipairs(select(i, ...) or {}) do
      if thread.id == id then
        return thread
      end
    end
  end
end

---Resolve the review thread under the cursor of `bufnr`
---  - review diff buffer: the thread placed on the cursor line, on this buffer's side
---  - thread popup / review thread buffer / PR conversation buffer: the thread whose
---    OCTO_THREAD_NS region holds the cursor
---@param bufnr integer
---@param line integer 1-based cursor line
---@return octo.DeleteThreadTarget? target
---@return string? err why no thread could be resolved
function M.resolve_thread(bufnr, line)
  local reviews = require "octo.reviews"
  local review = reviews.get_current_review()

  local split, path = utils.get_split_and_path(bufnr)
  if split and path then
    if not review then
      return nil, "No review in progress"
    end
    local threads = require("octo.reviews.thread-panel").threads_at_line(review, bufnr, line)
    if #threads == 0 then
      return nil, "No review thread on this line"
    elseif #threads > 1 then
      return nil,
        string.format("%d review threads on this line, open them and delete the one under the cursor", #threads)
    end
    return { thread = threads[1], bufnr = bufnr, kind = "diff" }
  end

  local buffer = octo_buffers[bufnr]
  if not buffer then
    return nil, "Not in an Octo buffer"
  end
  local metadata = buffer:get_thread_at_line(line)
  if not metadata and not buffer:isPullRequest() and vim.tbl_count(buffer.threadsMetadata) == 1 then
    -- a popup/thread buffer showing a single thread: the cursor may still be on the
    -- blank lines above its region (where a popup opens), the thread is unambiguous
    metadata = vim.tbl_values(buffer.threadsMetadata)[1]
  end
  if not metadata then
    return nil, "The cursor does not seem to be located at any review thread"
  end

  local popup = require("octo.ui.comment-popup").get(bufnr)
  local kind ---@type "popup"|"thread_buffer"|"pull_request"
  if popup then
    kind = "popup"
  elseif buffer:isPullRequest() then
    kind = "pull_request"
  else
    kind = "thread_buffer"
  end

  -- review.threads first: it is refreshed after every save (e.g. a reply added in
  -- the popup), while popup.threads is the snapshot the popup was opened with
  local thread = find_thread_by_id(
    metadata.threadId,
    review and vim.tbl_values(review.threads),
    popup and popup.threads,
    buffer:isPullRequest() and buffer.node.reviewThreads and buffer.node.reviewThreads.nodes or nil
  )
  if not thread then
    return nil, "Cannot find the review thread under the cursor"
  end
  return { thread = thread, bufnr = bufnr, kind = kind }
end

---@class octo.DeleteThreadPlan
---@field ids string[] comment ids in deletion order (replies first, root comment last)
---@field pending integer number of pending comments among them

---Comments to delete for `thread`, newest first, or why the thread cannot be deleted
---@param thread octo.ReviewThread
---@return octo.DeleteThreadPlan? plan
---@return string? err
function M.plan(thread)
  if thread.id == -1 then
    return nil, "This review thread has not been saved yet"
  end
  local comments = thread.comments and thread.comments.nodes or {}
  if #comments == 0 then
    return nil, "This review thread has no comments"
  end

  local forbidden = {} ---@type string[]
  for _, comment in ipairs(comments) do
    if comment.viewerCanDelete ~= true or comment.id == -1 then
      local author = comment.author ~= vim.NIL and comment.author and comment.author.login or "ghost"
      if not vim.tbl_contains(forbidden, author) then
        table.insert(forbidden, author)
      end
    end
  end
  if #forbidden > 0 then
    return nil,
      string.format(
        "Cannot delete this review thread: you are not allowed to delete comments by %s",
        table.concat(
          vim.tbl_map(function(login)
            return "@" .. login
          end, forbidden),
          ", "
        )
      )
  end

  local plan = { ids = {}, pending = 0 } ---@type octo.DeleteThreadPlan
  for i = #comments, 1, -1 do
    local comment = comments[i]
    table.insert(plan.ids, comment.id)
    if comment.state == "PENDING" then
      plan.pending = plan.pending + 1
    end
  end
  return plan
end

---Confirmation prompt shown before deleting
---@param plan octo.DeleteThreadPlan
---@return string
function M.confirm_message(plan)
  local count = #plan.ids
  local msg = string.format("Delete review thread? %d comment%s will be deleted", count, count == 1 and "" or "s")
  if plan.pending > 0 then
    msg = msg .. string.format(" (%d pending)", plan.pending)
  end
  return msg
end

---Delete the comments one after the other, stopping at the first failure
---@param ids string[]
---@param on_done fun(resp: table?, deleted: integer, err: string?)
---  resp: decoded response of the last successful deletion
function M.delete_comments(ids, on_done)
  local last_resp ---@type table?
  local function step(i)
    if i > #ids then
      on_done(last_resp, #ids)
      return
    end
    gh.api.graphql {
      query = mutations.delete_pull_request_review_comment,
      F = { input = { id = ids[i] } },
      opts = {
        cb = gh.create_callback {
          success = function(output)
            local ok, resp = pcall(vim.json.decode, output)
            if not ok or type(resp) ~= "table" or resp.errors then
              on_done(last_resp, i - 1, ok and type(resp) == "table" and vim.inspect(resp.errors) or output)
              return
            end
            last_resp = resp
            step(i + 1)
          end,
          failure = function(stderr)
            on_done(last_resp, i - 1, stderr)
          end,
        },
      },
    }
  end
  step(1)
end

---Review threads in a deletePullRequestReviewComment response, nil when the
---response holds no review (GitHub removed the pending review with its last comment)
---@param resp table?
---@return octo.ReviewThread[]?
local function threads_from_response(resp)
  local data = resp and resp.data and resp.data.deletePullRequestReviewComment
  local review = data and data.pullRequestReview
  if review and review ~= vim.NIL and review.pullRequest then
    return review.pullRequest.reviewThreads.nodes
  end
end

---@param threads octo.ReviewThread[]
---@return boolean
local function has_pending_comment(threads)
  for _, thread in ipairs(threads) do
    for _, c in ipairs(thread.comments.nodes) do
      if c.state == "PENDING" then
        return true
      end
    end
  end
  return false
end

---Bring the current review (if any) up to date, the way delete_comment does: when
---the last pending comment is gone GitHub closes the pending review, so start a new one
---@param resp table?
---@param plan octo.DeleteThreadPlan
local function refresh_review(resp, plan)
  local review = require("octo.reviews").get_current_review()
  if not review then
    return
  end
  local threads = threads_from_response(resp)
  local review_was_deleted = review.id ~= -1 and plan.pending > 0 and not (threads and has_pending_comment(threads))
  if review_was_deleted then
    review:create(function(r)
      review.id = r.data.addPullRequestReview.pullRequestReview.id
      review:update_threads(r.data.addPullRequestReview.pullRequestReview.pullRequest.reviewThreads.nodes)
    end)
  elseif threads then
    review:update_threads(threads)
  else
    review:populate_threads(function(r)
      review:update_threads(r.data.repository.pullRequest.reviewThreads.nodes)
    end)
  end
end

---Drop the views that still show the deleted thread
---@param target octo.DeleteThreadTarget
local function refresh_views(target)
  -- this runs after the deletions returned: the buffer may be gone by now (popup
  -- closed, thread buffer replaced), and then there is no view left to refresh
  if not vim.api.nvim_buf_is_valid(target.bufnr) then
    return
  end
  if target.kind == "popup" then
    local popup = require("octo.ui.comment-popup").get(target.bufnr)
    if popup then
      if vim.api.nvim_get_current_buf() == target.bufnr then
        popup:close_and_restore()
      else
        popup:close()
      end
    end
  elseif target.kind == "thread_buffer" then
    local layout = require("octo.reviews").get_current_layout()
    local file = layout and layout:get_current_file()
    local split = string.match(vim.api.nvim_buf_get_name(target.bufnr), "octo://.+/review/[^/]+/threads/([^/]+)/.*")
    if file and split then
      require("octo.reviews.thread-panel").hide_thread_buffer(split, file)
      local file_win = file:get_win(split)
      if file_win and vim.api.nvim_win_is_valid(file_win) then
        vim.api.nvim_set_current_win(file_win)
      end
    end
    pcall(vim.api.nvim_buf_delete, target.bufnr, { force = true })
  elseif target.kind == "pull_request" then
    if vim.api.nvim_buf_is_valid(target.bufnr) then
      require("octo").load_buffer { bufnr = target.bufnr }
    end
  end
end

---Delete the review thread under the cursor after confirmation
function M.delete_thread_at_cursor()
  local bufnr = vim.api.nvim_get_current_buf()
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local target, err = M.resolve_thread(bufnr, line)
  if not target then
    utils.error(err)
    return
  end
  local plan, plan_err = M.plan(target.thread)
  if not plan then
    utils.error(plan_err)
    return
  end

  if vim.fn.confirm(M.confirm_message(plan), "&Yes\n&No\n&Cancel", 2) ~= 1 then
    return
  end

  M.delete_comments(plan.ids, function(resp, deleted, delete_err)
    if deleted == 0 then
      utils.error("Failed to delete review thread: " .. tostring(delete_err))
      return
    end
    if delete_err then
      utils.error(
        string.format("Deleted %d of %d comments of the review thread, then failed: %s", deleted, #plan.ids, delete_err)
      )
    else
      utils.info(string.format("Deleted review thread (%d comment%s)", deleted, deleted == 1 and "" or "s"))
    end
    refresh_review(resp, plan)
    refresh_views(target)
  end)
end

return M
