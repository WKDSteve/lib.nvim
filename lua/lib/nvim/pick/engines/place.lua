---@module 'lib.nvim.pick.engines.place'
---Where a row of `pick.list` is: `location(item)` of the call, turned into a preview, a split or an entry of the
---quickfix list. For the adapters beside this file and for a provider with adapters of its own.
---
---The path stays here. No engine is handed it: each of them expands `$NAME` in a path and looks at the file by itself.
---
---Rules: a path is a real name, nothing in it is expanded. One on another computer (`lib.nvim.fs.foreign_host`) is
---not looked at, neither by the preview nor for the quickfix list; to open it, the user is asked first. The computer
---of the working directory and of the current file is the user's own. A file that is not there opens nothing.

local api = vim.api
local uv = vim.uv or vim.loop

local M = {}

---The most a preview reads of a file, and shows of a line.
local MAX_BYTES, MAX_LINE = 1024 * 1024, 2000

---The largest line and column the quickfix list takes.
local MAX_POS = 2147483647

local ns = api.nvim_create_namespace("LibPickPlace")

---@param text string
local function say(text)
  vim.notify("lib.nvim.pick: " .. text, vim.log.levels.WARN)
end
M.say = say

---@param n any
---@return integer|nil
local function position(n)
  if type(n) ~= "number" or n ~= n then
    return nil
  end
  return math.floor(math.max(1, math.min(n, MAX_POS)))
end

---`file` from the directory of the list, by its text alone.
---@param file string
---@param cwd string
---@return string
local function absolute(file, cwd)
  if file:find("^[/\\]") or file:find("^%a:[/\\]") or file:find("^%a[%w+.-]+:[/\\][/\\]") then
    return file
  end
  local base = vim.fs.normalize(cwd, { expand_env = false }) -- one separator on Windows, where cwd has "\\"
  return (base:gsub("/$", "")) .. "/" .. file
end

---`location` with its relative names taken from the working directory of now: a list can be opened again (`set_items`)
---when that is another one.
---@param location fun(item: any): Lib.Pick.Location|nil
---@return fun(item: any): Lib.Pick.Location|nil
function M.bound(location)
  local cwd = uv.cwd() or "."
  return function(item)
    local loc = location(item)
    if type(loc) ~= "table" or type(loc.file) ~= "string" or loc.file == "" then
      return nil
    end
    return { file = absolute(loc.file, cwd), lnum = loc.lnum, col = loc.col }
  end
end

---What a caller's `how` opens. A command of telescope counts too (`"rightbelow vnew"`, `"tab drop"`).
---@param how string
---@return string cmd  for `lib.nvim.buffer.open_literal`; `"tabdrop"`
---@return table|nil mods
---@return string name  what `on_cancel` is told
local function command(how)
  local where, word = how:match("^(%a+) (%a+)$")
  local side = ({
    leftabove = "aboveleft",
    aboveleft = "aboveleft",
    rightbelow = "belowright",
    belowright = "belowright",
    topleft = "topleft",
    botright = "botright",
  })[where]
  local name = how == "tab drop" and "tabdrop" or side and word or how
  name = ({ new = "split", vnew = "vsplit", tabedit = "tab" })[name] or name
  local cmd = name == "tab" and "tabedit" or name
  return cmd, side and { split = side } or nil, name
end

---@param loc Lib.Pick.Place
---@param cmd string
---@param mods table|nil
local function open_now(loc, cmd, mods)
  if not uv.fs_stat(loc.file) then
    return say("not there, nothing was opened: " .. vim.fn.strtrans(loc.file))
  end
  if cmd == "tabdrop" then
    cmd = #vim.fn.win_findbuf(vim.fn.bufadd(loc.file)) > 0 and "drop" or "tabedit"
  end
  local ok, err = pcall(require("lib.nvim.buffer.open_literal"), loc.file, {
    cmd = cmd,
    mods = mods,
    lnum = loc.lnum,
    col = loc.lnum and (loc.col or 1) - 1 or nil,
  })
  if not ok then
    say(("could not open %s: %s"):format(vim.fn.strtrans(loc.file), tostring(err)))
  end
end

