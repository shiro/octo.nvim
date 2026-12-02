---@diagnostic disable
local config = require "octo.config"
local constants = require "octo.constants"
local gh = require "octo.gh"
local mutations = require "octo.gh.mutations"
local reviews = require "octo.reviews"
local utils = require "octo.utils"
local delete_thread = require "octo.reviews.delete-thread"
local comment_popup = require "octo.ui.comment-popup"
local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
local eq = assert.are.same

local function comment(id, opts)
  opts = opts or {}
  return {
    id = id,
    state = opts.state or "SUBMITTED",
    viewerCanDelete = opts.can_delete ~= false,
    author = { login = opts.author or "me" },
  }
end

local function thread(id, comments, opts)
  opts = opts or {}
  return {
    id = id,
    path = opts.path or "foo.lua",
    diffSide = opts.side or "RIGHT",
    startLine = opts.start_line or 5,
    line = opts.line or 7,
    originalLine = opts.line or 7,
    comments = { nodes = comments },
  }
end

---deletePullRequestReviewComment response; `threads == false` means the review is gone
local function response(threads)
  local review = vim.NIL
  if threads then
    review = { id = "R1", pullRequest = { id = "P1", reviewThreads = { nodes = threads } } }
  end
  return vim.json.encode { data = { deletePullRequestReviewComment = { pullRequestReview = review } } }
end

