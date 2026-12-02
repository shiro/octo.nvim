-- Heavily derived from `diffview.nvim`: https://github.com/sindrets/diffview.nvim/blob/main/lua/diffview/file-panel.lua
-- https://github.com/sindrets/diffview.nvim/blob/main/lua/diffview/file-panel.lua

local utils = require "octo.utils"
local config = require "octo.config"
local constants = require "octo.constants"
local renderer = require "octo.reviews.renderer"
local M = {}

local name_counter = 1
local header_size = 1

---@class FilePanel
---@field files FileEntry[]
---@field size integer
---@field bufid integer
---@field winid integer
---@field render_data RenderData
local FilePanel = {}
FilePanel.__index = FilePanel

FilePanel.winopts = {
  relativenumber = false,
  number = false,
  list = false,
  winfixwidth = true,
  winfixheight = true,
  foldenable = false,
  spell = false,
  wrap = false,
  cursorline = true,
  cursorlineopt = "line",
  signcolumn = "yes",
  foldmethod = "manual",
  foldcolumn = "0",
  scrollbind = false,
  cursorbind = false,
  diff = false,
  winhl = table.concat({
    "EndOfBuffer:OctoEndOfBuffer",
    "Normal:OctoNormal",
    "WinSeparator:OctoWinSeparator",
    "SignColumn:OctoNormal",
    "StatusLine:OctoStatusLine",
    "StatusLineNC:OctoStatuslineNC",
  }, ","),
}

FilePanel.bufopts = {
  swapfile = false,
  buftype = "nofile",
  modifiable = false,
  filetype = "octo_panel",
  bufhidden = "hide",
}

---FilePanel constructor.
---@param files FileEntry[]
---@return FilePanel
function FilePanel:new(files)
  local conf = config.values
  local this = {
    files = files,
    size = conf.file_panel.size,
  }

  setmetatable(this, self)
  return this
end

function FilePanel:is_open()
  local valid = self.winid and vim.api.nvim_win_is_valid(self.winid)
  if not valid then
    self.winid = nil
  end
  return valid
end

function FilePanel:is_focused()
  return self:is_open() and vim.api.nvim_get_current_win() == self.winid
end

---@param open_if_closed boolean
function FilePanel:focus(open_if_closed)
  if self:is_open() then
    vim.api.nvim_set_current_win(self.winid)
  elseif open_if_closed then
    self:open()
  end
end

function FilePanel:open()
  if not self:buf_loaded() then
    self:init_buffer()
  end
  if self:is_open() then
    return
  end

  local conf = config.values
  self.size = conf.file_panel.size
  --vim.cmd("wincmd H")
  --vim.cmd("vsp")
  --vim.cmd("vertical resize " .. self.width)
  vim.cmd "sp"
  vim.cmd "wincmd J"
  vim.cmd("resize " .. self.size)
  self.winid = vim.api.nvim_get_current_win()

  vim.cmd("buffer " .. self.bufid)

  for k, v in pairs(FilePanel.winopts) do
    vim.api.nvim_set_option_value(k, v, { win = self.winid, scope = "local" })
  end

  vim.cmd ":wincmd ="
end

function FilePanel:close()
  if self:is_open() and #vim.api.nvim_tabpage_list_wins(0) > 1 then
    pcall(vim.api.nvim_win_hide, self.winid)
  end
end

function FilePanel:destroy()
  if self:buf_loaded() then
    self:close()
    pcall(vim.api.nvim_buf_delete, self.bufid, { force = true })
  else
    self:close()
  end
end

function FilePanel:toggle()
  if self:is_open() then
    self:close()
  else
    self:open()
  end
end

function FilePanel:buf_loaded()
  return self.bufid and vim.api.nvim_buf_is_loaded(self.bufid)
end

function FilePanel:init_buffer()
  local bn = vim.api.nvim_create_buf(false, false)

  for k, v in pairs(FilePanel.bufopts) do
    vim.api.nvim_set_option_value(k, v, { buf = bn })
  end

  local bufname = "OctoChangedFiles-" .. name_counter
  name_counter = name_counter + 1
  local ok = pcall(vim.api.nvim_buf_set_name, bn, bufname)
  if not ok then
    utils.wipe_named_buffer(bufname)
    vim.api.nvim_buf_set_name(bn, bufname)
  end
  self.bufid = bn
  self.render_data = renderer.RenderData:new(bufname)
  utils.apply_mappings("file_panel", self.bufid)
  self:render()
  self:redraw()

  return bn
end

