---@diagnostic disable
local config = require "octo.config"
local constants = require "octo.constants"
local navigation = require "octo.navigation"
local file_panel = require "octo.reviews.file-panel"
local utils = require "octo.utils"
local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
local eq = assert.are.same

---@param keys string
local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
end

local function cursor_line()
  return vim.api.nvim_win_get_cursor(0)[1]
end

describe("thread navigation", function()
  before_each(function()
    config.values = config.get_default_values()
  end)

  after_each(function()
    vim.cmd "silent! %bwipeout!"
  end)

  it("binds next_thread/prev_thread to ]t/[t in PR and review diff buffers", function()
    for _, section in ipairs { "pull_request", "review_diff" } do
      eq("]t", config.values.mappings[section].next_thread.lhs)
      eq("[t", config.values.mappings[section].prev_thread.lhs)
    end
    eq({}, config.validate_config())
  end)

  describe("find_mark_target", function()
    -- thread marks on 0-based rows 4, 10 and 20: landing lines are 6, 12 and 22
    local rows = { 4, 10, 20 }

    it("jumps forward to the first thread below the cursor", function()
      eq(6, navigation.find_mark_target(rows, 1, "next"))
      eq(6, navigation.find_mark_target(rows, 4, "next"))
      -- on a thread's mark line or landing line, ]t goes to the following thread
      eq(12, navigation.find_mark_target(rows, 5, "next"))
      eq(12, navigation.find_mark_target(rows, 6, "next"))
      eq(22, navigation.find_mark_target(rows, 15, "next"))
    end)

    it("stays put after the last thread", function()
      assert.is_nil(navigation.find_mark_target(rows, 21, "next"))
      assert.is_nil(navigation.find_mark_target(rows, 30, "next"))
    end)

    it("jumps back to the last thread above the cursor", function()
      eq(22, navigation.find_mark_target(rows, 30, "prev"))
      eq(22, navigation.find_mark_target(rows, 23, "prev"))
      -- on a thread's landing line, [t goes to the preceding thread
      eq(12, navigation.find_mark_target(rows, 22, "prev"))
      eq(6, navigation.find_mark_target(rows, 12, "prev"))
    end)

    it("stays put before the first thread", function()
      assert.is_nil(navigation.find_mark_target(rows, 6, "prev"))
      assert.is_nil(navigation.find_mark_target(rows, 1, "prev"))
    end)

    it("handles a buffer without threads", function()
      assert.is_nil(navigation.find_mark_target({}, 3, "next"))
      assert.is_nil(navigation.find_mark_target({}, 3, "prev"))
    end)
  end)

  describe("in a PR conversation buffer", function()
    local bufnr

    before_each(function()
      vim.cmd "enew"
      bufnr = vim.api.nvim_get_current_buf()
      local lines = {}
      for i = 1, 30 do
        lines[i] = "line " .. i
      end
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
      -- marks deliberately created out of order
      for _, row in ipairs { 20, 4, 10 } do
        vim.api.nvim_buf_set_extmark(bufnr, constants.OCTO_THREAD_NS, row, 0, { end_line = row + 3, end_col = 0 })
      end
      local buffer = OctoBuffer:new {
        bufnr = bufnr,
        number = 1,
        repo = "owner/repo",
        node = { commits = {}, author = { login = "someone" } },
      }
      assert.is_true(buffer:isPullRequest())
      buffer:apply_mappings()
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
    end)

    it("walks forward and backward through the threads with ]t/[t", function()
      press "]t"
      eq(6, cursor_line())
      press "]t"
      eq(12, cursor_line())
      press "]t"
      eq(22, cursor_line())
      press "]t"
      eq(22, cursor_line())
      press "[t"
      eq(12, cursor_line())
      press "[t"
      eq(6, cursor_line())
      press "[t"
      eq(6, cursor_line())
    end)

    it("does not error when the cursor is on the last thread's mark line", function()
      vim.api.nvim_win_set_cursor(0, { 21, 0 })
      press "]t"
      eq(21, cursor_line())
    end)

    it("uses the user configured lhs", function()
      config.values.mappings.pull_request.next_thread.lhs = "<C-n>"
      utils.get_current_buffer():apply_mappings()
      press "<C-n>"
      eq(6, cursor_line())
    end)
  end)

  describe("in a review diff buffer", function()
    local reviews = require "octo.reviews"
    local orig_get_current_review = reviews.get_current_review
    local level

    local function thread(path, side, start_line, original_line)
      return { path = path, diffSide = side, startLine = start_line, line = start_line, originalLine = original_line }
    end

    before_each(function()
      level = "PR"
      reviews.get_current_review = function()
        return {
          threads = {
            a = thread("foo.lua", "RIGHT", 15, 14),
            b = thread("foo.lua", "RIGHT", 5, 3),
            c = thread("foo.lua", "LEFT", 10, 10),
            d = thread("bar.lua", "RIGHT", 8, 8),
            e = thread("foo.lua", "RIGHT", 15, 15),
          },
          get_level = function()
            return level
          end,
        }
      end
      vim.cmd "enew"
      local bufnr = vim.api.nvim_get_current_buf()
      local lines = {}
      for i = 1, 30 do
        lines[i] = "line " .. i
      end
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
      vim.api.nvim_buf_set_var(bufnr, "octo_diff_props", { split = "RIGHT", path = "foo.lua" })
      utils.apply_mappings("review_diff", bufnr)
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
    end)

    after_each(function()
      reviews.get_current_review = orig_get_current_review
    end)

    it("only considers threads on this side of this file", function()
      eq({ 5, 15 }, file_panel.thread_lines_for_buffer(vim.api.nvim_get_current_buf()))
    end)

    it("uses the original line when reviewing a commit", function()
      level = "COMMIT"
      eq({ 3, 14, 15 }, file_panel.thread_lines_for_buffer(vim.api.nvim_get_current_buf()))
    end)

    it("walks the threads with ]t/[t and stops at the ends of the file", function()
      press "]t"
      eq(5, cursor_line())
      press "]t"
      eq(15, cursor_line())
      press "]t"
      eq(15, cursor_line())
      press "[t"
      eq(5, cursor_line())
      press "[t"
      eq(5, cursor_line())
    end)

    it("reports whether it jumped so a cross-file walk can continue", function()
      vim.api.nvim_win_set_cursor(0, { 15, 0 })
      eq(false, file_panel.jump_to_thread "next")
      eq(true, file_panel.jump_to_thread "prev")
      eq(5, cursor_line())
    end)
  end)
end)
