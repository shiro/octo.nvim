---@diagnostic disable
-- New review comments (add_review_comment / add_review_suggestion, normal and visual
-- mode) open their draft thread in the same popup as existing threads (show_threads)
-- instead of upstream's thread buffer in the alternative split. `:w` creates the
-- thread in the background; an untouched draft closes without a prompt and without
-- creating anything.
local config = require "octo.config"
local gh = require "octo.gh"
local mutations = require "octo.gh.mutations"
local reviews = require "octo.reviews"
local utils = require "octo.utils"
local comment_popup = require "octo.ui.comment-popup"
local eq = assert.are.same

local DIFF_HUNK = "@@ -1,3 +1,8 @@\n a\n b\n+c\n+d\n+e\n+f\n+g"

---@param bufnr integer
---@param text string
---@return integer? 1-based line
local function find_line(bufnr, text)
  for i, l in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
    if l == text then
      return i
    end
  end
end

---@param keys string
local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
end

---The thread GitHub returns for the created comment
local function created_thread(body, start_line, line)
  return {
    id = "T9",
    path = "foo.lua",
    diffSide = "RIGHT",
    line = line,
    startLine = start_line,
    originalLine = line,
    originalStartLine = start_line,
    isOutdated = false,
    isResolved = false,
    isCollapsed = false,
    resolvedBy = vim.NIL,
    comments = {
      nodes = {
        {
          id = "C9",
          body = body,
          state = "PENDING",
          author = { login = "me" },
          authorAssociation = "OWNER",
          viewerDidAuthor = true,
          viewerCanUpdate = true,
          viewerCanDelete = true,
          createdAt = "2026-01-01T00:00:00Z",
          lastEditedAt = vim.NIL,
          url = "https://github.com/owner/repo/pull/1#discussion_r900",
          replyTo = vim.NIL,
          originalCommit = { oid = "rightsha", abbreviatedOid = "rightsh" },
          commit = { oid = "rightsha", abbreviatedOid = "rightsh" },
          diffHunk = DIFF_HUNK,
          pullRequestReview = { id = "R1" },
          reactionGroups = {},
        },
      },
    },
  }
end

local function respond_new_thread(call, body, start_line, line)
  local t = created_thread(body, start_line, line)
  call.opts.cb(
    vim.json.encode {
      data = {
        addPullRequestReviewThread = {
          thread = {
            id = t.id,
            comments = { nodes = t.comments.nodes },
            pullRequest = { reviewThreads = { nodes = { t } } },
          },
        },
      },
    },
    ""
  )
end

