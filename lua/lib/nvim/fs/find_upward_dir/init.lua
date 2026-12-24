---@module 'lib.nvim.fs.find_upward_dir'
--- Walk upward from `from` and return the nearest ancestor directory holding
--- one of `names`.
---
--- Markers may be plain basenames (`.git`, `package.json`) or shell-style
--- globs (`*.rockspec`). Plain names cost one `stat` each per directory; only a
--- set with a glob in it lists the directories.
---
--- Not `vim.fs.find`: it expands `$NAME` in the path it lists and in the match
--- it returns, so a project below a directory of that name got the root of
--- another one.

local literal = require("lib.nvim.fs.literal")
local matcher = require("lib.nvim.fs.find_upward_dir.matcher")

local uv = vim.uv or vim.loop

---@param names string[] Marker basenames; `*` and `?` globs are supported
---@param from string Directory to start the upward walk at
---@param opts { stop?: string }? `stop` is an ancestor at which to give up; it is not itself searched (`vim.fs.find`'s own `stop` semantics).
---@return string|nil
return function(names, from, opts)
  local matches = matcher.has_glob(names) and matcher.build(names) or nil
  local stop = opts and opts.stop
  local dir = literal.home(from)
  while true do
    if matches then
      if matcher.holds(matches, dir) then
        return literal.normalize(dir)
      end
    else
      for _, name in ipairs(names) do
        if uv.fs_stat(vim.fs.joinpath(dir, name)) then
          return literal.normalize(dir)
        end
      end
    end
    local parent = vim.fs.dirname(dir)
    if not parent or parent == dir or parent == stop then
      return nil
    end
    dir = parent
  end
end
