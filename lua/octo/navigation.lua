local gh = require "octo.gh"
local queries = require "octo.gh.queries"
local utils = require "octo.utils"

local vim = vim

local M = {}

---Open the PR one position up (away from the base) or down (toward the base)
---in the current PR's stack. Does nothing at either end of the stack.
---@param offset 1|-1
function M.go_to_stack_neighbor(offset)
  local buffer = utils.get_current_buffer()
  if not buffer or not buffer:isPullRequest() then
    return
  end
  local stack_entry = buffer:pullRequest().stackEntry
  if stack_entry == nil or stack_entry == vim.NIL or utils.is_blank(stack_entry.stack) then
    utils.info "PR is not part of a stack"
    return
  end
  local target_position = stack_entry.position + offset ---@type integer
  for _, entry in ipairs(stack_entry.stack.entries.nodes) do
    if entry.position == target_position then
      if utils.is_blank(entry.pullRequest) then
        utils.info("The stacked PR at position " .. tostring(target_position) .. " is not accessible")
        return
      end
      utils.get_pull_request(entry.pullRequest.number, buffer.repo)
      return
    end
  end
  -- already at that end of the stack: do nothing
end

---Fold the CI checks list away, or bring it back. The summary line stays put
---either way: it is the counts, not the list, that are worth the screen space.
function M.toggle_checks()
  local buffer = utils.get_current_buffer()
  if not buffer or not buffer:isPullRequest() then
    return
  end
  local fold = buffer.checksFold
  if fold == nil then
    utils.info "No CI checks list to fold"
    return
  end

  local closed = vim.fn.foldclosed(fold.start) ~= -1
  local command = string.format("%d%s", fold.start, closed and "foldopen" or "foldclose")
  -- a closure rather than `pcall(vim.cmd, ...)`: vim.cmd is a callable table,
  -- which the language server refuses to pass as a function
  local ok = pcall(function()
    vim.cmd(command)
  end)
  if not ok then
    utils.error("Cannot fold the CI checks list at line " .. fold.start)
    return
  end
  -- a re-render must not undo the reader's choice
  vim.b[buffer.bufnr].octo_checks_unfolded = closed
end

---Open the CI check rendered on the given line of the current PR buffer: the
---workflow run when it is an Actions job, the target URL otherwise.
---@param line? integer 1-indexed buffer line, defaults to the cursor line
function M.go_to_check(line)
  local buffer = utils.get_current_buffer()
  if not buffer or not buffer:isPullRequest() then
    return
  end
  line = line or vim.fn.line "."
  local context = buffer.checkByLine and buffer.checkByLine[line]
  if not context then
    utils.info "No CI check under the cursor"
    return
  end

  local link = context.detailsUrl
  if link == nil or link == vim.NIL or link == "" then
    link = context.targetUrl
  end
  if link == nil or link == vim.NIL or link == "" then
    utils.info("No link for " .. (context.name or context.context or "this check"))
    return
  end
  local url = link ---@type string

  local run_id = url:match "runs/(%d+)"
  if run_id then
    require("octo.workflow_runs").render { id = run_id, repo = buffer.repo }
    return
  end
  M.open_in_browser_raw(url)
end

--[[
Opens a url in your default browser, bypassing gh.

@param url The url to open.
]]
---@param url string
function M.open_in_browser_raw(url)
  local os_name = vim.uv.os_uname().sysname
  local is_windows = vim.uv.os_uname().version:match "Windows"

  if os_name == "Darwin" then
    os.execute("open " .. url)
  elseif os_name == "Linux" then
    os.execute("xdg-open " .. url)
  elseif is_windows then
    os.execute("start " .. url)
  end
end

---@param kind? "issue"|"pull_request"|"discussion"|"repo"|"gist"|"project"|"workflow_run"|"release"
---@param repo? string|{ url: string }
---@param number? integer|string
function M.open_in_browser(kind, repo, number)
  if not kind and not repo then
    local buffer = utils.get_current_buffer()
    if not buffer then
      local owner_repo = utils.get_remote_name()
      if not owner_repo then
        utils.error "No remote repository found"
        return
      end
      gh.repo.view {
        owner_repo,
        web = true,
      }
      return
    end
    if buffer:isPullRequest() then
      gh.pr.view {
        buffer.number,
        repo = buffer.repo,
        web = true,
      }
    elseif buffer:isIssue() then
      gh.issue.view {
        buffer.number,
        repo = buffer.repo,
        web = true,
      }
    elseif buffer:isRepo() then
      gh.repo.view {
        buffer.repo,
        web = true,
      }
    elseif buffer:isDiscussion() then
      M.open_in_browser_raw(buffer:discussion().url)
    elseif buffer:isRelease() then
      gh.release.view {
        buffer:release().tagName,
        repo = buffer.repo,
        web = true,
      }
    end
  else
    if kind == "pr" or kind == "pull_request" then
      assert(repo, "repo is required")
      gh.pr.view {
        number,
        repo = repo,
        web = true,
      }
    elseif kind == "issue" then
      assert(repo, "repo is required")
      gh.issue.view {
        number,
        repo = repo,
        web = true,
      }
    elseif kind == "repo" then
      assert(repo, "repo is required")
      gh.repo.view {
        type(repo) == "table" and repo.url or repo,
        web = true,
      }
    elseif kind == "gist" then
      gh.gist.view {
        number,
        web = true,
      }
    elseif kind == "project" then
      assert(repo, "repo is required")
      gh.project.view {
        number,
        owner = repo,
        web = true,
      }
    elseif kind == "workflow_run" then
      gh.run.view {
        number,
        web = true,
      }
    elseif kind == "release" then
      assert(repo, "repo is required")
      gh.release.view {
        number,
        repo = repo,
        web = true,
      }
    end
  end
