local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
local utils = require "octo.utils"
local vim = vim

local M = {}

---Open popups indexed by their buffer number
---@type { [integer]: CommentPopup }
local popups = {}

---@class CommentPopup
---@field bufnr integer
---@field winid integer
---@field threads any[]
---@field octo_buffer OctoBuffer
---@field repo string
---@field number integer
---@field side string
---@field path string
---@field orig_win integer?
---@field orig_pos integer[]?
---@field leave_autocmd integer?
---@field show_above boolean?
---@field max_height integer?
local CommentPopup = {}
CommentPopup.__index = CommentPopup

---Popup buffer name. Unique: a popup for a new thread may sit on the same line as
---one for existing threads (two names cannot be the same, E95).
---@param repo string
---@param side string
---@param path string
---@param line integer
---@return string
local function popup_bufname(repo, side, path, line)
  local base = string.format("octo://%s/review/popup/threads/%s%s:%d", repo, side, "/" .. path, line)
  local name, n = base, 1
  while vim.fn.bufnr(name) ~= -1 do
    n = n + 1
    name = string.format("%s#%d", base, n)
  end
  return name
end

---Create and initialize popup
---@param opts {threads: any[], repo: string, number: integer, side: string, path: string}
---@return CommentPopup
function CommentPopup:new(opts)
  ---@type CommentPopup
  local this = {
    threads = opts.threads,
    repo = opts.repo,
    number = opts.number,
    side = opts.side,
    path = opts.path,
    winid = nil,
  }

  -- Create buffer
  this.bufnr = vim.api.nvim_create_buf(false, true)

  -- Set buffer name
  local line = this.threads[1].originalStartLine or this.threads[1].originalLine
  if line == vim.NIL or not line then
    line = 0
  end
  line = tonumber(line) or 0
  vim.api.nvim_buf_set_name(this.bufnr, popup_bufname(this.repo, this.side, this.path, line))

  -- Create OctoBuffer and render
  this.octo_buffer = OctoBuffer:new {
    bufnr = this.bufnr,
    number = this.number,
    repo = this.repo,
  }
  this.octo_buffer:render_threads(this.threads)
  this.octo_buffer:configure()
  -- Wipe the buffer with its window. Besides cleanup, this makes `:q` refuse
  -- (E37) to drop unsaved edits instead of silently hiding them.
  vim.bo[this.bufnr].bufhidden = "wipe"

  setmetatable(this, self)
  return this
end

---Open floating window popup at cursor line
---@param opts? { edit_body: boolean? } edit_body: put the cursor on the last comment's
---body in insert mode, as upstream does for a new comment
function CommentPopup:open(opts)
  opts = opts or {}
  if not vim.api.nvim_buf_is_valid(self.bufnr) then
    return
  end

  -- A visual selection (range comment) would otherwise carry over into the popup
  local mode = vim.api.nvim_get_mode().mode
  if mode == "v" or mode == "V" or mode == "\22" then
    vim.cmd "normal! \27"
  end

  -- Save original window and cursor position
  self.orig_win = vim.api.nvim_get_current_win()
  self.orig_pos = vim.api.nvim_win_get_cursor(self.orig_win)

  local bufnr = self.bufnr
  local line_count = vim.api.nvim_buf_line_count(bufnr)

  -- Calculate content height (min 3 lines for border)
  local content_height = math.max(3, line_count + 2)

  -- Get screen dimensions
  local screen_height = vim.o.lines
  local screen_width = vim.o.columns

  -- Screen row of the cursor (1-based): the popup is placed relative to it, the
  -- buffer line number says nothing about the room above/below
  local cursor_row = vim.fn.win_screenpos(0)[1] + vim.fn.winline() - 1

  -- Determine if we show above or below (minus the rows below the editor area:
  -- statusline/cmdline)
  local space_below = screen_height - vim.o.cmdheight - cursor_row - 1
  local space_above = cursor_row - 1

  -- Below the cursor line unless only the room above fits it; when neither does,
  -- the side with more room, the popup shrunk to it. The border takes 2 rows.
  local BORDER = 2
  local show_above = space_below < content_height + BORDER
    and (space_above >= content_height + BORDER or space_above > space_below)
  local room = math.max(1, (show_above and space_above or space_below) - BORDER)
  local popup_height = math.min(content_height, room)
  self.show_above = show_above
  -- room the popup may grow into (e.g. a reply added in it)
  self.max_height = math.max(popup_height, room)

  -- Full width; below: starts on the line after the cursor, above: its bottom border
  -- ends on the line before the cursor
  local win_opts = {
    relative = "cursor",
    width = screen_width,
    height = popup_height,
    row = show_above and -(popup_height + BORDER) or 1,
    col = 0,
    border = "rounded",
    style = "minimal",
    zindex = 50,
  }

  self.winid = vim.api.nvim_open_win(self.bufnr, true, win_opts)
  popups[self.bufnr] = self

  -- Close popup on losing focus, unless it holds unsaved edits
  self.leave_autocmd = vim.api.nvim_create_autocmd("WinLeave", {
    buffer = self.bufnr,
    callback = function()
      self:on_leave()
    end,
  })
  -- However the buffer goes away (close(), `:q!`, ...), forget the popup
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = self.bufnr,
    once = true,
    callback = function()
      self:forget()
    end,
  })

  -- Set 'q' to close popup
  vim.keymap.set("n", "q", function()
    self:request_close()
  end, { buffer = self.bufnr, noremap = true })

  -- Popup specific mappings (e.g. `close_popup`, <esc> by default)
  utils.apply_mappings("comment_popup", self.bufnr)

  -- Follow the content height, e.g. when a reply is added in the popup
  vim.api.nvim_buf_attach(self.bufnr, false, {
    on_lines = function()
      if not popups[self.bufnr] then
        return true -- detach
      end
      vim.schedule(function()
        self:fit_height()
      end)
    end,
  })

  if opts.edit_body then
    -- like upstream's `normal! Gk` + startinsert: the last comment's body ends one
    -- line above the buffer end
    local last = math.max(1, vim.api.nvim_buf_line_count(self.bufnr) - 1)
    vim.api.nvim_win_set_cursor(self.winid, { last, 0 })
    vim.cmd "startinsert"
  end
