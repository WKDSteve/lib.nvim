# `lib.nvim.fs.trash.recycle_bin`

Send items to the Windows Recycle Bin, from Windows or from WSL, without losing
one. [`fs.trash`](../README.md) uses it on Windows; use it directly for a batch
with options, or in WSL for a file below `/mnt/<drive>`.

Windows deletes for good, and calls it a success, where there is no Recycle Bin:
on a network drive with a letter, on a USB stick, when the bin is switched off,
for an item larger than the bin, and for a folder with a path of 260 characters or
more in it. Here that item stays:

- A file has a second hard link beside it (`name.keep-…`) while the program runs.
  When it would have been lost it is put back.
- A folder, a symlink, or a file where there are no hard links (exFAT) is only
  sent when the drive is sure to have a bin that is large enough. When that
  cannot be found out it stays.
- On a network drive and from WSL the number of links can be out of date. A file
  is only sent there like a folder. When it is not clear what became of it, the
  second link stays and the result names it.
- What is sent together has to fit into the bin together, files too. Otherwise the
  last ones would push out the first. What does not fit stays (`"full"`).
  It has a trash, only not with the others. So say that in the question, and
  offer `fs.trash.trash(path)` for it alone, too (`opts.instead` of `typed`).
  Windows then throws out the oldest items, which can be those just sent.

The size of a folder is added up in the PowerShell that deletes it, up to the size
of the bin. A folder of 50 000 files takes about 20 s with that (measured on
Windows, 2026-12-24): use `send` without `blocking` for a folder, say that it runs,
and give no `timeout_ms` that is shorter. A linked folder in it is
not followed; what cannot be read stays (`"unsure"`). The size of the bin counts,
not what is free in it: Windows makes room by throwing out the oldest items.

When Neovim is left while the program runs, it waits up to 10 s for it
(`LEAVE_MS`). After that a file can have its second link left beside it, or, when
it would have been lost, only that one: `name.keep-…` is the file itself.

## What is checked on real Windows

The specs use a stand-in for the program. Run on Windows itself (2026-12-24):

- the scripts, also with a folder of 50 000 files;
- a file, a folder, and three files with a folder in one run: all in the bin and
  back again, no second link left;
- a UNC path (`\\server\share\…`): not sent, `"unsure"`. The file was written to
  after that, and `for_good` with the old `identity` left it alone;
- WSL, for files below `/mnt/<drive>`: into the bin and back. A name that ends in a dot is
  refused; Windows would take the item beside it, the one without the dot;
- long paths, with a program that has no check: a folder with a file of 259
  characters goes to the bin, one with 261, 262, 281 or 300 was deleted for good,
  and Windows said "done". With the check, 259 goes and 260 and 300 stay
  (`"unsure"`). A single file with a path of 270 has its second link and is put back.

Not run there, only against the stand-in:

- a bin that is switched off, or too small for the item;
- exFAT, where there are no hard links;
- several large folders together (`"full"`).

A USB stick is only to be tried by hand. "Too small" needs neither administrator
rights nor a change to the registry, with throwaway files: a file grown with
`SetLength` to more than the bin of its drive. It needs that much free space
(48.5 GB on a drive of 736 GB). Alone it has to be put back; in a folder it must
not be sent; together with a small folder before it the result is `"full"`.

Do not try `"full"` with folders that fit alone: if the check were wrong, they
would push out what is in the bin.

## Usage

```lua
local bin = require("lib.nvim.fs.trash.recycle_bin")

bin.send(paths, function(results)
  for i, result in ipairs(results) do
    if result.no_trash then
      -- still there. Ask whether paths[i] may go for good
    elseif not result.ok then
      vim.notify(result.err, vim.log.levels.ERROR)
    end
  end
end)
```

After a yes: `fs.trash.for_good(path, result.no_trash, id, cb)`, with the `id` that
`fs.trash.identity(path)` gave before the question. Ask with
`lib.nvim.ui.dialog.typed`: the answer of the program comes whenever it is done.

## Functions

| Function | Meaning |
|---|---|
| `send(paths, cb, opts?)` | send all with one PowerShell; `cb(results)` on the main loop, one per path, same order. An item that lies in another one of `paths` goes with that one. |
| `handles(path)` | whether the Recycle Bin is the trash of `path`: always on Windows, in WSL below `/mnt/<letter>` |
| `in_hand(path)` | whether `path`, something in it or a folder it lies in is being sent right now; `send` refuses it then |
| `counts_links(path)` | whether the number of its links can be believed: a drive of this machine, seen from Windows |
| `drive_of(path)` | the letter of the drive it really lies on, or nil |
| `hold(paths, skip?)`, `settle(held, results)` | the second link, for a caller that runs a program of its own |

`opts`: `blocking` (wait; `cb` has run when `send` returns), `timeout_ms`,
`unchecked` (send without any check, after the person agreed), `for_good` (delete
without the bin, after the person agreed).

A result is `{ ok, err?, no_trash?, path? }`; `path` is where the item lies when it
did not go, not always its old place.