end

local function open_file_if_found(path, line)
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type then
    vim.cmd("e " .. path)
    vim.api.nvim_win_set_cursor(0, { line, 0 })
    return true
  end
  return false
end

function M.go_to_file()
  local bufnr = vim.api.nvim_get_current_buf()
  ---@type string?
  local path = ""
  local line = vim.api.nvim_win_get_cursor(0)[1]
  if utils.in_diff_window(bufnr) then
    _, path = utils.get_split_and_path(bufnr)
  else
    local buffer = octo_buffers[bufnr]
    if not buffer then
      return
    end
    if not buffer:isPullRequest() then
      return
    end
    local _thread = buffer:get_thread_at_cursor()
    path, line = _thread.path, _thread.line
  end
  local result = open_file_if_found(utils.path_join { vim.fn.getcwd(), path }, line)
  if not result then
    local cmd = "git rev-parse --show-toplevel"
    local git_root = vim.fn.system(cmd):gsub("\n", "")
    result = open_file_if_found(utils.path_join { git_root, path }, line)
  end
  if not result then
    utils.error "Cannot find file in CWD or git path"
  end
end

function M.go_to_issue()
  local buffer = utils.get_current_buffer()
  if not buffer then
    return
  end
  local repo, number = utils.extract_issue_at_cursor(buffer.repo)
  if not repo or not number then
    return
  end
  utils.open_buffer(repo, number)
end

---Find the line to land on when jumping between regions that start at extmarks
---(comments, review threads). Each region is entered one line below its mark
---(mark row + 2, 1-based), which puts the cursor on the region's first content line.
---  - "next": the first region whose mark line lies below the cursor
---  - "prev": the last region whose landing line lies above the cursor
---@param mark_rows integer[] sorted 0-based extmark rows
---@param current_line integer 1-based cursor line
---@param direction "next"|"prev"
---@return integer? target 1-based line, nil when there is nothing to jump to
function M.find_mark_target(mark_rows, current_line, direction)
  if direction == "next" then
    for _, row in ipairs(mark_rows) do
      if row + 1 > current_line then
        return row + 2
      end
    end
  else
    for i = #mark_rows, 1, -1 do
      if mark_rows[i] + 2 < current_line then
        return mark_rows[i] + 2
      end
    end
  end
end

---Move the cursor to the next/previous region given its sorted 0-based mark rows
---@param mark_rows integer[]
---@param direction "next"|"prev"
local function jump_to_mark(mark_rows, direction)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local target = M.find_mark_target(mark_rows, cursor[1], direction)
  if target then
    vim.api.nvim_win_set_cursor(0, { target, cursor[2] })
  end
end

function M.next_comment()
  local buffer = utils.get_current_buffer()
  if buffer and buffer.kind then
    local lines = utils.get_sorted_comment_lines(buffer.bufnr)
    if not buffer:isReviewThread() then
      -- skil title and body
      lines = utils.tbl_slice(lines, 3, #lines)
    end
    jump_to_mark(lines, "next")
  end
end

function M.prev_comment()
  local buffer = utils.get_current_buffer()
  if buffer and buffer.kind then
    local lines = utils.get_sorted_comment_lines(buffer.bufnr)
    lines = utils.tbl_slice(lines, 3, #lines)
    jump_to_mark(lines, "prev")
  end
end

---Jump between the review threads rendered in a PR conversation buffer
---@param direction "next"|"prev"
function M.jump_to_thread(direction)
  local buffer = utils.get_current_buffer()
  if not buffer or not buffer:isPullRequest() then
    return
  end
  jump_to_mark(utils.get_sorted_thread_lines(buffer.bufnr), direction)
end

function M.next_thread()
  M.jump_to_thread "next"
end

function M.prev_thread()
  M.jump_to_thread "prev"
end

return M
