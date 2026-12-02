---@diagnostic disable
-- A review comment saved from a thread popup (or thread buffer) is sent to GitHub
-- asynchronously. Closing the popup or moving focus wipes its buffer, possibly before
-- the mutation returns: the success callback must not error, and must still update
-- the shared review state so that reopening the thread shows the edited text.
local config = require "octo.config"
local gh = require "octo.gh"
local mutations = require "octo.gh.mutations"
local reviews = require "octo.reviews"
local utils = require "octo.utils"
local comment_popup = require "octo.ui.comment-popup"
local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
local eq = assert.are.same

local function comment(id, body, opts)
  opts = opts or {}
  return {
    id = id,
    body = body,
    state = opts.state or "SUBMITTED",
    author = { login = "me" },
    authorAssociation = "OWNER",
    viewerDidAuthor = true,
    viewerCanUpdate = true,
    viewerCanDelete = true,
    createdAt = "2026-01-01T00:00:00Z",
    lastEditedAt = vim.NIL,
    url = "https://github.com/owner/repo/pull/1#discussion_r" .. tostring(opts.rest_id or 100),
    replyTo = opts.reply_to or vim.NIL,
    originalCommit = { oid = "abc1234", abbreviatedOid = "abc1234" },
    commit = { oid = "abc1234", abbreviatedOid = "abc1234" },
    diffHunk = "@@ -1,3 +1,8 @@\n a\n b\n+c\n+d\n+e\n+f\n+g",
    pullRequestReview = { id = "R1" },
    reactionGroups = {},
  }
end

local function thread(comments)
  return {
    id = "T1",
    path = "foo.lua",
    diffSide = "RIGHT",
    line = 7,
    startLine = 5,
    originalLine = 7,
    originalStartLine = 5,
    isOutdated = false,
    isResolved = false,
    isCollapsed = false,
    resolvedBy = vim.NIL,
    comments = { nodes = comments },
  }
end

---Review threads as the comment mutations return them (`pullRequest.reviewThreads.nodes`)
local function threads_json(t)
  return { nodes = { t } }
end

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

