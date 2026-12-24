# `lib.nvim.fs.write.atomic`

Replaces the content of a file so that a crash, a full disk or a failed step
leaves the old content, never an empty or half file. The bytes are written as
given; no newline is added (that is [`to_file`](../to_file/README.md)).

```lua
local ok, err = require("lib.nvim.fs.write.atomic")(path, text, {
  mkdirp = true,    -- create the parent folder first (default false)
  tag = "my-tmp",   -- infix of the temp name (default "atomic-tmp")
})
```

The normal way is a temp file beside the target
(`<path>.<tag>.<pid>.<hrtime>`, opened exclusively), flushed, then renamed over
it. The temp file is readable for its owner only until it is complete and has the
owner and the mode of the file it replaces.

| The target | What happens |
|---|---|
| a link | what it points to is replaced; the link stays |
| a link that points to nothing | its target is created; the link stays |
| write-protected | refused (`open failed: EACCES: the file is write-protected: …`) |
| has several hard links | written in place, so every name has the new content |
| in a folder that takes no new file | written in place |
| a rename the system refuses (Windows, while another program holds the file open) | written in place |
| belongs to somebody the new file cannot be given to | written in place |
| a device or a pipe | written to |
| the disk is full | an error; the old file is not touched |

## In place

`lib.nvim.fs.write.in_place` does that part; call `atomic`, which decides. A write
into a file that is there would leave a cut file when it breaks off, so:

- the old content is first copied to `<path>.kept.<pid>.<hrtime>`, or below
  `stdpath("state")/lib.nvim/in_place` when the folder takes no new file, or into
  the temp folder. Only the owner can read the copy. Without one nothing is
  written;
- when the write fails the old content is put back and the copy is removed;
- when that fails too, or the process dies, the copy stays. The error names it:
  `…; the old content could not be put back, it is in <copy>`;
- two writers of the same file wait for each other (up to 2 s), whichever of its
  names they use. A reader can still see a half-written file meanwhile.

A rename keeps the mode and the owner. Access lists and extended attributes are
not carried over.
