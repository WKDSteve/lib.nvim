---@module 'lib.nvim.fs.write.atomic'
--- Byte-exact write that leaves the old or the new content, never an empty or half one: a sibling temp file, flushed,
--- then renamed over the target.
---
--- Unlike `lib.nvim.fs.write.to_file` it appends nothing (a file whose body does not end in a newline stays that
--- way). The temp file is readable for its owner only until it is complete; then it takes over owner and mode of the
--- file it replaces (a private `0600` file is at no moment open to others). It is removed again when any step fails.
---
--- What a rename would change is kept:
---
---   * a link stays a link, and what it points to is written; when nothing is there yet, it is created;
---   * a write-protected file is refused, although a rename would get past the protection;
---   * a file with several hard links, a folder that takes no new file, a rename the system refuses (Windows, while
---     another program holds the file open) and an owner the new file cannot be given to: the file is written in
---     place, with a copy of the old content on the disk until it is done (`lib.nvim.fs.write.in_place`);
---   * a device or a pipe is written to.
---
--- A full disk is never a reason to write in place: the old file stays as it is.

local io = require("lib.nvim.fs.write._io")
local replace = require("lib.nvim.fs.write._replace").write

---@class Lib.Fs.AtomicOpts
---@field mkdirp? boolean  Create the parent directory first (default false).
---@field tag? string      Infix of the temp name `<path>.<tag>.<pid>.<hrtime>` (default "atomic-tmp").
---@field tmp_name? fun(path: string): string  Names the temp file instead, for a caller whose temp files are swept by
---  name. It must lie beside `path` (the file behind a link) and be another one with each call.

---@param path string
---@param content string
---@param opts? Lib.Fs.AtomicOpts
---@return boolean ok
---@return string|nil err
return function(path, content, opts)
  return replace(io, path, content, opts)
end