describe("saving a review comment whose buffer is closed before the response", function()
  local orig_graphql = gh.api.graphql
  local orig_get_current_review = reviews.get_current_review
  local orig_confirm = vim.fn.confirm
  local orig_error, orig_info = utils.error, utils.info
  local calls, errors, infos, confirms, review, orig_win, orig_pos

  before_each(function()
    config.values = config.get_default_values()
    calls, errors, infos, confirms = {}, {}, {}, {}
    -- the mutation stays in flight until the test fires its callback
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
    -- a real Review (no layout): update_threads replaces review.threads
    review = setmetatable({ id = "R1", threads = {} }, reviews.Review)
    review:update_threads { thread { comment("C1", "old body") } }
    reviews.get_current_review = function()
      return review
    end

    vim.cmd "new"
    vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn["repeat"]({ "x" }, 10))
    orig_win = vim.api.nvim_get_current_win()
    orig_pos = { 6, 0 }
    vim.api.nvim_win_set_cursor(orig_win, orig_pos)
  end)

  after_each(function()
    gh.api.graphql = orig_graphql
    reviews.get_current_review = orig_get_current_review
    vim.fn.confirm = orig_confirm
    utils.error, utils.info = orig_error, orig_info
    vim.cmd "silent! only!"
    vim.cmd "silent! %bwipeout!"
  end)

  ---Open a popup on the review's thread, as show_review_threads() does
  local function open_popup()
    local popup = comment_popup.CommentPopup:new {
      threads = vim.tbl_values(review.threads),
      repo = "owner/repo",
      number = 1,
      side = "RIGHT",
      path = "foo.lua",
    }
    popup:open()
    return popup
  end

  ---Replace the comment body line `from` with `to` in the current buffer
  local function edit(from, to)
    local bufnr = vim.api.nvim_get_current_buf()
    local line = assert(find_line(bufnr, from), "line not found: " .. from)
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    vim.cmd("normal! cc" .. to)
    assert.is_true(vim.bo[bufnr].modified)
  end

  ---Fire the success callback of the update mutation with GitHub's response
  local function respond_update(call, body)
    local updated = thread { comment("C1", body) }
    local output = vim.json.encode {
      data = {
        updatePullRequestReviewComment = {
          pullRequestReviewComment = {
            id = "C1",
            body = body,
            pullRequest = { reviewThreads = threads_json(updated) },
          },
        },
      },
    }
    call.opts.cb(output, "")
  end

  local function assert_reopens_with(text)
    local body = review.threads.T1.comments.nodes[1].body
    eq(text, body)
    local popup = open_popup()
    assert.is_not_nil(find_line(popup.bufnr, text))
    popup:close_and_restore()
  end

  for _, close in ipairs {
    {
      "<esc>",
      function()
        press "<esc>"
      end,
    },
    {
      "q",
      function()
        press "q"
      end,
    },
    {
      "a focus change (WinLeave)",
      function()
        vim.api.nvim_set_current_win(orig_win)
      end,
    },
  } do
    it("completes the edit after the popup is closed with " .. close[1], function()
      local popup = open_popup()
      local bufnr = popup.bufnr
      edit("old body", "new body")

      vim.cmd "write"
      eq(1, #calls)
      eq(mutations.update_pull_request_review_comment, calls[1].query)
      eq({ pullRequestReviewCommentId = "C1", body = "new body" }, calls[1].F.input)
      -- the save cleared 'modified' synchronously: closing needs no confirmation
      eq(false, vim.bo[bufnr].modified)

      close[2]()
      eq({}, confirms)
      eq(false, vim.api.nvim_buf_is_valid(bufnr))
      eq(nil, comment_popup.get(bufnr))
      eq(orig_win, vim.api.nvim_get_current_win())
      eq(orig_pos, vim.api.nvim_win_get_cursor(orig_win))

      assert.has_no.errors(function()
        respond_update(calls[1], "new body")
      end)
      eq({}, errors)
      assert_reopens_with "new body"
    end)
  end

  it("completes the edit when the popup buffer is wiped from under it", function()
    local popup = open_popup()
    local buffer = popup.octo_buffer
    edit("old body", "edited")
    vim.cmd "write"
    vim.api.nvim_buf_delete(popup.bufnr, { force = true })
    eq(nil, comment_popup.get(popup.bufnr))

    assert.has_no.errors(function()
      respond_update(calls[1], "edited")
    end)
    eq("edited", buffer.commentsMetadata[1].savedBody)
    eq(false, buffer.commentsMetadata[1].dirty)
    assert_reopens_with "edited"
  end)

  it("still refreshes signs and 'modified' when the popup stays open", function()
    local popup = open_popup()
    edit("old body", "kept open")
    vim.cmd "write"
    -- edit again while the save is in flight
    vim.cmd "normal! A!"
    assert.is_true(vim.bo[popup.bufnr].modified)
    respond_update(calls[1], "kept open")
    local metadata = popup.octo_buffer.commentsMetadata[1]
    eq("kept open", metadata.savedBody)
    eq("kept open!", metadata.body)
    eq(true, metadata.dirty)
    assert.is_true(vim.bo[popup.bufnr].modified)
    popup:close()
  end)

  it("completes a reply added in the popup after the popup is closed", function()
    local popup = open_popup()
    local bufnr = popup.bufnr
    vim.api.nvim_win_set_cursor(0, { assert(find_line(bufnr, "old body")), 0 })
    -- writes an empty reply below the thread with the cursor on its body, the user types it
    require("octo.commands").add_pr_issue_or_review_thread_comment()
    vim.cmd "stopinsert"
    vim.cmd "normal! ccmy reply"
    vim.cmd "write"
    eq({}, errors)
    eq(1, #calls)
    eq(mutations.add_pull_request_review_comment, calls[1].query)
    eq("my reply", calls[1].F.input.body)
    eq("C1", calls[1].F.input.inReplyTo)

    press "<esc>"
    eq(false, vim.api.nvim_buf_is_valid(bufnr))

    local reply = comment("C2", "my reply", { state = "PENDING", reply_to = { id = "C1" }, rest_id = 101 })
    local updated = thread { comment("C1", "old body"), reply }
    local output = vim.json.encode {
      data = {
        addPullRequestReviewComment = {
          comment = { id = "C2", body = "my reply", pullRequest = { reviewThreads = threads_json(updated) } },
        },
      },
    }
    assert.has_no.errors(function()
      calls[1].opts.cb(output, "")
    end)
    eq({}, errors)
    eq(2, #review.threads.T1.comments.nodes)
    assert_reopens_with "old body"
    -- and the reply is there too
    local reopened = open_popup()
    assert.is_not_nil(find_line(reopened.bufnr, "my reply"))
  end)

  it("completes the edit after an upstream review thread buffer is wiped", function()
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, "octo://owner/repo/review/R1/threads/RIGHT/foo.lua:5")
    local buffer = OctoBuffer:new { bufnr = bufnr, number = 1, repo = "owner/repo" }
    buffer:render_threads(vim.tbl_values(review.threads))
    buffer:configure()
    vim.api.nvim_set_current_buf(bufnr)
    edit("old body", "from thread buffer")
    vim.cmd "write"
    vim.api.nvim_set_current_win(orig_win)
    vim.api.nvim_buf_delete(bufnr, { force = true })

    assert.has_no.errors(function()
      respond_update(calls[1], "from thread buffer")
    end)
    eq("from thread buffer", review.threads.T1.comments.nodes[1].body)
  end)

  describe("with unsaved edits", function()
    it("asks before <esc> discards them, and keeps the popup when declined", function()
      local popup = open_popup()
      edit("old body", "draft")
      press "<esc>"
      eq({ "Discard unsaved changes to the review comment?" }, confirms)
      assert.is_true(vim.api.nvim_win_is_valid(popup.winid))
      eq(popup, comment_popup.get(popup.bufnr))
      eq(popup.winid, vim.api.nvim_get_current_win())

      vim.fn.confirm = function()
        return 1
      end
      press "q"
      eq(false, vim.api.nvim_buf_is_valid(popup.bufnr))
      eq(orig_win, vim.api.nvim_get_current_win())
      eq({}, calls)
      eq("old body", review.threads.T1.comments.nodes[1].body)
    end)

    it("keeps the popup open on a focus change instead of dropping them", function()
      local popup = open_popup()
      edit("old body", "draft")
      vim.api.nvim_set_current_win(orig_win)
      assert.is_true(vim.api.nvim_win_is_valid(popup.winid))
      eq(popup, comment_popup.get(popup.bufnr))
      assert.matches("unsaved changes", infos[#infos])

      -- go back, save, leave: now it closes and the save completes
      vim.api.nvim_set_current_win(popup.winid)
      vim.cmd "write"
      vim.api.nvim_set_current_win(orig_win)
      eq(false, vim.api.nvim_win_is_valid(popup.winid))
      respond_update(calls[1], "draft")
      assert_reopens_with "draft"
    end)

    it("makes :q refuse to drop them, and :q! discards them", function()
      local popup = open_popup()
      edit("old body", "draft")
      assert.has.errors(function()
        vim.cmd "quit"
      end)
      assert.is_true(vim.api.nvim_win_is_valid(popup.winid))
      vim.cmd "quit!"
      eq(false, vim.api.nvim_buf_is_valid(popup.bufnr))
      eq(nil, comment_popup.get(popup.bufnr))
    end)

    it("refocuses the modified popup instead of replacing it with another one", function()
      local thread_panel = require "octo.reviews.thread-panel"
      local popup = open_popup()
      edit("old body", "draft")
      vim.api.nvim_set_current_win(orig_win)
      local file = { current_popup = popup, path = "foo.lua", pull_request = { repo = "owner/repo", number = 1 } }
      review.layout = {
        get_current_file = function()
          return file
        end,
        on_win_leave = function() end,
      }
      review.get_level = function()
        return "PR"
      end
      vim.api.nvim_buf_set_var(0, "octo_diff_props", { split = "RIGHT", path = "foo.lua" })
      thread_panel.show_review_threads()
      eq(popup, file.current_popup)
      eq(popup.winid, vim.api.nvim_get_current_win())
      assert.is_not_nil(find_line(popup.bufnr, "draft"))
      popup:close()
    end)
  end)
end)

describe("deleting a review thread whose buffer is gone before the response", function()
  local orig_graphql = gh.api.graphql
  local orig_get_current_review = reviews.get_current_review
  local orig_confirm = vim.fn.confirm
  local orig_error, orig_info = utils.error, utils.info

  after_each(function()
    gh.api.graphql = orig_graphql
    reviews.get_current_review = orig_get_current_review
    vim.fn.confirm = orig_confirm
    utils.error, utils.info = orig_error, orig_info
    vim.cmd "silent! only!"
    vim.cmd "silent! %bwipeout!"
  end)

  it("refreshes the review and skips the views", function()
    config.values = config.get_default_values()
    local pending = {}
    gh.api.graphql = function(opts)
      table.insert(pending, opts)
    end
    local errors = {}
    utils.error = function(msg)
      table.insert(errors, msg)
    end
    utils.info = function() end
    vim.fn.confirm = function()
      return 1
    end
    local updated
    local t1 = thread { comment("C1", "body") }
    reviews.get_current_review = function()
      return {
        id = -1,
        threads = { T1 = t1 },
        update_threads = function(_, threads)
          updated = threads
        end,
      }
    end

    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, "octo://owner/repo/review/R1/threads/RIGHT/foo.lua:5")
    local buffer = OctoBuffer:new { bufnr = bufnr, number = 1, repo = "owner/repo" }
    buffer:render_threads { t1 }
    vim.api.nvim_set_current_buf(bufnr)
    require("octo.reviews.delete-thread").delete_thread_at_cursor()
    eq(1, #pending)

    vim.cmd "enew"
    vim.api.nvim_buf_delete(bufnr, { force = true })
    local output = vim.json.encode {
      data = {
        deletePullRequestReviewComment = {
          pullRequestReview = { id = "R1", pullRequest = { id = "P1", reviewThreads = { nodes = {} } } },
        },
      },
    }
    assert.has_no.errors(function()
      pending[1].opts.cb(output, "")
    end)
    eq({}, errors)
    eq({}, updated)
  end)
end)