describe("a new review comment", function()
  local orig_graphql = gh.api.graphql
  local orig_get_current_review = reviews.get_current_review
  local orig_confirm = vim.fn.confirm
  local orig_error, orig_info = utils.error, utils.info
  local calls, errors, infos, confirms, review, file, diff_win, signs_placed

  before_each(function()
    config.values = config.get_default_values()
    calls, errors, infos, confirms, signs_placed = {}, {}, {}, {}, 0
    -- mutations stay in flight until the test fires their callback
    gh.api.graphql = function(opts)
      table.insert(calls, opts)
    end
    utils.error = function(msg)
      table.insert(errors, msg)
    end
    utils.info = function(msg)
      table.insert(infos, msg)
    end
    vim.fn.confirm = function(msg)
      table.insert(confirms, msg)
      return 2
    end

    -- the RIGHT diff buffer: lines 1..8, the hunk covers all of them
    vim.cmd "new"
    diff_win = vim.api.nvim_get_current_win()
    local diff_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(diff_buf, 0, -1, false, { "a", "b", "c", "d", "e", "f", "g", "h" })
    vim.api.nvim_buf_set_var(diff_buf, "octo_diff_props", { split = "RIGHT", path = "foo.lua" })

    file = {
      path = "foo.lua",
      status = "M",
      pull_request = { repo = "owner/repo", number = 1 },
      right_bufid = diff_buf,
      right_comment_ranges = { { 1, 8 } },
      left_comment_ranges = { { 1, 3 } },
      diffhunks = { DIFF_HUNK },
      place_signs = function()
        signs_placed = signs_placed + 1
      end,
    }
    local rev = function(sha)
      return {
        commit = sha,
        abbrev = function()
          return sha:sub(1, 7)
        end,
      }
    end
    review = setmetatable({
      id = "R1",
      threads = {},
      pull_request = { left = { commit = "leftsha" }, right = { commit = "rightsha" } },
      layout = {
        left = rev "leftsha",
        right = rev "rightsha",
        file_panel = { render = function() end, redraw = function() end },
        get_current_file = function()
          return file
        end,
        ensure_layout = function() end,
        on_win_leave = function() end,
      },
    }, reviews.Review)
    reviews.get_current_review = function()
      return review
    end
    OctoLastCmdOpts = nil
  end)

  after_each(function()
    gh.api.graphql = orig_graphql
    reviews.get_current_review = orig_get_current_review
    vim.fn.confirm = orig_confirm
    utils.error, utils.info = orig_error, orig_info
    vim.cmd "stopinsert"
    vim.cmd "silent! only!"
    vim.cmd "silent! %bwipeout!"
  end)

  ---@return CommentPopup
  local function current_popup()
    return assert(comment_popup.get(), "no popup in the current window")
  end

  ---Type `text` over the draft body, as a user would from where the popup put the cursor
  local function type_body(text)
    vim.cmd "stopinsert"
    vim.api.nvim_set_current_line(text)
  end

  it("opens a draft in a popup at the commented line, cursor on the body", function()
    vim.api.nvim_win_set_cursor(diff_win, { 4, 0 })
    reviews.add_review_comment(false)
    eq({}, errors)

    local popup = current_popup()
    eq(popup.winid, vim.api.nvim_get_current_win())
    eq("win", vim.api.nvim_win_get_config(popup.winid).relative)
    eq(diff_win, popup.orig_win)
    eq(popup, file.current_popup)
    assert.matches("^octo://owner/repo/review/popup/threads/RIGHT/foo.lua:4", vim.api.nvim_buf_get_name(popup.bufnr))
    eq("acwrite", vim.bo[popup.bufnr].buftype)
    eq("wipe", vim.bo[popup.bufnr].bufhidden)
    eq(false, vim.bo[popup.bufnr].modified)

    -- one new thread / one new comment, carrying the position for do_add_new_thread
    local buffer = popup.octo_buffer
    assert.is_true(buffer:isReviewThread())
    local threads = vim.tbl_values(buffer.threadsMetadata)
    eq(1, #threads)
    eq(-1, threads[1].threadId)
    eq("R1", threads[1].reviewId)
    eq(4, threads[1].line)
    eq(1, #buffer.commentsMetadata)
    local metadata = buffer.commentsMetadata[1]
    eq(-1, metadata.id)
    eq("PullRequestReviewComment", metadata.kind)
    eq("RIGHT", metadata.diffSide)
    eq("foo.lua", metadata.path)
    eq(4, metadata.snippetStartLine)
    eq(4, metadata.snippetEndLine)

    -- cursor on the (blank) body, the last comment line, ready to type
    local cursor = vim.api.nvim_win_get_cursor(popup.winid)
    eq(vim.api.nvim_buf_line_count(popup.bufnr) - 1, cursor[1])
    eq(" ", vim.api.nvim_buf_get_lines(popup.bufnr, cursor[1] - 1, cursor[1], false)[1])
  end)

  it("creates the thread on :w, and closing right after the save never errors", function()
    vim.api.nvim_win_set_cursor(diff_win, { 4, 0 })
    reviews.add_review_comment(false)
    local popup = current_popup()
    local bufnr = popup.bufnr
    type_body "new comment"
    vim.cmd "write"
    eq({}, errors)
    eq(1, #calls)
    eq(mutations.add_pull_request_review_thread, calls[1].query)
    eq({
      pullRequestReviewId = "R1",
      body = "new comment",
      path = "foo.lua",
      side = "RIGHT",
      line = 4,
    }, calls[1].F.input)
    eq(false, vim.bo[bufnr].modified)

    -- the save is in flight: the popup closes without a prompt, back to the diff
    press "<esc>"
    eq({}, confirms)
    eq(false, vim.api.nvim_buf_is_valid(bufnr))
    eq(diff_win, vim.api.nvim_get_current_win())
    eq({ 4, 0 }, vim.api.nvim_win_get_cursor(diff_win))

    assert.has_no.errors(function()
      respond_new_thread(calls[1], "new comment", 4, 4)
    end)
    eq({}, errors)
    -- the new thread is known to the review (signs, file panel, ]t)
    eq("new comment", review.threads.T9.comments.nodes[1].body)
    assert.is_true(signs_placed > 0)
    local thread_panel = require "octo.reviews.thread-panel"
    eq(1, #thread_panel.threads_at_line(review, file.right_bufid, 4))
    local file_panel = require "octo.reviews.file-panel"
    eq({ 4 }, file_panel.thread_lines_for_buffer(file.right_bufid))
  end)

  it("keeps working when the popup stays open after the save", function()
    vim.api.nvim_win_set_cursor(diff_win, { 4, 0 })
    reviews.add_review_comment(false)
    local popup = current_popup()
    type_body "stays open"
    vim.cmd "write"
    respond_new_thread(calls[1], "stays open", 4, 4)
    eq({}, errors)
    -- the popup's thread now has its GitHub id: a reply in it targets that thread
    local threads = vim.tbl_values(popup.octo_buffer.threadsMetadata)
    eq("T9", threads[1].threadId)
    eq("C9", threads[1].replyTo)
    eq("C9", popup.octo_buffer.commentsMetadata[1].id)
    press "q"
    eq({}, confirms)
    eq(diff_win, vim.api.nvim_get_current_win())
  end)

  it("discards an untouched draft silently", function()
    vim.api.nvim_win_set_cursor(diff_win, { 4, 0 })
    reviews.add_review_comment(false)
    local popup = current_popup()
    vim.cmd "stopinsert"
    press "<esc>"
    eq({}, confirms)
    eq(false, vim.api.nvim_buf_is_valid(popup.bufnr))
    eq(diff_win, vim.api.nvim_get_current_win())
    eq({}, calls)
    eq({}, review.threads)
  end)

  it("discards a draft whose text was typed and erased silently, also on focus change", function()
    vim.api.nvim_win_set_cursor(diff_win, { 4, 0 })
    reviews.add_review_comment(false)
    local popup = current_popup()
    type_body "oops"
    type_body ""
    assert.is_true(vim.bo[popup.bufnr].modified)
    eq(false, popup:has_unsaved_changes())
    vim.api.nvim_set_current_win(diff_win)
    eq(false, vim.api.nvim_buf_is_valid(popup.bufnr))
    eq({}, confirms)
    eq({}, calls)
  end)

  it("does not send a blank draft on :w", function()
    vim.api.nvim_win_set_cursor(diff_win, { 4, 0 })
    reviews.add_review_comment(false)
    type_body "oops"
    type_body ""
    vim.cmd "write"
    eq({}, calls)
    press "q"
    eq({}, confirms)
    eq(diff_win, vim.api.nvim_get_current_win())
  end)

  it("asks before discarding a draft with text", function()
    vim.api.nvim_win_set_cursor(diff_win, { 4, 0 })
    reviews.add_review_comment(false)
    local popup = current_popup()
    type_body "half written"
    press "<esc>"
    eq({ "Discard unsaved changes to the review comment?" }, confirms)
    eq(popup.winid, vim.api.nvim_get_current_win())
    -- and a focus change keeps it open
    vim.api.nvim_set_current_win(diff_win)
    assert.is_true(vim.api.nvim_win_is_valid(popup.winid))
    -- a second add_review_comment refocuses it instead of replacing it
    reviews.add_review_comment(false)
    eq(popup.winid, vim.api.nvim_get_current_win())
    eq(popup, file.current_popup)
    vim.fn.confirm = function()
      return 1
    end
    press "q"
    eq(false, vim.api.nvim_buf_is_valid(popup.bufnr))
    eq({}, calls)
  end)

  it("keeps the line range of a visual mode comment", function()
    vim.keymap.set("x", "<F7>", function()
      reviews.add_review_comment(false)
    end, { buffer = file.right_bufid })
    vim.api.nvim_win_set_cursor(diff_win, { 3, 0 })
    press "Vjj<F7>"
    eq({}, errors)
    local popup = current_popup()
    -- the visual selection does not leak into the popup
    assert.is_nil(vim.api.nvim_get_mode().mode:match "^[vV\22]")
    local metadata = popup.octo_buffer.commentsMetadata[1]
    eq(3, metadata.snippetStartLine)
    eq(5, metadata.snippetEndLine)
    assert.matches("foo.lua:3", vim.api.nvim_buf_get_name(popup.bufnr))

    type_body "range comment"
    vim.cmd "write"
    eq(1, #calls)
    eq({
      pullRequestReviewId = "R1",
      body = "range comment",
      path = "foo.lua",
      side = "RIGHT",
      startSide = "RIGHT",
      startLine = 3,
      line = 5,
    }, calls[1].F.input)
    press "<esc>"
    assert.has_no.errors(function()
      respond_new_thread(calls[1], "range comment", 3, 5)
    end)
    eq({}, errors)
    eq(diff_win, vim.api.nvim_get_current_win())
    eq(1, #require("octo.reviews.thread-panel").threads_at_line(review, file.right_bufid, 4))
  end)

  it("writes the suggestion template for a suggestion over a range", function()
    vim.keymap.set("x", "<F8>", function()
      reviews.add_review_comment(true)
    end, { buffer = file.right_bufid })
    vim.api.nvim_win_set_cursor(diff_win, { 2, 0 })
    press "Vj<F8>"
    local popup = current_popup()
    local lines = vim.api.nvim_buf_get_lines(popup.bufnr, 0, -1, false)
    local start = assert(find_line(popup.bufnr, "```suggestion"))
    eq({ "```suggestion", "b", "c", "```" }, vim.list_slice(lines, start, start + 3))
    -- the template alone is not an edit: closes silently
    eq(false, vim.bo[popup.bufnr].modified)
    eq(2, popup.octo_buffer.commentsMetadata[1].snippetStartLine)
    eq(3, popup.octo_buffer.commentsMetadata[1].snippetEndLine)

    -- saving it as is sends the suggestion
    vim.cmd "stopinsert"
    vim.cmd "write"
    eq(1, #calls)
    eq("```suggestion\nb\nc\n```", calls[1].F.input.body)
    eq(2, calls[1].F.input.startLine)
    eq(3, calls[1].F.input.line)
    eq("RIGHT", calls[1].F.input.startSide)
    eq("RIGHT", calls[1].F.input.side)
  end)

  describe("on the LEFT side of the diff", function()
    local left_win

    before_each(function()
      -- the LEFT diff buffer: lines 1..3 are commentable (left_comment_ranges)
      vim.cmd "vnew"
      left_win = vim.api.nvim_get_current_win()
      local left_buf = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(left_buf, 0, -1, false, { "a", "b", "x" })
      vim.api.nvim_buf_set_var(left_buf, "octo_diff_props", { split = "LEFT", path = "foo.lua" })
      file.left_bufid = left_buf
    end)

    it("sends startSide = LEFT with side = LEFT for a range (GitHub defaults it to RIGHT)", function()
      vim.keymap.set("x", "<F7>", function()
        reviews.add_review_comment(false)
      end, { buffer = file.left_bufid })
      vim.api.nvim_win_set_cursor(left_win, { 1, 0 })
      press "Vjj<F7>"
      eq({}, errors)
      local metadata = current_popup().octo_buffer.commentsMetadata[1]
      eq("LEFT", metadata.diffSide)
      type_body "left range"
      vim.cmd "write"
      eq({}, errors)
      eq(1, #calls)
      eq(mutations.add_pull_request_review_thread, calls[1].query)
      eq({
        pullRequestReviewId = "R1",
        body = "left range",
        path = "foo.lua",
        side = "LEFT",
        startSide = "LEFT",
        startLine = 1,
        line = 3,
      }, calls[1].F.input)
    end)

    it("sends startSide = LEFT for a suggestion over a range given on the command line", function()
      vim.api.nvim_set_current_win(left_win)
      OctoLastCmdOpts = { line1 = 2, line2 = 3 }
      reviews.add_review_comment(true)
      OctoLastCmdOpts = nil
      eq({}, errors)
      vim.cmd "stopinsert"
      vim.cmd "write"
      eq(1, #calls)
      eq("LEFT", calls[1].F.input.side)
      eq("LEFT", calls[1].F.input.startSide)
      eq(2, calls[1].F.input.startLine)
      eq(3, calls[1].F.input.line)
    end)

    it("sends no startLine/startSide for a single line", function()
      vim.api.nvim_win_set_cursor(left_win, { 2, 0 })
      reviews.add_review_comment(false)
      type_body "left line"
      vim.cmd "write"
      eq({}, errors)
      eq({
        pullRequestReviewId = "R1",
        body = "left line",
        path = "foo.lua",
        side = "LEFT",
        line = 2,
      }, calls[1].F.input)
    end)
  end)

  it("builds the thread input the same way for both review levels", function()
    local input = require("octo.model.octo-buffer").review_thread_input
    eq(
      { pullRequestReviewId = "R1", body = "b", path = "p", side = "LEFT", startSide = "LEFT", startLine = 2, line = 4 },
      input("R1", "b", "p", "LEFT", 2, 4)
    )
    eq({
      pullRequestReviewId = "R1",
      body = "b",
      path = "p",
      side = "RIGHT",
      startSide = "RIGHT",
      startLine = 2,
      line = 4,
    }, input("R1", "b", "p", "RIGHT", 2, 4))
    eq(
      { pullRequestReviewId = "R1", body = "b", path = "p", side = "LEFT", line = 4 },
      input("R1", "b", "p", "LEFT", 4, 4)
    )
  end)

  it("closes an untouched suggestion draft silently", function()
    vim.api.nvim_win_set_cursor(diff_win, { 6, 0 })
    reviews.add_review_comment(true)
    local popup = current_popup()
    vim.cmd "stopinsert"
    press "q"
    eq({}, confirms)
    eq({}, calls)
    eq(false, vim.api.nvim_buf_is_valid(popup.bufnr))
  end)

  it("refuses comments outside diff hunks without opening a popup", function()
    file.right_comment_ranges = { { 1, 2 } }
    vim.api.nvim_win_set_cursor(diff_win, { 6, 0 })
    reviews.add_review_comment(false)
    eq({ "Cannot place comments outside diff hunks" }, errors)
    eq(nil, comment_popup.get())
    eq(diff_win, vim.api.nvim_get_current_win())
  end)

  it("never covers the commented line, however deep in the file it is", function()
    vim.cmd "only"
    local lines = {}
    for i = 1, 600 do
      lines[i] = "line " .. i
    end
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    local win = vim.api.nvim_get_current_win()
    local function screen_row()
      return vim.fn.win_screenpos(win)[1] + vim.fn.winline() - 2 -- 0-based
    end
    -- line 450 at the top of the window (room below), then at the bottom (room above)
    for _, scroll in ipairs { "zt", "zb" } do
      vim.api.nvim_set_current_win(win)
      vim.api.nvim_win_set_cursor(win, { 450, 0 })
      vim.cmd("normal! " .. scroll)
      local row = screen_row()
      local popup = comment_popup.open_threads {
        threads = { created_thread("body", 5, 5) },
        repo = "owner/repo",
        number = 1,
        side = "RIGHT",
        path = "foo.lua",
      }
      local pos = vim.api.nvim_win_get_position(popup.winid)
      local height = vim.api.nvim_win_get_height(popup.winid)
      -- rows taken by the popup: the position is its top border's
      local top, bottom = pos[1], pos[1] + height + 1
      assert.is_true(row < top or row > bottom, string.format("%s: row %d in popup %d..%d", scroll, row, top, bottom))
      eq(scroll == "zb", popup.show_above)
      popup:close_and_restore()
    end
  end)

  it("grows the popup when a reply is added in it", function()
    vim.api.nvim_win_set_cursor(diff_win, { 2, 0 })
    reviews.add_review_comment(false)
    local popup = current_popup()
    type_body "first"
    vim.cmd "write"
    respond_new_thread(calls[1], "first", 2, 2)
    local height = vim.api.nvim_win_get_height(popup.winid)
    vim.api.nvim_win_set_cursor(popup.winid, { assert(find_line(popup.bufnr, "first")), 0 })
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    vim.cmd "stopinsert"
    -- the resize is scheduled from the buffer change
    vim.wait(100, function()
      return vim.api.nvim_win_get_height(popup.winid) > height
    end)
    assert.is_true(vim.api.nvim_win_get_height(popup.winid) > height)
    -- the untouched reply placeholder closes silently
    press "q"
    eq({}, confirms)
    eq(1, #calls)
  end)

  describe("in a commit-level review", function()
    local commit_range = require "octo.reviews.commit-range"
    local orig_get_file_contents = utils.get_file_contents
    -- the file at the PR head: two lines were added above the commit's lines later on
    local head_lines, pr_ranges, file_requests, files_requests

    before_each(function()
      -- reviewing one commit of the PR, not the PR's base..head
      review.layout.left = {
        commit = "parentsha",
        abbrev = function()
          return "parents"
        end,
      }
      review.layout.right = {
        commit = "commitsha",
        abbrev = function()
          return "commits"
        end,
      }
      review.commit_anchors = {}
      assert(review:get_level() == "COMMIT")

      file.right_lines = { "a", "b", "c", "d", "e", "f", "g", "h" }
      head_lines = { "x", "y", "a", "b", "c", "d", "e", "f", "g", "h" }
      pr_ranges = { { 1, 10 } }
      file_requests, files_requests = {}, 0
      review.pull_request.repo = "owner/repo"
      review.pull_request.get_changed_files = function(_, cb)
        files_requests = files_requests + 1
        cb { { path = "foo.lua", status = "M", right_comment_ranges = pr_ranges, left_comment_ranges = { { 1, 3 } } } }
      end
      utils.get_file_contents = function(repo, commit, path, cb)
        table.insert(file_requests, { repo, commit, path })
        cb(head_lines)
      end
    end)

    after_each(function()
      utils.get_file_contents = orig_get_file_contents
    end)

    ---Select lines `from`..`to` of the diff and add a comment on them
    local function comment_on(from, to)
      vim.keymap.set("x", "<F7>", function()
        reviews.add_review_comment(false)
      end, { buffer = file.right_bufid })
      vim.api.nvim_win_set_cursor(diff_win, { from, 0 })
      press("V" .. (to > from and (to - from) .. "j" or "") .. "<F7>")
    end

    ---GitHub's answer: the thread is on the PR head's lines, made at the head commit
    local function respond_head_thread(call, body, start_line, line)
      local t = created_thread(body, start_line, line)
      t.comments.nodes[1].originalCommit = { oid = "rightsha", abbreviatedOid = "rightsh" }
      call.opts.cb(
        vim.json.encode {
          data = {
            addPullRequestReviewThread = {
              thread = {
                id = t.id,
                comments = { nodes = t.comments.nodes },
                pullRequest = { reviewThreads = { nodes = { t } } },
              },
            },
          },
        },
        ""
      )
    end

    it("puts a range comment on the same lines of the PR's diff, in the pending review", function()
      comment_on(3, 5)
      eq({}, errors)
      local popup = current_popup()
      type_body "range on the commit"
      vim.cmd "write"
      eq({}, errors)
      eq(false, vim.bo[popup.bufnr].modified)
      eq(1, #calls)
      -- not the commit-anchored addPullRequestReviewComment (single position only), and
      -- not REST (no review argument): a thread in the pending review, at the head lines
      eq(mutations.add_pull_request_review_thread, calls[1].query)
      eq({
        pullRequestReviewId = "R1",
        body = "range on the commit",
        path = "foo.lua",
        side = "RIGHT",
        startSide = "RIGHT",
        startLine = 5,
        line = 7,
      }, calls[1].F.input)
      -- the PR's files and the head file were fetched once, for the check and the save
      eq(1, files_requests)
      eq({ { "owner/repo", "rightsha", "foo.lua" } }, file_requests)

      respond_head_thread(calls[1], "range on the commit", 5, 7)
      eq({}, errors)
      eq({ commit = "commitsha", startLine = 3, line = 5 }, review.commit_anchors.T9)

      -- shown in this commit view where it was made, though GitHub has it at the head
      local thread_panel = require "octo.reviews.thread-panel"
      local file_panel = require "octo.reviews.file-panel"
      eq(1, #thread_panel.threads_at_line(review, file.right_bufid, 4))
      eq(0, #thread_panel.threads_at_line(review, file.right_bufid, 7))
      eq({ 3 }, file_panel.thread_lines_for_buffer(file.right_bufid))

      -- signs on the selected lines of the commit view
      config.values.ui.use_signcolumn = true
      require("octo.ui.signs").setup()
      require("octo.reviews.file-entry").FileEntry._place_signs_with_virtual_text(
        { right_bufid = file.right_bufid, left_bufid = vim.api.nvim_create_buf(false, true) },
        false
      )
      local lines = vim.tbl_map(function(s)
        return s.lnum
      end, vim.fn.sign_getplaced(file.right_bufid, { group = "octo_ns" })[1].signs)
      table.sort(lines)
      eq({ 3, 4, 5 }, lines)

      -- the PR-level view shows it on its own (head) lines
      review.layout.left = {
        commit = "leftsha",
        abbrev = function()
          return "leftsha"
        end,
      }
      review.layout.right = {
        commit = "rightsha",
        abbrev = function()
          return "rightsh"
        end,
      }
      eq(1, #thread_panel.threads_at_line(review, file.right_bufid, 6))
      eq(0, #thread_panel.threads_at_line(review, file.right_bufid, 3))
      eq({ 5 }, file_panel.thread_lines_for_buffer(file.right_bufid))
    end)

    it("does not show the mapped thread in another commit's view", function()
      comment_on(3, 5)
      type_body "range"
      vim.cmd "write"
      respond_head_thread(calls[1], "range", 5, 7)
      review.layout.right = {
        commit = "othersha",
        abbrev = function()
          return "othersh"
        end,
      }
      local thread_panel = require "octo.reviews.thread-panel"
      eq(0, #thread_panel.threads_at_line(review, file.right_bufid, 4))
    end)

    it("refuses lines changed later in the PR before a draft opens", function()
      head_lines[6] = "D" -- "d", line 4 of the commit
      comment_on(3, 5)
      eq({ commit_range.MSG_CHANGED }, errors)
      eq(nil, comment_popup.get())
      eq(diff_win, vim.api.nvim_get_current_win())
      eq({}, calls)
    end)

    it("refuses lines outside the PR's diff, also for a suggestion and a command-line range", function()
      pr_ranges[1] = { 1, 4 } -- head lines 1..4 only, the selection maps to 5..7
      comment_on(3, 5)
      eq(nil, comment_popup.get())
      eq(1, #errors)
      press "<esc>" -- the refusal leaves the selection as it was

      vim.keymap.set("x", "<F8>", function()
        reviews.add_review_comment(true)
      end, { buffer = file.right_bufid })
      vim.api.nvim_win_set_cursor(diff_win, { 2, 0 })
      press "Vj<F8>"
      eq(nil, comment_popup.get())
      eq(2, #errors)
      press "<esc>"

      OctoLastCmdOpts = { line1 = 3, line2 = 4 }
      reviews.add_review_comment(false)
      OctoLastCmdOpts = nil
      eq(nil, comment_popup.get())
      eq({ commit_range.MSG_NOT_IN_DIFF, commit_range.MSG_NOT_IN_DIFF, commit_range.MSG_NOT_IN_DIFF }, errors)
      eq({}, calls)
    end)

    it("refuses when the PR's diff can't be loaded", function()
      config.values.timeout = 20
      review.pull_request.get_changed_files = function() end -- never answers
      comment_on(3, 5)
      eq({ commit_range.MSG_UNAVAILABLE }, errors)
      eq(nil, comment_popup.get())
    end)

    it("still creates a single-line comment on the commit", function()
      comment_on(4, 4)
      eq({}, errors)
      current_popup()
      type_body "on the commit"
      vim.cmd "write"
      eq({}, errors)
      eq(1, #calls)
      eq(mutations.add_pull_request_review_commit_thread, calls[1].query)
      eq({
        commitOID = "commitsha",
        body = "on the commit",
        pullRequestReviewId = "R1",
        path = "foo.lua",
        position = 4, -- "+d" is the 4th line below the hunk header
      }, calls[1].F.input)
      eq(0, files_requests) -- nothing to map
    end)

    it("keeps the text of a range draft that can no longer be placed on :w", function()
      comment_on(3, 5)
      local popup = current_popup()
      -- the PR moved on meanwhile: a new head changed one of the lines
      review.pull_request.right = { commit = "newheadsha" }
      head_lines = vim.deepcopy(head_lines)
      head_lines[6] = "D"
      type_body "range comment"
      vim.cmd "write"
      eq({ commit_range.MSG_CHANGED }, errors)
      eq({}, calls)
      -- not saved: closing still asks, so the text is not lost silently
      assert.is_true(popup:has_unsaved_changes())
      press "<esc>"
      eq({ "Discard unsaved changes to the review comment?" }, confirms)
      eq(popup.winid, vim.api.nvim_get_current_win())
    end)
  end)

  describe("mapping a commit-view range onto the PR's diff", function()
    local commit_range = require "octo.reviews.commit-range"
    local src = { "a", "b", "c", "d", "e" }

    it("follows lines added and removed around the range", function()
      eq({ 3, 5 }, { commit_range.map_lines(src, { "x", "a", "c", "d", "e" }, 3, 5) })
      eq({ 5, 6 }, { commit_range.map_lines(src, { "x", "y", "a", "b", "c", "d" }, 3, 4) })
      eq({ 1, 2 }, { commit_range.map_lines(src, { "a", "b", "c", "Z" }, 1, 2) })
      eq({ 2, 4 }, { commit_range.map_lines(src, src, 2, 4) })
    end)

    it("refuses a range with a changed or removed line", function()
      assert.is_nil(commit_range.map_lines(src, { "a", "b", "C", "d", "e" }, 2, 4))
      assert.is_nil(commit_range.map_lines(src, { "a", "b", "d", "e" }, 2, 4))
    end)

    it("refuses a range split by lines inserted in it", function()
      assert.is_nil(commit_range.map_lines(src, { "a", "b", "new", "c", "d", "e" }, 2, 3))
      -- next to it is fine
      eq({ 1, 2 }, { commit_range.map_lines(src, { "a", "b", "new", "c", "d", "e" }, 1, 2) })
      eq({ 4, 5 }, { commit_range.map_lines(src, { "a", "b", "new", "c", "d", "e" }, 3, 4) })
    end)

    it("refuses lines outside the file", function()
      assert.is_nil(commit_range.map_lines(src, src, 4, 6))
      assert.is_nil(commit_range.map_lines(src, src, 0, 1))
    end)

    it("requires the mapped range within one hunk of the PR's diff", function()
      local dst = { "x", "a", "b", "c", "d", "e" }
      eq({ 3, 4 }, { commit_range.map_range(src, dst, { { 1, 2 }, { 3, 6 } }, 2, 3) })
      eq({ nil, commit_range.MSG_NOT_IN_DIFF }, { commit_range.map_range(src, dst, { { 1, 3 }, { 4, 6 } }, 2, 3) })
      eq({ nil, commit_range.MSG_NOT_IN_DIFF }, { commit_range.map_range(src, dst, {}, 2, 3) })
      eq({ nil, commit_range.MSG_CHANGED }, { commit_range.map_range(src, { "a" }, { { 1, 6 } }, 2, 3) })
    end)
  end)
end)
