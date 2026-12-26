# `lib.nvim.fs.moved_buffers`

The open buffers of a file or folder that is renamed or moved. A buffer that is missed keeps the old name, and its next
`:w` writes the old file again.

```lua
local moved = require("lib.nvim.fs.moved_buffers")

local plan = moved.plan(from, to)        -- before the rename: nothing is changed yet
local ok, err = vim.uv.fs_rename(from, to)
if not ok then
  return err                             -- no buffer was touched
end
local left, count = moved.follow(plan)   -- after it
for _, item in ipairs(left) do
  notify.warn(item.text)                 -- or a message of your own, from the fields
end
```

The module does not rename on the disk and says nothing. How the entry is renamed (`git mv`, over an existing file or not)
and what is said about it belongs to the caller.

## `plan(from, to, folders?)`

Answers a list of `{ buf, name, to }`: the buffers of `from`, and of the files below it when it is a folder.

- Found by [`entry_key`](../entry_key/README.md), so a buffer that was opened through a link is found as well. Windows
  keeps the link in the name of a buffer.
- The buffer keeps the way it was opened: `link/old/a.md` becomes `link/new/a.md`.
- A link that is renamed leaves the buffer of the file it leads to alone.
- Whether `A.md` and `a.md` are one file is asked in the folder of `from`, once for each plan and without writing: a
  macOS volume can know the case, a drive mounted on Linux can ignore it. When that does not become clear (a name without
  a letter from a to z, no permission, a file that is gone), or the folder is on another computer, the rule of the
  platform counts ([`case_blind`](../../cross/platform/case_blind.lua)).
- Unloaded buffers are in it, too. For fewer, filter the list.
- What the folders of the names lead to is looked up once per run, not once per plan. A run is what happens before the
  event loop gets its next turn. A plan for a folder or a link forgets it, because that rename changes where folders
  lead. A link that is pointed elsewhere in the same run by other means is not noticed.
- `folders` is the memo of `entry_key`, to keep it for longer than one run. A plan for a folder or a link empties it,
  too.

## `follow(plan, settle?)`

Gives the buffers their new names. Answers those that could not get it, and how many did.

| Buffer | What happens |
| ------ | ------------ |
| unsaved changes | new name; text and state stay. Its next `:w` asks for the `!` (E13) |
| loaded, no changes | new name, then read again with `:edit` (never `:edit!`), because Vim refuses `:w` in a buffer that was not read under its name |
| not loaded | new name |
| a second buffer of the same file | Neovim gives one name to one buffer (E95). The one with unsaved changes gets it, the other one is in the answer: `{ buf, name, to, modified, text }` |

`settle(buf)` replaces the reading, for a caller that does it in another way. It runs in the buffer. An error in it does
not stop the others, and is not reported.

## Several renames in one run

One `plan` and one `follow` around **each** rename, not one plan for all of them: a chain (`a` to `b`, `b` to `c`) and two
files that change places over a third name work that way, because each plan sees the names the one before has given.

A buffer of a file that is overwritten is the caller's: close it or ask before `follow`, else it holds the name.