describe("delete review thread", function()
  local orig_graphql = gh.api.graphql
  local orig_confirm = vim.fn.confirm
  local orig_get_current_review = reviews.get_current_review
  local orig_error, orig_info = utils.error, utils.info
  local calls, errors, infos, confirms
  local responder ---@type fun(i: integer, opts: table): string?, string?

  before_each(function()
    config.values = config.get_default_values()
    calls, errors, infos, confirms = {}, {}, {}, {}
    responder = function()
      return response {}
    end
    gh.api.graphql = function(opts)
      table.insert(calls, opts)
      local out, err = responder(#calls, opts)
      opts.opts.cb(out or "", err or "")
    end
    vim.fn.confirm = function(msg)
      table.insert(confirms, msg)
      return 2
    end
    utils.error = function(msg)
      table.insert(errors, msg)
    end
    utils.info = function(msg)
      table.insert(infos, msg)
    end
    reviews.get_current_review = function() end
  end)

  after_each(function()
    gh.api.graphql = orig_graphql
    vim.fn.confirm = orig_confirm
    reviews.get_current_review = orig_get_current_review
    utils.error, utils.info = orig_error, orig_info
    vim.cmd "silent! only!"
    vim.cmd "silent! %bwipeout!"
  end)

  local function deleted_ids()
    return vim.tbl_map(function(c)
      eq(mutations.delete_pull_request_review_comment, c.query)
      return c.F.input.id
    end, calls)
  end

  it("binds delete_thread to <localleader>td where a thread can be under the cursor", function()
    for _, section in ipairs { "pull_request", "review_thread", "review_diff" } do
      eq("<localleader>td", config.values.mappings[section].delete_thread.lhs)
    end
    eq({}, config.validate_config())
  end)

  describe("plan", function()
    it("deletes replies first and the root comment last", function()
      local plan =
        delete_thread.plan(thread("T1", { comment "C1", comment "C2", comment("C3", { state = "PENDING" }) }))
      eq({ "C3", "C2", "C1" }, plan.ids)
      eq(1, plan.pending)
    end)

    it("refuses when any comment cannot be deleted by the viewer", function()
      local plan, err = delete_thread.plan(thread("T1", {
        comment "C1",
        comment("C2", { can_delete = false, author = "alice" }),
        comment("C3", { can_delete = false, author = "bob" }),
        comment("C4", { can_delete = false, author = "alice" }),
      }))
      assert.is_nil(plan)
      eq("Cannot delete this review thread: you are not allowed to delete comments by @alice, @bob", err)
    end)

    it("refuses unsaved and empty threads", function()
      assert.is_nil(delete_thread.plan(thread(-1, { comment(-1) })))
      assert.is_nil(delete_thread.plan(thread("T1", {})))
    end)

    it("says how many comments will be deleted", function()
      eq(
        "Delete review thread? 1 comment will be deleted",
        delete_thread.confirm_message { ids = { "a" }, pending = 0 }
      )
      eq(
        "Delete review thread? 3 comments will be deleted (2 pending)",
        delete_thread.confirm_message { ids = { "a", "b", "c" }, pending = 2 }
      )
    end)
  end)

  describe("delete_comments", function()
    it("deletes the comments one by one, in order", function()
      local result
      delete_thread.delete_comments({ "C3", "C2", "C1" }, function(resp, deleted, err)
        result = { resp ~= nil, deleted, err }
      end)
      eq({ "C3", "C2", "C1" }, deleted_ids())
      eq({ true, 3, nil }, result)
    end)

    it("stops at the first failure and reports how many were deleted", function()
      responder = function(i)
        if i == 2 then
          return nil, "boom"
        end
        return response {}
      end
      local result
      delete_thread.delete_comments({ "C3", "C2", "C1" }, function(resp, deleted, err)
        result = { resp ~= nil, deleted, err }
      end)
      eq({ "C3", "C2" }, deleted_ids())
      eq({ true, 1, "boom" }, result)
    end)
  end)

  describe("in a review diff buffer", function()
    local review, updated, created
    local t1, t2

    before_each(function()
      updated, created = nil, 0
      t1 = thread("T1", { comment "C1", comment "C2" }, { start_line = 5, line = 7 })
      t2 = thread("T2", { comment "C3" }, { side = "LEFT", start_line = 5, line = 5 })
      review = {
        id = -1,
        threads = { T1 = t1, T2 = t2 },
        layout = { right = { commit = "abc" } },
        get_level = function()
          return "PR"
        end,
        update_threads = function(_, threads)
          updated = threads
        end,
        create = function()
          created = created + 1
        end,
      }
      reviews.get_current_review = function()
        return review
      end
      vim.cmd "enew"
      local bufnr = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, vim.fn["repeat"]({ "x" }, 20))
      vim.api.nvim_buf_set_var(bufnr, "octo_diff_props", { split = "RIGHT", path = "foo.lua" })
      utils.apply_mappings("review_diff", bufnr)
      vim.api.nvim_win_set_cursor(0, { 6, 0 })
    end)

    it("resolves the thread on the cursor line, on this side only", function()
      local target = delete_thread.resolve_thread(vim.api.nvim_get_current_buf(), 6)
      eq("T1", target.thread.id)
      eq("diff", target.kind)
      local none, err = delete_thread.resolve_thread(vim.api.nvim_get_current_buf(), 9)
      assert.is_nil(none)
      eq("No review thread on this line", err)
    end)

    it("refuses to guess between several threads on the line", function()
      review.threads.T3 = thread("T3", { comment "C9" }, { start_line = 6, line = 6 })
      local none, err = delete_thread.resolve_thread(vim.api.nvim_get_current_buf(), 6)
      assert.is_nil(none)
      assert.matches("2 review threads on this line", err)
    end)

    it("is bound to the delete_thread action", function()
      assert.is_not.same("", vim.fn.maparg("<localleader>td", "n"))
    end)

    it("does nothing when the confirmation is declined", function()
      delete_thread.delete_thread_at_cursor()
      eq({ "Delete review thread? 2 comments will be deleted" }, confirms)
      eq({}, calls)
      assert.is_nil(updated)
    end)

    it("deletes the thread's comments newest first and refreshes the review threads", function()
      vim.fn.confirm = function()
        return 1
      end
      local remaining = { t2 }
      responder = function()
        return response(remaining)
      end
      delete_thread.delete_thread_at_cursor()
      eq({ "C2", "C1" }, deleted_ids())
      eq(remaining, updated)
      eq(0, created)
      eq({}, errors)
      eq({ "Deleted review thread (2 comments)" }, infos)
    end)

    it("reports a thread the viewer cannot delete without prompting", function()
      t1.comments.nodes[2].viewerCanDelete = false
      t1.comments.nodes[2].author = { login = "alice" }
      delete_thread.delete_thread_at_cursor()
      eq({}, confirms)
      eq({}, calls)
      assert.matches("@alice", errors[1])
    end)

    it("starts a new review once the last pending comment of the review is gone", function()
      review.id = "R1"
      t1.comments.nodes[1].state = "PENDING"
      t1.comments.nodes[2].state = "PENDING"
      vim.fn.confirm = function()
        return 1
      end
      responder = function(i)
        -- GitHub drops the pending review together with its last pending comment
        if i == 2 then
          return response(false)
        end
        return response { t1 }
      end
      delete_thread.delete_thread_at_cursor()
      eq({ "C2", "C1" }, deleted_ids())
      eq(1, created)
      assert.is_nil(updated)
    end)

    it("keeps the pending review while other pending comments remain", function()
      review.id = "R1"
      t1.comments.nodes[1].state = "PENDING"
      t2.comments.nodes[1].state = "PENDING"
      vim.fn.confirm = function()
        return 1
      end
      responder = function()
        return response { t2 }
      end
      delete_thread.delete_thread_at_cursor()
      eq(0, created)
      eq({ t2 }, updated)
    end)

    it("still refreshes after a partial failure", function()
      vim.fn.confirm = function()
        return 1
      end
      responder = function(i)
        if i == 2 then
          return nil, "boom"
        end
        return response { t1 }
      end
      delete_thread.delete_thread_at_cursor()
      eq({ "C2", "C1" }, deleted_ids())
      eq({ t1 }, updated)
      assert.matches("Deleted 1 of 2 comments", errors[1])
    end)
  end)

  ---Render a fake thread region (OCTO_THREAD_NS mark over rows 3..8) into an octo buffer
  local function mark_thread(buffer, thread_id)
    vim.api.nvim_buf_set_lines(buffer.bufnr, 0, -1, false, vim.fn["repeat"]({ "x" }, 12))
    local mark =
      vim.api.nvim_buf_set_extmark(buffer.bufnr, constants.OCTO_THREAD_NS, 3, 0, { end_line = 8, end_col = 0 })
    buffer.threadsMetadata[tostring(mark)] = { threadId = thread_id }
  end

  describe("in a PR conversation buffer", function()
    local orig_load_buffer, reloaded

    before_each(function()
      local octo = require "octo"
      orig_load_buffer = octo.load_buffer
      reloaded = nil
      octo.load_buffer = function(opts)
        reloaded = opts.bufnr
      end
      vim.cmd "enew"
      local buffer = OctoBuffer:new {
        bufnr = vim.api.nvim_get_current_buf(),
        number = 1,
        repo = "owner/repo",
        node = {
          commits = {},
          author = { login = "someone" },
          reviewThreads = { nodes = { thread("T1", { comment "C1", comment "C2", comment "C3" }) } },
        },
      }
      mark_thread(buffer, "T1")
      buffer:apply_mappings()
    end)

    after_each(function()
      require("octo").load_buffer = orig_load_buffer
    end)

    it("is bound to the delete_thread action", function()
      assert.is_not.same("", vim.fn.maparg("<localleader>td", "n"))
    end)

    it("resolves the thread from the OCTO_THREAD_NS region under the cursor", function()
      local bufnr = vim.api.nvim_get_current_buf()
      local target = delete_thread.resolve_thread(bufnr, 6)
      eq("T1", target.thread.id)
      eq("pull_request", target.kind)
      local none, err = delete_thread.resolve_thread(bufnr, 12)
      assert.is_nil(none)
      eq("The cursor does not seem to be located at any review thread", err)
    end)

    it("deletes all comments and reloads the buffer", function()
      vim.fn.confirm = function()
        return 1
      end
      vim.api.nvim_win_set_cursor(0, { 6, 0 })
      delete_thread.delete_thread_at_cursor()
      eq({ "C3", "C2", "C1" }, deleted_ids())
      eq(vim.api.nvim_get_current_buf(), reloaded)
    end)
  end)

  describe("in a thread popup", function()
    it("needs the cursor on a thread when several are shown", function()
      local t1, t2 = thread("T1", { comment "C1" }), thread("T2", { comment "C2" })
      reviews.get_current_review = function()
        return { id = -1, threads = { T1 = t1, T2 = t2 } }
      end
      local bufnr = vim.api.nvim_create_buf(false, true)
      local buffer = OctoBuffer:new { bufnr = bufnr, number = 1, repo = "owner/repo" }
      mark_thread(buffer, "T1")
      vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, vim.fn["repeat"]({ "y" }, 8))
      local mark2 = vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_THREAD_NS, 13, 0, { end_line = 18, end_col = 0 })
      buffer.threadsMetadata[tostring(mark2)] = { threadId = "T2" }

      local none, err = delete_thread.resolve_thread(bufnr, 1)
      assert.is_nil(none)
      eq("The cursor does not seem to be located at any review thread", err)
      eq("T1", delete_thread.resolve_thread(bufnr, 6).thread.id)
      eq("T2", delete_thread.resolve_thread(bufnr, 16).thread.id)
      eq("thread_buffer", delete_thread.resolve_thread(bufnr, 16).kind)
    end)

    it("deletes the thread shown and closes the popup back to the diff window", function()
      local t1 = thread("T1", { comment "C1", comment "C2" })
      local updated
      reviews.get_current_review = function()
        return {
          id = -1,
          threads = { T1 = t1 },
          update_threads = function(_, threads)
            updated = threads
          end,
        }
      end
      vim.cmd "new"
      local orig_win = vim.api.nvim_get_current_win()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three" })
      vim.api.nvim_win_set_cursor(orig_win, { 2, 1 })

      local bufnr = vim.api.nvim_create_buf(false, true)
      local buffer = OctoBuffer:new { bufnr = bufnr, number = 1, repo = "owner/repo" }
      assert.is_true(buffer:isReviewThread())
      mark_thread(buffer, "T1")
      local popup = setmetatable({ bufnr = bufnr, threads = { t1 } }, comment_popup.CommentPopup)
      popup:open()
      vim.api.nvim_win_set_cursor(popup.winid, { 6, 0 })

      local target = delete_thread.resolve_thread(bufnr, 6)
      eq("popup", target.kind)
      eq("T1", target.thread.id)
      -- the popup opens with the cursor above the thread region; a single thread is unambiguous
      eq("T1", delete_thread.resolve_thread(bufnr, 1).thread.id)

      vim.fn.confirm = function()
        return 1
      end
      delete_thread.delete_thread_at_cursor()
      eq({ "C2", "C1" }, deleted_ids())
      eq({}, updated)
      eq(false, vim.api.nvim_win_is_valid(popup.winid))
      eq(nil, comment_popup.get(bufnr))
      eq(orig_win, vim.api.nvim_get_current_win())
      eq({ 2, 1 }, vim.api.nvim_win_get_cursor(orig_win))
    end)
  end)
end)
