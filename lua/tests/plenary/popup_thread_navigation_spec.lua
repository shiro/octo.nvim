---@diagnostic disable
-- ]t/[t in a review thread popup: the same walk as ]t/[t in the review diff (order,
-- sides, across the changed files), started from the thread the popup shows, ending
-- with that thread shown in a popup as if <cr> (show_threads) was pressed on it.
local config = require "octo.config"
local reviews = require "octo.reviews"
local utils = require "octo.utils"
local comment_popup = require "octo.ui.comment-popup"
local ReviewThread = require("octo.reviews.thread").ReviewThread
local eq = assert.are.same

---@param keys string
local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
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

local function thread(id, path, side, start_line, line)
  return {
    id = id,
    path = path,
    diffSide = side,
    startLine = start_line,
    line = line or start_line,
    originalStartLine = start_line,
    originalLine = line or start_line,
    isOutdated = false,
    isResolved = false,
    isCollapsed = false,
    resolvedBy = vim.NIL,
    comments = {
      nodes = {
        {
          id = "C" .. id,
          body = "body " .. id,
          state = "SUBMITTED",
          author = { login = "me" },
          authorAssociation = "OWNER",
          viewerDidAuthor = true,
          viewerCanUpdate = true,
          viewerCanDelete = true,
          createdAt = "2026-01-01T00:00:00Z",
          lastEditedAt = vim.NIL,
          url = "https://github.com/owner/repo/pull/1#discussion_r1",
          replyTo = vim.NIL,
          originalCommit = { oid = "abc1234", abbreviatedOid = "abc1234" },
          commit = { oid = "abc1234", abbreviatedOid = "abc1234" },
          diffHunk = "@@ -1,3 +1,8 @@\n a\n b\n+c",
          pullRequestReview = { id = "R1" },
          reactionGroups = {},
        },
      },
    },
  }
end

describe("]t/[t in a review thread popup", function()
  local orig_get_current_review = reviews.get_current_review
  local orig_confirm = vim.fn.confirm
  local orig_error, orig_info = utils.error, utils.info
  local errors, infos, confirms, confirm_answer, layout, left_winid, right_winid

  ---A FileEntry stand-in whose diff buffers are created when it is selected
  local function file_entry(path)
    local file = { path = path, pull_request = { repo = "owner/repo", number = 1 } }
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

  ---Where the diff cursor is: { path, side, line }
  local function diff_position(winid)
    winid = winid or vim.api.nvim_get_current_win()
    local _, path = utils.get_split_and_path(vim.api.nvim_win_get_buf(winid))
    local side = winid == left_winid and "LEFT" or "RIGHT"
    return { path, side, vim.api.nvim_win_get_cursor(winid)[1] }
  end

  ---@return CommentPopup
  local function current_popup()
    return assert(comment_popup.get(), "no popup in the current window")
  end

  ---The popup in the current window shows the thread `id`
  local function assert_popup_shows(id)
    local popup = current_popup()
    eq(popup.winid, vim.api.nvim_get_current_win())
    eq(
      { id },
      vim.tbl_map(function(t)
        return t.id
      end, popup.threads)
    )
    assert.is_not_nil(find_line(popup.bufnr, "body " .. id), "popup does not show body " .. id)
    return popup
  end

  ---Open the popup for the threads at `line` of the current file's `side`, by <cr>
  local function show_threads_at(line, side)
    local winid = side == "LEFT" and left_winid or right_winid
    vim.api.nvim_set_current_win(winid)
    vim.api.nvim_win_set_cursor(winid, { line, 0 })
    press "<cr>"
    return current_popup()
  end

  before_each(function()
    config.values = config.get_default_values()
    errors, infos, confirms, confirm_answer = {}, {}, {}, 2
    utils.error = function(msg)
      table.insert(errors, msg)
    end
    utils.info = function(msg)
      table.insert(infos, msg)
    end
    vim.fn.confirm = function(msg)
      table.insert(confirms, msg)
      return confirm_answer
    end

    vim.cmd "only"
    vim.cmd "enew"
    left_winid = vim.api.nvim_get_current_win()
    vim.cmd "belowright vsplit"
    right_winid = vim.api.nvim_get_current_win()

    layout = {
      files = vim.tbl_map(file_entry, { "a.lua", "b.lua", "c.lua" }),
      selected_file_idx = 1,
    }
    function layout:get_current_file()
      return self.files[self.selected_file_idx]
    end
    function layout:on_win_leave() end
    function layout:set_current_file(file, focus)
      for i, f in ipairs(self.files) do
        if f == file then
          self.selected_file_idx = i
        end
      end
      file:load()
      vim.api.nvim_set_current_win(focus == "left" and left_winid or right_winid)
    end

    local review = {
      id = "R1",
      layout = layout,
      -- b.lua has none; aL is on the other side of a.lua
      threads = {
        a1 = thread("a1", "a.lua", "RIGHT", 10, 12),
        a2 = thread("a2", "a.lua", "RIGHT", 30),
        aL = thread("aL", "a.lua", "LEFT", 20),
        c1 = thread("c1", "c.lua", "RIGHT", 8),
      },
      get_level = function()
        return "PR"
      end,
    }
    reviews.get_current_review = function()
      return review
    end

    layout:set_current_file(layout.files[1], "right")
  end)

  after_each(function()
    reviews.get_current_review = orig_get_current_review
    vim.fn.confirm = orig_confirm
    utils.error, utils.info = orig_error, orig_info
    vim.cmd "stopinsert"
    for _, winid in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(winid).relative ~= "" then
        pcall(vim.api.nvim_win_close, winid, true)
      end
    end
    vim.cmd "silent! only!"
    vim.cmd "silent! %bwipeout!"
  end)

  it("is bound in popups without colliding with their other mappings", function()
    local popup_maps = config.values.mappings.comment_popup
    eq("]t", popup_maps.next_thread.lhs)
    eq("[t", popup_maps.prev_thread.lhs)
    for _, section in ipairs { "review_thread", "comment_popup" } do
      for action, m in pairs(config.values.mappings[section]) do
        if action ~= "next_thread" and action ~= "prev_thread" then
          assert.is_true(m.lhs ~= "]t" and m.lhs ~= "[t", section .. "." .. action .. " uses " .. m.lhs)
        end
      end
    end
    eq({}, config.validate_config())

    local popup = show_threads_at(11, "RIGHT")
    for _, lhs in ipairs { "]t", "[t" } do
      eq(1, vim.fn.maparg(lhs, "n", false, true).buffer)
    end
    eq(popup.bufnr, vim.api.nvim_get_current_buf())
  end)

  it("walks the threads of the file and shows each in the popup", function()
    -- opened from inside a1's line range (10..12)
    local first = show_threads_at(11, "RIGHT")
    assert_popup_shows "a1"

    press "]t"
    local second = assert_popup_shows "a2"
    eq({ "a.lua", "RIGHT", 30 }, diff_position(right_winid))
    -- the previous popup is gone, the new one is the file's popup
    eq(false, vim.api.nvim_buf_is_valid(first.bufnr))
    eq(second, layout.files[1].current_popup)
    eq(right_winid, second.orig_win)
    eq({ 30, 0 }, second.orig_pos)

    -- back to a1 (its sign line, not the line the first popup was opened from);
    -- aL on the LEFT side is not part of the RIGHT side's walk
    press "[t"
    assert_popup_shows "a1"
    eq({ "a.lua", "RIGHT", 10 }, diff_position(right_winid))
    eq({}, errors)
  end)

  it("continues in the next/previous file with threads", function()
    show_threads_at(30, "RIGHT")
    press "]t"
    -- b.lua has no threads: skipped without being opened
    local popup = assert_popup_shows "c1"
    eq(3, layout.selected_file_idx)
    eq(nil, layout.files[2].right_bufid)
    eq("c.lua", popup.path)
    eq({ "c.lua", "RIGHT", 8 }, diff_position(right_winid))
    eq(layout.files[3].current_popup, popup)

    press "[t"
    assert_popup_shows "a2"
    eq(1, layout.selected_file_idx)
    eq({ "a.lua", "RIGHT", 30 }, diff_position(right_winid))
    eq({}, errors)
  end)

  it("keeps the popup open at either end of the walk", function()
    local popup = show_threads_at(11, "RIGHT")
    press "[t"
    eq({ "No previous review thread" }, infos)
    eq(popup, current_popup())
    eq(true, vim.api.nvim_win_is_valid(popup.winid))
    eq({ "a.lua", "RIGHT", 11 }, diff_position(right_winid))

    layout:set_current_file(layout.files[3], "right")
    infos = {}
    popup = show_threads_at(8, "RIGHT")
    press "]t"
    eq({ "No next review thread" }, infos)
    eq(popup, current_popup())
    eq({ "c.lua", "RIGHT", 8 }, diff_position(right_winid))
  end)

  it("asks before discarding unsaved edits, and stays when declined", function()
    local popup = show_threads_at(11, "RIGHT")
    local body = assert(find_line(popup.bufnr, "body a1"))
    vim.api.nvim_buf_set_lines(popup.bufnr, body - 1, body, false, { "edited" })
    assert.is_true(popup:has_unsaved_changes())

    press "]t"
    eq({ "Discard unsaved changes to the review comment?" }, confirms)
    eq(popup, current_popup())
    assert.is_not_nil(find_line(popup.bufnr, "edited"))
    eq({ "a.lua", "RIGHT", 11 }, diff_position(right_winid))

    confirm_answer = 1
    press "]t"
    eq(2, #confirms)
    eq(false, vim.api.nvim_buf_is_valid(popup.bufnr))
    assert_popup_shows "a2"
  end)

  it("does not ask at the end of the walk, where nothing is discarded", function()
    local popup = show_threads_at(11, "RIGHT")
    local body = assert(find_line(popup.bufnr, "body a1"))
    vim.api.nvim_buf_set_lines(popup.bufnr, body - 1, body, false, { "edited" })
    press "[t"
    eq({}, confirms)
    eq({ "No previous review thread" }, infos)
    assert.is_not_nil(find_line(popup.bufnr, "edited"))
  end)

  it("returns to the thread navigated to on <esc>", function()
    show_threads_at(11, "RIGHT")
    press "]t"
    press "<esc>"
    eq(nil, comment_popup.get())
    eq(right_winid, vim.api.nvim_get_current_win())
    eq({ "a.lua", "RIGHT", 30 }, diff_position())

    -- also after a jump to another file
    show_threads_at(30, "RIGHT")
    press "]t"
    press "q"
    eq(right_winid, vim.api.nvim_get_current_win())
    eq({ "c.lua", "RIGHT", 8 }, diff_position())
  end)

  describe("from a new thread (draft)", function()
    local function open_draft(line)
      vim.api.nvim_set_current_win(right_winid)
      vim.api.nvim_win_set_cursor(right_winid, { line, 0 })
      return comment_popup.open_threads {
        threads = {
          ReviewThread:stub {
            line1 = line,
            line2 = line,
            file_path = "a.lua",
            split = "RIGHT",
            diff_hunk = "@@ -1,3 +1,8 @@\n a\n b\n+c",
            commit = "abc1234",
            commit_abbrev = "abc1234",
            review_id = "R1",
          },
        },
        repo = "owner/repo",
        number = 1,
        side = "RIGHT",
        path = "a.lua",
        file = layout.files[1],
      }
    end

    it("walks from the draft's line and drops an untouched draft silently", function()
      local draft = open_draft(20)
      press "]t"
      eq({}, confirms)
      eq(false, vim.api.nvim_buf_is_valid(draft.bufnr))
      assert_popup_shows "a2"

      draft = open_draft(20)
      press "[t"
      eq({}, confirms)
      assert_popup_shows "a1"
      eq({ "a.lua", "RIGHT", 10 }, diff_position(right_winid))
    end)

    it("asks before discarding a draft with text", function()
      local draft = open_draft(20)
      local last = vim.api.nvim_buf_line_count(draft.bufnr) - 1
      vim.api.nvim_buf_set_lines(draft.bufnr, last - 1, last, false, { "draft text" })
      assert.is_true(draft:has_unsaved_changes())
      press "]t"
      eq({ "Discard unsaved changes to the review comment?" }, confirms)
      eq(draft, current_popup())
      assert.is_not_nil(find_line(draft.bufnr, "draft text"))
    end)
  end)
end)
