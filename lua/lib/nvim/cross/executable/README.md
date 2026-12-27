# `lib.nvim.cross.executable`

PATH resolution and Mason-managed binary lookup, consolidating a pattern
independently re-implemented across several plugins (open.nvim's
`util.find_exec`, dap.nvim's `utils.executable`).

## Usage

```lua
local executable = require("lib.nvim.cross.executable")

executable.exists("rg")              --> true/false, vim.fn.executable(name) == 1
executable.path("rg")                --> absolute path, or nil if not on PATH
executable.find("rg")                --> "rg", or nil
executable.find({ "rg", "grep" })    --> first candidate found on PATH, or nil
executable.mason_bin("stylua")       --> stdpath("data")/mason/bin/stylua[.cmd], or nil if not installed
executable.clear()                   --> drop every memoized lookup (and the $PATH index)
executable.clear("rg")               --> drop the memoized lookup for "rg" only
executable.warm()                    --> build the $PATH index in the background now (Windows)
executable.program("git")            --> what may be started for "git", or nil (see below)
executable.argv({ "git", "status" }) --> the argv for the call that starts it
executable.installed("pwsh")         --> vim.fn.executable == 1, a file of the current folder alone not counted
```

`mason_bin` appends a `.cmd` suffix on native Windows (matching how Mason
installs its shims there) and returns the path only if `uv.fs_stat` finds it,
else `nil`.

`exists`/`path` are memoized per name — a tool installed or removed *during*
a session isn't noticed until the cache is dropped. Call `clear()` after
installing something, or `clear(name)` for a single entry; anything checking
for a tool it just installed itself should clear that name first.
## Starting a program: never one of the current folder

Windows looks for a bare program name in the current folder before $PATH, and Neovim's own lookup does the same
(`exepath`, `jobstart`, `vim.system`; with `'shell'` set to cmd.exe, the default there). A cloned project that holds a
`git.exe` or a `pwsh.bat` has it started in place of the installed one. Every start in lib.nvim therefore goes through
this module; a plugin that starts a program itself does the same:

```lua
vim.system(executable.argv({ "git", "status" }), { cwd = dir })
vim.fn.jobstart(executable.argv(argv), job_opts)
uv.spawn(executable.argv0("git", { uv = true, env = env }), options, on_exit)
```

- `program(name, opts?)`: on Windows the full path of the program in an absolute folder of $PATH (a relative entry
  such as `.` is left out), or nil. A name with a separator, and every name on another system, is returned as it is.
  The lookup is that of `vim.system` / `jobstart` ($PATHEXT, then what libuv finds, which includes the app execution
  aliases); `opts.env` adds the $PATH of the child. `opts.uv` is the lookup of `uv.spawn`: `.com` / `.exe` only, on the
  child's $PATH when `env` names one.
- `argv0(name, opts?)`: the same, and for a name nothing answers a path that can never exist
  (`C:\<not on PATH>\name`), so the start fails as that of a missing program does: `vim.system` raises `ENOENT`,
  `jobstart` raises `E475`, `uv.spawn` returns `ENOENT`.
- `argv(argv, opts?)`: a copy of `argv` with its program replaced by `argv0`.

A file of the current folder is found only when $PATH names that folder in full. The answer is cached per name and
$PATH (a hit costs one `fs_lstat`, "not found" is kept for 5 s), `clear(name)` drops it. Safe in a fast event.

What this does not reach: the command line a shell is given (`cmd.exe /c "git status"`), where cmd.exe does the lookup
itself. Start the program with an argv, or name it in full.

## The $PATH index (native Windows)

Memoizing does not help the first lookup of each name, and a name that is not
installed is the expensive one: `vim.fn.exepath` stats every $PATH entry times
every $PATHEXT extension (72 x 11 on the author's machine, ~40 ms per miss). The
time spent in native lookups is therefore added up; once it reaches what an index
of $PATH costs to build (`lib.nvim.cross.executable.index`, ~30–65 ms for ~7800
names, 60 ms is the break-even) the index is built right there, synchronously --
the typical caller is a loop over a dozen names that never yields, so a
background build could not finish inside it. From then on names not seen before
are answered from a table in microseconds. Native lookups never cost much more
than the index would have. `warm()` builds the index in the background ahead of
time for a caller that knows what is coming.

The index reproduces Vim's own lookup, quirks included (checked against
`vim.fn.exepath`/`executable` on a real $PATH: 379 of 380 names identical): $PATH
order first, then inside a directory an exact file name before a $PATHEXT
expansion, any existing file counts whatever its extension, case-insensitive. The
one difference: Windows app execution aliases (`winget`, `wt`, `pwsh` from the
Store), which `vim.fn` cannot stat, count as present, with and without the index.
The Store's `python.exe` / `python3.exe` placeholders do not, unless a Store
Python is installed.

It is an answer with an expiry, not a source of truth. It answers "unknown" -- and
the lookup falls back to `vim.fn` -- when $PATH or $PATHEXT changed since it was
built (mason prepends its bin dir mid-session), when it is older than 60 s, or
for anything containing a path separator. `clear(name)` makes that one name skip
the index (a tool installed a moment ago is not in an index built before it).
Other systems never use it: their $PATH is short and has no $PATHEXT multiplier.

`mason_bin` is deliberately not memoized (a direct, single-path `fs_stat`,
and Mason installs binaries mid-session).