---The places of the rows of one open list.
---@param location fun(item: any): Lib.Pick.Location|nil
---@param item_at fun(row: integer): any
---@return Lib.Pick.Places
function M.new(location, item_at)
  local places = {} ---@type Lib.Pick.Places
  local cwd = uv.cwd() or "."
  local own = { api.nvim_buf_get_name(0), cwd }
  local told = false

  ---@param file string
  ---@return string|nil host  `""`: another computer, but not clear which
  local function foreign(file)
    local foreign_host = require("lib.nvim.fs.foreign_host")
    local host = foreign_host(file)
    if host and host ~= "" then
      for _, path in ipairs(own) do
        if foreign_host(path) == host then
          return nil
        end
      end
    end
    return host
  end

  function places.at(row)
    if not row then
      return nil
    end
    local ok, loc = pcall(location, item_at(row))
    if not ok then
      if not told then
        told = true
        say("location() failed: " .. tostring(loc))
      end
      return nil
    end
    if type(loc) ~= "table" or type(loc.file) ~= "string" or loc.file == "" then
      return nil
    end
    -- a line break or a NUL is in no name the editor can open
    if loc.file:find("[%z\n]") then
      return nil
    end
    local file = absolute(loc.file, cwd)
    return {
      file = file,
      lnum = position(loc.lnum),
      col = position(loc.col),
      host = foreign(file),
    }
  end

  function places.preview(row)
    local loc = places.at(row)
    if not loc then
      return { title = "", lines = { "(no file)" } }
    end
    local title = vim.fn.strtrans(loc.file:match("[^/\\]+[/\\]*$") or loc.file)
    if loc.host then
      local where = loc.host ~= "" and loc.host or "(its name is not clear)"
      return {
        title = title,
        lines = {
          "On another computer: " .. vim.fn.strtrans(where),
          vim.fn.strtrans(loc.file),
          "Not read. Opening it asks first.",
        },
      }
    end
    local stat = uv.fs_stat(loc.file)
    if not stat or stat.type ~= "file" then
      local why = not stat and "(not there)"
        or stat.type == "directory" and "(a folder)"
        or "(no ordinary file)"
      return { title = title, lines = { why, vim.fn.strtrans(loc.file) } }
    end
    local handle, err = io.open(loc.file, "rb")
    if not handle then
      return { title = title, lines = { "(cannot be read)", tostring(err) } }
    end
    local text = handle:read(MAX_BYTES) or ""
    handle:close()
    if text:sub(1, 8000):find("%z") then
      return { title = title, lines = { "(not a text)" } }
    end
    local lines = vim.split(text, "\n", { plain = true })
    if #lines > 1 and lines[#lines] == "" then
      lines[#lines] = nil
    end
    for i, line in ipairs(lines) do
      line = line:gsub("\r$", ""):gsub("%z", " ")
      if #line > MAX_LINE then
        line = line:sub(1, MAX_LINE + vim.str_utf_end(line, MAX_LINE))
      end
      lines[i] = line
    end
    if stat.size > MAX_BYTES and (loc.lnum or 1) > #lines then
      return {
        title = title,
        lines = { ("(line %d is behind the first MB, which is all that is read)"):format(loc.lnum) },
      }
    end
    local known, ft = pcall(vim.filetype.match, { filename = loc.file, contents = lines })
    return {
      title = title,
      lines = lines,
      ft = known and ft or nil,
      line = loc.lnum and math.min(loc.lnum, #lines) or nil,
    }
  end

  ---Call `yes` once the user has agreed to the other computer `loc` is on.
  ---@param loc Lib.Pick.Place
  ---@param yes fun()
  local function ask(loc, yes)
    require("lib.nvim.fs.open.ask_program")(
      loc.file,
      function()
        yes()
        return true
      end,
      say,
      {
        own = own,
        -- by the text alone, as `foreign_host` does, on every system
        system = "windows",
        computer_only = true,
      }
    )
  end

  function places.reach(row, run)
    local loc = places.at(row)
    if not loc then
      say("this row is no file, nothing was done")
      return false
    end
    if loc.host then
      ask(loc, function()
        run(loc)
      end)
    else
      run(loc)
    end
    return true
  end

  function places.open(row, how, leave, win)
    local loc = places.at(row)
    if not loc then
      say("this row is no file, nothing was opened")
      return false
    end
    if not loc.host and not uv.fs_stat(loc.file) then
      say("not there, nothing was opened: " .. vim.fn.strtrans(loc.file))
      return false
    end
    local cmd, mods, name = command(how)
    return leave(name, function()
      if win and api.nvim_win_is_valid(win) then
        api.nvim_set_current_win(win)
      end
      if not loc.host then
        return open_now(loc, cmd, mods)
      end
      local from, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
      ask(loc, function()
        -- the user may have gone on until the answer
        if not api.nvim_win_is_valid(from) or api.nvim_win_get_buf(from) ~= buf then
          return say(
            "the window was closed or shows another file by now, not opened: "
              .. vim.fn.strtrans(loc.file)
          )
        end
        api.nvim_set_current_win(from)
        open_now(loc, cmd, mods)
      end)
    end) == true
  end

  function places.quickfix(rows, o, leave)
    local entries = {}
    local left = { nowhere = 0, foreign = 0, missing = 0 }
    for _, row in ipairs(rows) do
      local loc = places.at(row)
      if not loc then
        left.nowhere = left.nowhere + 1
      elseif loc.host then
        left.foreign = left.foreign + 1
      elseif not uv.fs_stat(loc.file) then
        left.missing = left.missing + 1
      else
        entries[#entries + 1] = {
          filename = loc.file,
          lnum = loc.lnum or 1,
          col = loc.col or 1,
          text = o.text(row),
        }
      end
    end
    local why = {}
    for _, part in ipairs({
      { left.nowhere, "no file" },
      { left.foreign, "on another computer" },
      { left.missing, "not there" },
    }) do
      if part[1] > 0 then
        why[#why + 1] = ("%d %s"):format(part[1], part[2])
      end
    end
    local list = o.win and "location list" or "quickfix list"
    if #entries == 0 then
      say(
        ("nothing to put in the %s (%s)"):format(
          list,
          #why > 0 and table.concat(why, ", ") or "no rows"
        )
      )
      return false
    end
    if not leave(o.win and "loclist" or "quickfix") then
      return false
    end
    local what = { title = o.title, items = entries }
    local action = o.add and "a" or " "
    api.nvim_exec_autocmds("QuickFixCmdPre", {})
    if o.win then
      vim.fn.setloclist(o.win, {}, action, what)
    else
      vim.fn.setqflist({}, action, what)
    end
    api.nvim_exec_autocmds("QuickFixCmdPost", {})
    if #why > 0 then
      say(("not in the %s: %s"):format(list, table.concat(why, ", ")))
    end
    return true
  end

  return places
end

---The place of nothing: what the keys of an engine for a split or the quickfix list say in a list without `location`.
---@return Lib.Pick.Places
function M.none()
  return M.new(function() end, function() end)
end

---Draw a description of `places.preview` into a preview window.
---@param win integer
---@param buf integer
---@param desc Lib.Pick.PlacePreview
function M.draw(win, buf, desc)
  vim.bo[buf].modifiable = true
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  api.nvim_buf_set_lines(buf, 0, -1, false, desc.lines)
  pcall(vim.treesitter.stop, buf)
  vim.bo[buf].syntax = ""
  if desc.ft then
    -- no 'filetype': that would start what a file of the user starts
    local lang = vim.treesitter.language.get_lang(desc.ft)
    if not (lang and pcall(vim.treesitter.start, buf, lang)) then
      vim.bo[buf].syntax = desc.ft
    end
  end
  M.show_line(win, buf, desc.line)
end

---Put a line of a preview in view and mark it.
---@param win integer
---@param buf integer
---@param line integer|nil
function M.show_line(win, buf, line)
  if not (win and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf) then
    return
  end
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if line then
    api.nvim_buf_set_extmark(buf, ns, line - 1, 0, { line_hl_group = "CursorLine" })
  end
  api.nvim_win_set_cursor(win, { line or 1, 0 })
  api.nvim_win_call(win, function()
    vim.cmd("normal! zz")
  end)
end

return M
