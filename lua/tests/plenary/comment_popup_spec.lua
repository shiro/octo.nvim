local config = require "octo.config"
local comment_popup = require "octo.ui.comment-popup"
local CommentPopup = comment_popup.CommentPopup
local eq = assert.are.same

---Build a popup without rendering review threads (no GitHub data needed)
---@return CommentPopup
local function new_popup()
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "thread line 1", "thread line 2" })
  -- as after OctoBuffer:render_threads(): nothing unsaved
  vim.bo[bufnr].modified = false
  return setmetatable({ bufnr = bufnr, threads = {} }, CommentPopup)
end

---Open a scratch buffer in a fresh window and place the cursor
---@return integer win, integer[] pos
local function setup_origin()
  vim.cmd "new"
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three", "four" })
  local win = vim.api.nvim_get_current_win()
  local pos = { 3, 2 }
  vim.api.nvim_win_set_cursor(win, pos)
  return win, pos
end

---@param keys string
local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
end

describe("CommentPopup", function()
  before_each(function()
    config.values = config.get_default_values()
  end)

  after_each(function()
    vim.cmd "silent! only!"
  end)

  it("has a configurable close_popup mapping defaulting to <esc>", function()
    eq("<esc>", config.values.mappings.comment_popup.close_popup.lhs)
    eq({}, config.validate_config())
  end)

  for _, key in ipairs { "<esc>", "q" } do
    it("closes on " .. key .. " and restores the original window and cursor", function()
      local orig_win, orig_pos = setup_origin()
      local popup = new_popup()
      popup:open()

      eq(popup.winid, vim.api.nvim_get_current_win())
      eq(popup, comment_popup.get(popup.bufnr))
      -- move around inside the popup; it must not affect the restored position
      vim.api.nvim_win_set_cursor(popup.winid, { 2, 0 })

      press(key)

      eq(false, vim.api.nvim_win_is_valid(popup.winid))
      eq(false, vim.api.nvim_buf_is_valid(popup.bufnr))
      eq(nil, comment_popup.get(popup.bufnr))
      eq(orig_win, vim.api.nvim_get_current_win())
      eq(orig_pos, vim.api.nvim_win_get_cursor(orig_win))
    end)
  end

  it("uses the user configured lhs for close_popup", function()
    config.values.mappings.comment_popup.close_popup.lhs = "<C-q>"
    local orig_win, orig_pos = setup_origin()
    local popup = new_popup()
    popup:open()

    eq("", vim.fn.maparg("<esc>", "n", false, false))
    press "<C-q>"

    eq(false, vim.api.nvim_win_is_valid(popup.winid))
    eq(orig_win, vim.api.nvim_get_current_win())
    eq(orig_pos, vim.api.nvim_win_get_cursor(orig_win))
  end)
end)
