Writes `content` to `path`, creating the parent directory (via `vim.fn.mkdir(dir,
"p")`) if needed, and replaces what an existing file holds — for appending
instead, see `lib.nvim.fs.write.append`.

The write is [`lib.nvim.fs.write.atomic`](../atomic/README.md): when it fails the
old content is still there, and a link, a hard link, the mode and the owner stay
what they are.

A trailing newline is appended to `content` when it doesn't already end with
one (an empty string stays empty), so callers writing line-oriented text don't
need to track that themselves. Returns `ok, err`: `err` is `nil` on success; on failure it names
the reason (`"Invalid directory for path: …"`, `"mkdir failed: …"`, `"open
failed: …"`, `"write failed: …"` or `"rename failed: …"`).

The bytes are written as given on every platform. Lua's `io.open` in text mode
(`"w"`) would rewrite every `\n` in `content` to `\r\n` on Windows.
