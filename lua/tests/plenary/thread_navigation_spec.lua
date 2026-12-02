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

    it("reports whether it found a thread", function()
      vim.api.nvim_win_set_cursor(0, { 15, 0 })
      eq(false, file_panel.jump_to_thread "next")
      eq(true, file_panel.jump_to_thread "prev")
      eq(5, cursor_line())
    end)
  end)

  describe("find_file_thread", function()
    local function thread(path, side, start_line, original_line)
      return { path = path, diffSide = side, startLine = start_line, originalLine = original_line or start_line }
    end

    local paths = { "a.lua", "b.lua", "c.lua", "d.lua", "e.lua" }
    -- a.lua, c.lua and e.lua have no threads
    local threads = {
      thread("d.lua", "RIGHT", 40, 4),
      thread("b.lua", "RIGHT", 20, 2),
      thread("d.lua", "RIGHT", 7, 30),
      thread("b.lua", "LEFT", 5, 50),
      thread("d.lua", "LEFT", 12),
      thread("zzz.lua", "RIGHT", 1), -- not in the file list
    }

    it("lands on the first thread of the next file with threads, skipping files without", function()
      eq({ idx = 2, line = 5, side = "LEFT" }, file_panel.find_file_thread(paths, 1, threads, "next", false, "RIGHT"))
      eq({ idx = 4, line = 7, side = "RIGHT" }, file_panel.find_file_thread(paths, 2, threads, "next", false, "RIGHT"))
      eq({ idx = 4, line = 7, side = "RIGHT" }, file_panel.find_file_thread(paths, 3, threads, "next", false, "LEFT"))
    end)

    it("lands on the last thread of the previous file with threads", function()
      eq({ idx = 4, line = 40, side = "RIGHT" }, file_panel.find_file_thread(paths, 5, threads, "prev", false, "RIGHT"))
      eq({ idx = 2, line = 20, side = "RIGHT" }, file_panel.find_file_thread(paths, 4, threads, "prev", false, "RIGHT"))
      eq({ idx = 2, line = 20, side = "RIGHT" }, file_panel.find_file_thread(paths, 3, threads, "prev", false, "LEFT"))
    end)

    it("uses the original line when reviewing a commit", function()
      eq({ idx = 4, line = 4, side = "RIGHT" }, file_panel.find_file_thread(paths, 3, threads, "next", true, "RIGHT"))
      eq({ idx = 2, line = 50, side = "LEFT" }, file_panel.find_file_thread(paths, 3, threads, "prev", true, "RIGHT"))
    end)

    it("uses the selected lines of a range made from the commit being reviewed", function()
      local mapped = thread("c.lua", "RIGHT", 60, 61)
      mapped.commitAnchor = { commit = "commitsha", startLine = 6, line = 8 }
      local with_mapped = vim.list_extend({ mapped }, threads)
      eq(
        { idx = 3, line = 6, side = "RIGHT" },
        file_panel.find_file_thread(paths, 2, with_mapped, "next", "commitsha", "RIGHT")
      )
      -- another commit's view: like any thread GitHub has at the head
      eq(
        { idx = 3, line = 61, side = "RIGHT" },
        file_panel.find_file_thread(paths, 2, with_mapped, "next", "othersha", "RIGHT")
      )
      eq(60, file_panel.thread_sign_line(mapped, false))
    end)

    it("does not wrap around past either end of the file list", function()
      assert.is_nil(file_panel.find_file_thread(paths, 4, threads, "next", false, "RIGHT"))
      assert.is_nil(file_panel.find_file_thread(paths, 5, threads, "next", false, "RIGHT"))
      assert.is_nil(file_panel.find_file_thread(paths, 2, threads, "prev", false, "RIGHT"))
      assert.is_nil(file_panel.find_file_thread(paths, 1, threads, "prev", false, "RIGHT"))
    end)

    it("never targets the current file", function()
      assert.is_nil(file_panel.find_file_thread({ "b.lua" }, 1, threads, "next", false, "RIGHT"))
      assert.is_nil(file_panel.find_file_thread({ "b.lua" }, 1, threads, "prev", false, "RIGHT"))
    end)

    it("prefers the current side, then RIGHT, on a line tie", function()
      local tied = { thread("b.lua", "LEFT", 9), thread("b.lua", "RIGHT", 9) }
      eq("LEFT", file_panel.find_file_thread(paths, 1, tied, "next", false, "LEFT").side)
      eq("RIGHT", file_panel.find_file_thread(paths, 1, tied, "next", false, "RIGHT").side)
      eq("RIGHT", file_panel.find_file_thread(paths, 1, tied, "next", false, nil).side)
      eq("LEFT", file_panel.find_file_thread(paths, 3, tied, "prev", false, "LEFT").side)
    end)

    it("ignores threads without a line", function()
      local no_line = { thread("b.lua", "RIGHT", vim.NIL, vim.NIL), thread("d.lua", "RIGHT", 3) }
      eq({ idx = 4, line = 3, side = "RIGHT" }, file_panel.find_file_thread(paths, 1, no_line, "next", false, "RIGHT"))
    end)

    it("handles an empty file list or review without threads", function()
      assert.is_nil(file_panel.find_file_thread({}, 1, threads, "next", false, "RIGHT"))
      assert.is_nil(file_panel.find_file_thread(paths, 1, {}, "next", false, "RIGHT"))
    end)
  end)

  describe("across the files of a review", function()
    local reviews = require "octo.reviews"
    local orig_get_current_review = reviews.get_current_review
    local layout, left_winid, right_winid

    local function thread(path, side, line)
      return { path = path, diffSide = side, startLine = line, line = line, originalLine = line }
    end

    ---A FileEntry stand-in whose diff buffers are created when it is selected
    local function file_entry(path)
      local file = { path = path }
      function file:get_win(split)
        return split:lower() == "left" and left_winid or right_winid
      end
      function file:get_buf(split)
        return self[split:lower() .. "_bufid"]
      end
      function file:load()
        for _, split in ipairs { "LEFT", "RIGHT" } do
          local bufnr = self:get_buf(split)
          if not bufnr then
            bufnr = vim.api.nvim_create_buf(false, true)
            local lines = {}
            for i = 1, 50 do
              lines[i] = path .. " " .. split .. " " .. i
            end
            vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
            vim.api.nvim_buf_set_var(bufnr, "octo_diff_props", { split = split, path = path })
            utils.apply_mappings("review_diff", bufnr)
            self[split:lower() .. "_bufid"] = bufnr
          end
          vim.api.nvim_win_set_buf(self:get_win(split), bufnr)
        end
      end
      return file
    end

    local function current()
      local _, path = utils.get_split_and_path(vim.api.nvim_get_current_buf())
      local side = vim.api.nvim_get_current_win() == left_winid and "LEFT" or "RIGHT"
      return { path, side, cursor_line() }
    end

    before_each(function()
      vim.cmd "only"
      vim.cmd "enew"
      left_winid = vim.api.nvim_get_current_win()
      vim.cmd "belowright vsplit"
      right_winid = vim.api.nvim_get_current_win()

      layout = {
        files = vim.tbl_map(file_entry, { "a.lua", "b.lua", "c.lua", "d.lua" }),
        selected_file_idx = 1,
        set_calls = 0,
      }
      function layout:get_current_file()
        return self.files[self.selected_file_idx]
      end
      -- called by octo's WinLeave autocmd
      function layout:on_win_leave() end
      function layout:set_current_file(file, focus)
        self.set_calls = self.set_calls + 1
        for i, f in ipairs(self.files) do
          if f == file then
            self.selected_file_idx = i
          end
        end
        file:load()
        vim.api.nvim_set_current_win(focus == "left" and left_winid or right_winid)
      end

      local review = {
        layout = layout,
        threads = {
          a1 = thread("a.lua", "RIGHT", 10),
          a2 = thread("a.lua", "RIGHT", 30),
          c1 = thread("c.lua", "LEFT", 8),
          c2 = thread("c.lua", "RIGHT", 25),
          d1 = thread("d.lua", "RIGHT", 4),
        },
        get_level = function()
          return "PR"
        end,
      }
      reviews.get_current_review = function()
        return review
      end

      layout:set_current_file(layout.files[1], "right")
      layout.set_calls = 0
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
    end)

    after_each(function()
      reviews.get_current_review = orig_get_current_review
      vim.cmd "only"
    end)

    it("continues ]t in the next file with threads and [t in the previous one", function()
      press "]t"
      eq({ "a.lua", "RIGHT", 10 }, current())
      press "]t"
      eq({ "a.lua", "RIGHT", 30 }, current())
      -- b.lua has no threads: it is skipped without being opened
      press "]t"
      eq({ "c.lua", "LEFT", 8 }, current())
      eq(3, layout.selected_file_idx)
      eq(nil, layout.files[2].right_bufid)
      -- within a file only the current side is walked
      press "]t"
      eq({ "d.lua", "RIGHT", 4 }, current())
      press "]t"
      eq({ "d.lua", "RIGHT", 4 }, current())

      press "[t"
      eq({ "c.lua", "RIGHT", 25 }, current())
      press "[t"
      eq({ "a.lua", "RIGHT", 30 }, current())
      press "[t"
      eq({ "a.lua", "RIGHT", 10 }, current())
      press "[t"
      eq({ "a.lua", "RIGHT", 10 }, current())
    end)

    it("stops at either end of the file list without switching files", function()
      layout:set_current_file(layout.files[4], "right")
      layout.set_calls = 0
      vim.api.nvim_win_set_cursor(0, { 4, 0 })
      eq(false, file_panel.jump_to_thread "next")
      eq(0, layout.set_calls)
      eq({ "d.lua", "RIGHT", 4 }, current())

      layout:set_current_file(layout.files[1], "right")
      layout.set_calls = 0
      vim.api.nvim_win_set_cursor(0, { 10, 0 })
      eq(false, file_panel.jump_to_thread "prev")
      eq(0, layout.set_calls)
      eq({ "a.lua", "RIGHT", 10 }, current())
    end)

    it("leaves the cursor alone when the target file failed to load", function()
      vim.api.nvim_win_set_cursor(0, { 40, 0 })
      layout.set_current_file = function() end
      eq(true, file_panel.jump_to_thread "next")
      eq({ "a.lua", "RIGHT", 40 }, current())
    end)
  end)
end)