end

---Resize the popup window to its buffer's line count, within the room it was opened with
function CommentPopup:fit_height()
  if not (self.winid and vim.api.nvim_win_is_valid(self.winid)) or not vim.api.nvim_buf_is_valid(self.bufnr) then
    return
  end
  local height = math.min(math.max(1, vim.api.nvim_buf_line_count(self.bufnr)), self.max_height or 1)
  local current = vim.api.nvim_win_get_height(self.winid)
  if height <= current then
    return -- never shrink under the user while they edit
  end
  local cfg = { height = height }
  if self.show_above then
    -- keep the bottom edge just above the commented line
    local win_cfg = vim.api.nvim_win_get_config(self.winid)
    cfg.relative = win_cfg.relative
    cfg.win = win_cfg.win
    cfg.row = win_cfg.row - (height - current)
    cfg.col = win_cfg.col
  end
  pcall(vim.api.nvim_win_set_config, self.winid, cfg)
end

---Whether the popup buffer holds comment edits that were not written with `:w`.
---A save clears 'modified' synchronously when it sends the mutations, so a popup
---whose save is still in flight has no unsaved changes and can close: the save
---completes in the background (OctoBuffer callbacks skip the wiped buffer).
---A buffer that is modified but whose comment bodies all still match what was
---saved (an untouched new thread or reply placeholder, text typed and erased)
---has nothing worth keeping: closing it discards nothing and creates nothing.
---@return boolean
function CommentPopup:has_unsaved_changes()
  if not (self.bufnr ~= nil and vim.api.nvim_buf_is_valid(self.bufnr) and vim.bo[self.bufnr].modified) then
    return false
  end
  local buffer = self.octo_buffer
  if not buffer or not buffer.commentsMetadata then
    return true
  end
  local ok = pcall(buffer.update_metadata, buffer)
  if not ok then
    return true
  end
  for _, metadata in ipairs(buffer.commentsMetadata) do
    if utils.trim(metadata.body or "") ~= utils.trim(metadata.savedBody or "") then
      return true
    end
  end
  return false
end

---WinLeave: close the popup, but keep it open (and its edits) when it has unsaved changes
function CommentPopup:on_leave()
  if self:has_unsaved_changes() then
    utils.info "Review comment popup has unsaved changes: kept open. Save with :w, or close it with q to discard"
    return
  end
  self:close_and_restore()
end

---Close on user request (`q`, `close_popup`): confirm before discarding unsaved edits
---@return boolean closed
function CommentPopup:request_close()
  if self:has_unsaved_changes() then
    if vim.fn.confirm("Discard unsaved changes to the review comment?", "&Yes\n&No", 2) ~= 1 then
      return false
    end
  end
  self:close_and_restore()
  return true
end

---Drop the popup from the registry and its autocmds (the buffer is gone or going)
function CommentPopup:forget()
  if popups[self.bufnr] == self then
    popups[self.bufnr] = nil
  end
  -- Drop the WinLeave autocmd first so closing the window does not re-enter close_and_restore
  if self.leave_autocmd then
    pcall(vim.api.nvim_del_autocmd, self.leave_autocmd)
    self.leave_autocmd = nil
  end
end

---Close popup and restore the window and cursor position it was opened from.
---Unconditional: unsaved edits are dropped, see request_close() for the safe variant.
function CommentPopup:close_and_restore()
  self:close()
  local orig_win, orig_pos = self.orig_win, self.orig_pos
  if orig_win and vim.api.nvim_win_is_valid(orig_win) then
    pcall(vim.api.nvim_set_current_win, orig_win)
    if orig_pos then
      pcall(vim.api.nvim_win_set_cursor, orig_win, orig_pos)
    end
  end
end

---Close popup and cleanup (unconditional, unsaved edits are dropped)
function CommentPopup:close()
  self:forget()
  if self.winid and vim.api.nvim_win_is_valid(self.winid) then
    vim.api.nvim_win_close(self.winid, true)
  end
  if self.bufnr and vim.api.nvim_buf_is_valid(self.bufnr) then
    vim.api.nvim_buf_delete(self.bufnr, { force = true })
  end
