# `lib.nvim.fs.write.async`

Asynchronous counterpart to [`lib.nvim.fs.write.to_file`](../to_file/init.lua).
Creates the parent directory synchronously (same `mkdir -p` semantics); the write
itself never blocks the editor. It is the write of
[`lib.nvim.fs.write.atomic`](../atomic/README.md), step for step, run as a coroutine
of [`lib.nvim.async`](../../../async/README.md): a full disk or a crash leaves the
old content, and links, hard links and a write-protected file are treated as there.
Unlike `to_file` it adds no final newline.

- Writes of one file are done in the order they were asked for, whichever name of the
  file each of them uses; the last one stays. A synchronous write does not wait for
  them.
- At most 16 writes are under way at once; the others wait their turn.
- Neovim waits up to 10 s for them when it quits.
- Each file is flushed to the disk before it takes its name. For very many small files
  that is most of the time (about 1 ms per file on an SSD), spent in the background.

The callback is invoked once, on the main loop (wrapped in `vim.schedule`), so it is
safe to call `vim.api.*` from inside it.

## Usage

```lua
local write_async = require("lib.nvim.fs.write.async")

write_async("/tmp/report.txt", "hello world\n", function(ok, err)
  if ok then
    vim.notify("written")
  else
    vim.notify("write failed: " .. tostring(err), vim.log.levels.ERROR)
  end
end)
```

## Callback arguments

| # | Type      | Meaning                                  |
|---|-----------|------------------------------------------|
| 1 | `boolean` | `true` on success                        |
| 2 | `string?` | Error message on failure, `nil` on success |