function FilePanel:get_file_at_cursor()
  if not (self:is_open() and self:buf_loaded()) then
    return
  end

  local cursor = vim.api.nvim_win_get_cursor(self.winid)
  local line = cursor[1]
  return self.files[utils.clamp(line - header_size, 1, #self.files)]
end

function FilePanel:highlight_file(file)
  if not (self:is_open() and self:buf_loaded()) then
    return
  end

  for i, f in ipairs(self.files) do
    if f == file then
      pcall(vim.api.nvim_win_set_cursor, self.winid, { i + header_size, 0 })
      vim.api.nvim_buf_clear_namespace(self.bufid, constants.OCTO_FILE_PANEL_NS, 0, -1)
      local line = i + header_size - 1
      vim.api.nvim_buf_set_extmark(self.bufid, constants.OCTO_FILE_PANEL_NS, line, 0, {
        end_line = line + 1,
        hl_group = "OctoFilePanelSelectedFile",
      })
    end
  end
end

function FilePanel:highlight_prev_file()
  if not (self:is_open() and self:buf_loaded()) or #self.files == 0 then
    return
  end

  local cur = self:get_file_at_cursor()
  for i, f in ipairs(self.files) do
    if f == cur then
      local line = utils.clamp(i + header_size - 1, header_size + 1, #self.files + header_size)
      pcall(vim.api.nvim_win_set_cursor, self.winid, { line, 0 })
    end
  end
end

function FilePanel:highlight_next_file()
  if not (self:is_open() and self:buf_loaded()) or #self.files == 0 then
    return
  end

  local cur = self:get_file_at_cursor()
  for i, f in ipairs(self.files) do
    if f == cur then
      local line = utils.clamp(i + header_size + 1, header_size, #self.files + header_size)
      pcall(vim.api.nvim_win_set_cursor, self.winid, { line, 0 })
    end
  end
end

function FilePanel:render()
  local current_review = require("octo.reviews").get_current_review()
  if not current_review then
    return
  end

  if not self.render_data then
    return
  end

  self.render_data:clear()
  local line_idx = 0
  local lines = self.render_data.lines
  local function add_hl(...)
    self.render_data:add_hl(...)
  end

  local conf = config.values
  local strlen = vim.fn.strlen
  local s = "Files changed"
  add_hl("OctoFilePanelTitle", line_idx, 0, #s)
  local change_count = string.format("%s%d%s", conf.left_bubble_delimiter, #self.files, conf.right_bubble_delimiter)
  add_hl("OctoBubbleDelimiterYellow", line_idx, strlen(s) + 1, strlen(s) + 1 + strlen(conf.left_bubble_delimiter))
  add_hl(
    "OctoBubbleYellow",
    line_idx,
    strlen(s) + 1 + strlen(conf.left_bubble_delimiter),
    strlen(s) + 1 + strlen(change_count) - strlen(conf.right_bubble_delimiter)
  )
  add_hl(
    "OctoBubbleDelimiterYellow",
    line_idx,
    strlen(s) + 1 + strlen(change_count) - strlen(conf.right_bubble_delimiter),
    strlen(s) + 1 + strlen(change_count)
  )
  s = s .. " " .. change_count
  table.insert(lines, s)
  line_idx = line_idx + 1

  local max_changes_length = 0
  local max_path_length = 0
  for _, file in ipairs(self.files) do
    local diffstat = utils.diffstat(file.stats)
    ---@type integer
    max_changes_length = math.max(max_changes_length, string.len(diffstat.total))
    ---@type integer
    max_path_length = math.max(max_path_length, string.len(file.path))
  end

  for _, file in ipairs(self.files) do
    local offset = 0
    s = ""

    -- diffstat histogram
    if file.stats then
      local diffstat = utils.diffstat(file.stats)

      local file_changes_length = string.len(diffstat.total)
      s = string.rep(" ", max_changes_length - file_changes_length) .. diffstat.total .. " "
      offset = #s
      if diffstat.additions > 0 then
        s = s .. string.rep("■", diffstat.additions)
        add_hl("OctoDiffstatAdditions", line_idx, offset, offset + (3 * diffstat.additions))
        offset = offset + (3 * diffstat.additions)
      end
      if diffstat.deletions > 0 then
        s = s .. string.rep("■", diffstat.deletions)
        add_hl("OctoDiffstatDeletions", line_idx, offset, offset + (3 * diffstat.deletions))
        offset = offset + (3 * diffstat.deletions)
      end
      if diffstat.neutral > 0 then
        s = s .. string.rep("■", diffstat.neutral)
        add_hl("OctoDiffstatNeutral", line_idx, offset, offset + (3 * diffstat.neutral))
        offset = offset + (3 * diffstat.neutral)
      end
    end

    -- status
    add_hl(renderer.get_git_hl(file.status), line_idx, offset + 1, offset + 2)
    s = s .. " " .. file.status
    offset = #s

    -- viewer viewed state
    if not file.viewed_state then
      file.viewed_state = "UNVIEWED"
    end
    local viewerViewedStateIcon = utils.viewed_state_map[file.viewed_state].icon
    local viewerViewedStateHl = utils.viewed_state_map[file.viewed_state].hl
    s = s .. " " .. viewerViewedStateIcon
    add_hl(viewerViewedStateHl, line_idx, offset + 1, offset + 1 + #viewerViewedStateIcon)
    offset = #s

    -- icon
    local icon = renderer.get_file_icon(file.basename, file.extension, self.render_data, line_idx, offset)
    offset = offset + #icon

    -- file path
    add_hl("OctoFilePanelFileName", line_idx, offset, offset + #file.path)
    s = s .. icon .. file.path

    -- thread counts
    local active, resolved, outdated, pending = M.thread_counts(file.path)
    if active > 0 or resolved > 0 or pending > 0 or outdated > 0 then
      -- white space to align count columns
      offset = #s + 1
      s = s .. string.rep(" ", max_path_length + 1 - string.len(file.path))
    end
    local segments = {
      { count = active, prefix = "active: ", center_hl = "OctoBubbleBlue", delimiter_hl = "OctoBubbleDelimiterBlue" },
      {
        count = pending,
        prefix = "pending: ",
        center_hl = "OctoBubbleYellow",
        delimiter_hl = "OctoBubbleDelimiterYellow",
      },
      {
        count = resolved,
        prefix = "resolved: ",
        center_hl = "OctoBubbleGreen",
        delimiter_hl = "OctoBubbleDelimiterGreen",
      },
      {
        count = outdated,
        prefix = "outdated: ",
        center_hl = "OctoBubbleRed",
        delimiter_hl = "OctoBubbleDelimiterRed",
      },
    }
    for _, segment in ipairs(segments) do
      if segment.count > 0 then
        offset = #s + 1
        local str = string.format(
          "%s%s%d%s",
          segment.prefix,
          conf.left_bubble_delimiter,
          segment.count,
          conf.right_bubble_delimiter
        )
        add_hl("OctoMissingDetails", line_idx, offset, offset + string.len(segment.prefix))
        add_hl(
          segment.delimiter_hl,
          line_idx,
          offset + strlen(segment.prefix),
          offset + strlen(segment.prefix) + strlen(conf.left_bubble_delimiter)
        )
        add_hl(
          segment.center_hl,
          line_idx,
          offset + strlen(segment.prefix) + strlen(conf.left_bubble_delimiter),
          offset + strlen(str) - strlen(conf.right_bubble_delimiter)
        )
        add_hl(
          segment.delimiter_hl,
          line_idx,
          offset + strlen(str) - strlen(conf.right_bubble_delimiter),
          offset + strlen(str)
        )
        s = s .. " " .. str
      end
    end

    table.insert(lines, s)
    line_idx = line_idx + 1
  end

  local right = current_review.layout.right
  local left = current_review.layout.left
  local extra_info = { left:abbrev() .. ".." .. right:abbrev() }
  table.insert(lines, "")
  line_idx = line_idx + 1

  s = "Showing changes for:"
  add_hl("DiffviewFilePanelTitle", line_idx, 0, #s)
  table.insert(lines, s)
  line_idx = line_idx + 1

  for _, arg in ipairs(extra_info) do
    s = arg
    add_hl("DiffviewFilePanelPath", line_idx, 0, #s)
    table.insert(lines, s)
    line_idx = line_idx + 1
  end
end

function FilePanel:redraw()
  if not self.render_data then
    return
  end
  renderer.render(self.bufid, self.render_data)
end

M.FilePanel = FilePanel

---@param path string
---@return octo.ReviewThread[]
function M.threads_for_path(path)
  local current_review = require("octo.reviews").get_current_review()
  if not current_review then
    return {}
  end
  local threads = {}
  for _, thread in pairs(current_review.threads) do
    if path == thread.path then
      table.insert(threads, thread)
    end
  end
  return threads
end

function M.thread_counts(path)
  local threads = M.threads_for_path(path)
  local resolved = 0
  local outdated = 0
  local pending = 0
  local active = 0
  for _, thread in pairs(threads) do
    if not thread.isOutdated and not thread.isResolved and #thread.comments.nodes > 0 then
      active = active + 1
    end
    if thread.isOutdated and #thread.comments.nodes > 0 then
      outdated = outdated + 1
    end
    if thread.isResolved and #thread.comments.nodes > 0 then
      resolved = resolved + 1
    end
    for _, comment in ipairs(thread.comments.nodes) do
      local review = comment.pullRequestReview
      if not utils.is_blank(review) and review.state == "PENDING" and not utils.is_blank(utils.trim(comment.body)) then
        pending = pending + 1
      end
    end
  end
  return active, resolved, outdated, pending
end

---Diff buffer line (1-based) a thread's sign is drawn on: `startLine`, or
---`originalLine` when reviewing a commit (the first selected line for a range made
---from that commit view, see octo.reviews.commit-range)
---@param thread octo.ReviewThread
---@param commit_level boolean|string true or the commit being reviewed (layout.right.commit) at the commit level
---@return integer?
local function thread_sign_line(thread, commit_level)
  local anchor = type(commit_level) == "string" and require("octo.reviews.commit-range").anchor(thread, commit_level)
  local line = anchor and anchor.startLine or commit_level and thread.originalLine or thread.startLine
  if type(line) == "number" then
    return line
  end
end
M.thread_sign_line = thread_sign_line

---The `commit_level` argument of thread_sign_line for a review: false at the PR level,
---else the commit being reviewed
---@param review Review?
---@return boolean|string
function M.commit_level(review)
  if not review or review:get_level() ~= "COMMIT" then
    return false
  end
  local right = review.layout and review.layout.right
  return right and right.commit or true
end

---Diff buffer lines (1-based, sorted, unique) on which the threads shown in `bufnr` start.
---Only threads placed on this buffer's side of the diff are included, and the line
---matches where their signs are drawn (`startLine`, or `originalLine` when reviewing a commit).
---@param bufnr integer
---@return integer[]
function M.thread_lines_for_buffer(bufnr)
  local _, path = utils.get_split_and_path(bufnr)
  if not path then
    return {}
  end
  local current_review = require("octo.reviews").get_current_review()
  local commit_level = M.commit_level(current_review)
  local seen = {} ---@type table<integer, boolean>
  local lines = {} ---@type integer[]
  for _, thread in ipairs(M.threads_for_path(path)) do
    if utils.is_thread_placed_in_buffer(thread, bufnr) then
      local line = thread_sign_line(thread, commit_level)
      if line and not seen[line] then
        seen[line] = true
        table.insert(lines, line)
      end
    end
  end
  table.sort(lines)
  return lines
end

---Pick the closest thread line after (`next`) or before (`prev`) the cursor
---@param lines integer[] sorted 1-based thread lines
---@param current_line integer
---@param direction "next"|"prev"
---@return integer? line nil when there is no thread in that direction
function M.find_thread_line(lines, current_line, direction)
  if direction == "next" then
    for _, line in ipairs(lines) do
      if line > current_line then
        return line
      end
    end
  else
    for i = #lines, 1, -1 do
      if lines[i] < current_line then
        return lines[i]
      end
    end
  end
end

---@class octo.FileThreadTarget
---@field idx integer index of the file in the file list
---@field line integer diff buffer line the thread's sign is drawn on
---@field side string "LEFT"|"RIGHT", the diff side the thread is placed on

---Where a thread walk continues once the current file has no more threads in that
---direction: the first (`next`) or last (`prev`) thread of the closest file after or
---before `current_idx` in `paths` that has any thread. Files without threads are skipped.
---Threads on both sides count; on a line tie the thread on `side` wins, then RIGHT.
---@param paths string[] changed file paths, in file panel order
---@param current_idx integer
---@param threads octo.ReviewThread[]
---@param direction "next"|"prev"
---@param commit_level boolean|string see thread_sign_line
---@param side? string diff side of the current buffer
---@return octo.FileThreadTarget? target nil at either end of the file list
function M.find_file_thread(paths, current_idx, threads, direction, commit_level, side)
  local step = direction == "next" and 1 or -1
  ---@param a { line: integer, side: string }
  ---@param b { line: integer, side: string }
  local function better(a, b)
    if a.line ~= b.line then
      return (a.line < b.line) == (direction == "next")
    end
    if (a.side == side) ~= (b.side == side) then
      return a.side == side
    end
    return a.side == "RIGHT" and b.side ~= "RIGHT"
  end
  for idx = current_idx + step, direction == "next" and #paths or 1, step do
    local best ---@type octo.FileThreadTarget?
    for _, thread in ipairs(threads) do
      local line = thread.path == paths[idx] and thread_sign_line(thread, commit_level)
      if line then
        local candidate = { idx = idx, line = line, side = thread.diffSide }
        if not best or better(candidate, best) then
          best = candidate
        end
      end
    end
    if best then
      return best
    end
  end
end

---The thread a walk continues with in the next/previous file of the review's file
---list that has threads, or nil when no file in that direction has any.
---@param bufnr integer the diff buffer the walk starts from (its side breaks line ties)
---@param direction "next"|"prev"
---@return octo.FileThreadTarget?
local function find_next_file_thread(bufnr, direction)
  local current_review = require("octo.reviews").get_current_review()
  if not current_review or not current_review.layout or #current_review.layout.files == 0 then
    return nil
  end
  local layout = current_review.layout
  local paths = vim.tbl_map(function(file)
    return file.path
  end, layout.files)
  local current_idx = utils.clamp(layout.selected_file_idx, 1, #layout.files)
  local side = utils.get_split_and_path(bufnr)
  return M.find_file_thread(
    paths,
    current_idx,
    vim.tbl_values(current_review.threads),
    direction,
    M.commit_level(current_review),
    side
  )
end

---Open the file of `target` and put the cursor on its thread, in the window of the
---diff side it is placed on.
---@param target octo.FileThreadTarget
---@return boolean landed false when the file could not be shown (already reported)
local function goto_file_thread(target)
  local current_review = require("octo.reviews").get_current_review()
  if not current_review or not current_review.layout then
    return false
  end
  local layout = current_review.layout
  -- set_current_file fetches the file contents synchronously (bounded by
  -- `timeout`) and creates the diff buffers before returning, so the target
  -- window holds the thread's buffer unless fetching failed, which
  -- set_current_file has already reported
  local file = layout.files[target.idx]
  layout:set_current_file(file, target.side:lower())
  local winid = file:get_win(target.side)
  local bufnr = file:get_buf(target.side)
  if
    layout:get_current_file() == file
    and winid
    and vim.api.nvim_win_is_valid(winid)
    and bufnr
    and vim.api.nvim_win_get_buf(winid) == bufnr
  then
    vim.api.nvim_set_current_win(winid)
    vim.cmd(":" .. target.line)
    return true
  end
  return false
end

---@class octo.ThreadTarget
---@field line integer diff buffer line the thread's sign is drawn on
---@field idx? integer index in the file list when the thread is in another file
---@field side? string diff side of the thread when it is in another file

---Where the next/previous review thread walk goes from `line` of the diff buffer
---`bufnr`. Within the buffer only threads on its side are walked; past the last/first
---one the walk continues in the closest file of the review's file list that has
---threads. Nothing is moved.
---@param bufnr integer
---@param line integer 1-based
---@param direction "next"|"prev"
---@return octo.ThreadTarget? target nil at either end of the file list
function M.find_thread_target(bufnr, line, direction)
  local target = M.find_thread_line(M.thread_lines_for_buffer(bufnr), line, direction)
  if target then
    return { line = target }
  end
  return find_next_file_thread(bufnr, direction)
end

---Move the cursor to a thread found by find_thread_target(): in `winid` (the diff
---window the walk started from) for a thread in the same buffer, else in the other
---file's diff window.
---@param target octo.ThreadTarget
---@param winid? integer defaults to the current window
---@return boolean landed whether the cursor is on the thread line now
function M.goto_thread_target(target, winid)
  if target.idx then
    return goto_file_thread(target --[[@as octo.FileThreadTarget]])
  end
  winid = winid or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(winid) then
    return false
  end
  vim.api.nvim_set_current_win(winid)
  vim.cmd(":" .. target.line)
  return true
end

---Move the cursor to the next/previous review thread. Within the current diff buffer
---only threads on its side are walked; past the last/first one the walk continues in
---the closest file of the review's file list that has threads. It stops at either end
---of the file list, where it returns false.
---@param direction "next"|"prev"
---@return boolean found
function M.jump_to_thread(direction)
  local bufnr = vim.api.nvim_get_current_buf()
  local current_line = vim.api.nvim_win_get_cursor(0)[1]
  local target = M.find_thread_target(bufnr, current_line, direction)
  if not target then
    return false
  end
  M.goto_thread_target(target)
  return true
end

function M.next_thread()
  if not M.jump_to_thread "next" then
    utils.info "No next review thread"
  end
end

function M.prev_thread()
  if not M.jump_to_thread "prev" then
    utils.info "No previous review thread"
  end
end

return M
