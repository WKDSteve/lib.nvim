---@module 'lib.nvim.fs.find_upward_dir'
--- Walk upward from `from` and return the nearest ancestor directory holding
--- one of `names`.
---
--- Markers may be plain basenames (`.git`, `package.json`) or shell-style
--- globs (`*.rockspec`). Plain names cost one `stat` each per directory; only a
--- set with a glob in it lists the directories.
---
--- A directory that is slow to list (a large one on a network path) holds the
--- caller up for `matcher.BUDGET_MS` at most. Until it has answered it counts as
--- one without a glob marker, so the result can be nil or a directory further up;
--- a later call has the answer.
---
--- Not `vim.fs.find`: it expands `$NAME` in the path it lists and in the match
--- it returns, so a project below a directory of that name got the root of
--- another one.

local literal = require("lib.nvim.fs.literal")
local matcher = require("lib.nvim.fs.find_upward_dir.matcher")

local uv = vim.uv or vim.loop

---On Windows the walk ends at the top of a share: `//server/share` has nothing above it.
---
---@param names string[] Marker basenames; `*` and `?` globs are supported
---@param from string Directory to start the upward walk at
---@param opts { stop?: string, walk?: Lib.Fs.FindUpwardDir.Walk }? `stop` is an ancestor at which to give up; it is not itself searched (`vim.fs.find`'s own `stop` semantics). `walk` (`matcher.walk()`) says afterwards whether the result is a guess (`incomplete`), and lets several searches share one budget.
---@return string|nil
return function(names, from, opts)
  local matches = matcher.has_glob(names) and matcher.build(names) or nil
  local stop = opts and opts.stop
  local walk = opts and opts.walk or matcher.walk()
  local dir = literal.home(from)
  while true do
    if matches then
      if matcher.holds(matches, dir, walk, names) then
        matcher.finish(walk)
        return literal.normalize(dir)
      end
    else
      for _, name in ipairs(names) do
        if uv.fs_stat(matcher.join(dir, name)) then
          return literal.normalize(dir)
        end
      end
    end
    local parent = vim.fs.dirname(dir)
    if not parent or parent == dir or parent == stop or matcher.is_share_root(dir) then
      matcher.finish(walk)
      return nil
    end
    dir = parent
  end
end