end

---Check if popup is valid
---@return boolean
function CommentPopup:is_valid()
  return vim.api.nvim_win_is_valid(self.winid) and vim.api.nvim_buf_is_valid(self.bufnr)
end

---Open review threads in a popup at the cursor of the diff window: existing threads
---(show_threads) as well as the stub of a new thread (add_review_comment/suggestion).
---Owns the "one popup per file" rule: a popup left open with unsaved edits is
---refocused instead of being replaced (and its edits lost), any other is closed.
---@param opts {
---  threads: any[],
---  repo: string,
---  number: integer,
---  side: string,
---  path: string,
---  file: { current_popup: CommentPopup? }?,
---  edit_body: boolean?,
---  on_render: fun(popup: CommentPopup)?,
---}
---on_render runs once the threads are rendered, before the window opens (e.g. to
---write a suggestion template into the new comment)
---@return CommentPopup?
function M.open_threads(opts)
  local file = opts.file
  local previous = file and file.current_popup
  if previous and previous:has_unsaved_changes() and previous.winid and vim.api.nvim_win_is_valid(previous.winid) then
    vim.api.nvim_set_current_win(previous.winid)
    utils.info "This review comment popup has unsaved changes: save with :w or close it with q first"
    return nil
  end
  if previous then
    previous:close()
  end

  local popup = CommentPopup:new {
    threads = opts.threads,
    repo = opts.repo,
    number = opts.number,
    side = opts.side,
    path = opts.path,
  }
  if opts.on_render then
    opts.on_render(popup)
  end
  popup:open { edit_body = opts.edit_body }
  if file then
    file.current_popup = popup
  end
  return popup
end

---Get the popup displayed in the given buffer
---@param bufnr integer?
---@return CommentPopup?
function M.get(bufnr)
  return popups[bufnr or vim.api.nvim_get_current_buf()]
end

---Diff buffer line the popup's threads are anchored on, i.e. where their signs are
---drawn: the walk to the next thread starts from the last of them, the walk to the
---previous one from the first, so neither shows a thread of this popup again.
---A new thread (draft) has no sign yet: its first commented line stands in for it.
---@param commit_level boolean|string see file-panel.thread_sign_line
---@return integer? first, integer? last
function CommentPopup:anchor_lines(commit_level)
  local thread_sign_line = require("octo.reviews.file-panel").thread_sign_line
  local first, last ---@type integer?, integer?
  for _, thread in ipairs(self.threads or {}) do
    local line = thread_sign_line(thread, commit_level)
    if not line then
      for _, candidate in ipairs { thread.originalStartLine, thread.originalLine } do
        if type(candidate) == "number" then
          line = candidate
          break
        end
      end
    end
    if line then
      first = first and math.min(first, line) or line
      last = last and math.max(last, line) or line
    end
  end
  return first, last
end

---Move to the next/previous review thread from this popup and show it in a popup:
---the same walk (order, sides, files) as ]t/[t in the diff, started from the
---thread shown here, then show_threads at the line it lands on. As if the popup
---was closed, the cursor moved in the diff and <cr> pressed there: the new popup
---returns (q/<esc>) to the thread's line in the diff, not to where this one was
---opened from.
---At either end of the walk the popup stays open. Unsaved edits are handled like
---q/<esc>: confirm before discarding them, stay when declined.
---@param direction "next"|"prev"
function CommentPopup:goto_thread(direction)
  local file_panel = require "octo.reviews.file-panel"
  local review = require("octo.reviews").get_current_review()
  local diff_win = self.orig_win
  local diff_buf = diff_win and vim.api.nvim_win_is_valid(diff_win) and vim.api.nvim_win_get_buf(diff_win)
  local split, path
  if diff_buf then
    split, path = utils.get_split_and_path(diff_buf)
  end
  if not review or not diff_buf or split ~= self.side or path ~= self.path then
    utils.error "Cannot find the review diff this comment popup was opened from"
    return
  end

  local first, last = self:anchor_lines(file_panel.commit_level(review))
  local anchor = (direction == "next" and last or first) or (self.orig_pos and self.orig_pos[1])
  local target = anchor and file_panel.find_thread_target(diff_buf, anchor, direction)
  if not target then
    utils.info(direction == "next" and "No next review thread" or "No previous review thread")
    return
  end

  -- the regular close path: prompts for unsaved edits, returns to the diff window
  if not self:request_close() then
    return
  end
  if file_panel.goto_thread_target(target, diff_win) then
    require("octo.reviews.thread-panel").show_review_threads()
  end
end

---Next/previous review thread from the popup in the current buffer
---@param direction "next"|"prev"
function M.goto_thread(direction)
  local popup = M.get()
  if popup then
    popup:goto_thread(direction)
  end
end

---Close the popup in the current buffer and return to the window it was opened from,
---after confirmation when it has unsaved changes
function M.close_current()
  local popup = M.get()
  if popup then
    popup:request_close()
  end
end

M.CommentPopup = CommentPopup
return M
