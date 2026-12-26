# `lib.nvim.cross.run`

Shell selection and shell-string runners: pick a platform-appropriate shell,
then run a single command **string** through it (async, blocking, or
detached). For argv-based execution (no shell involved), see
`lib.nvim.cross.run_argv` instead.

## `shell() -> OsShell`

Returns `{ prog = "powershell", args = { "-NoProfile", "-Command" }, is_powershell = true }`
on native Windows (not WSL), otherwise `{ prog = "sh", args = { "-lc" }, is_powershell = false }`.

PowerShell runs under the machine's execution policy. Where that policy blocks
script files, a command string that loads one fails: a `.ps1`, a script module
(`Compress-Archive`), or a `.ps1` shim that PowerShell picks before the `.cmd`
(`npm`; call `npm.cmd` instead).

## `argv(cmd) -> string[]`

The exact argv `run`/`run_blocking` spawn for `cmd`: `shell().prog`, every
entry of `shell().args`, then `cmd` — `{ "powershell", "-NoProfile",
"-Command", cmd }` on Windows, `{ "sh", "-lc", cmd }` elsewhere. Public so a caller that needs the same shell invocation
with its own `vim.system` options (stdin, cwd, …) builds it here rather than
spelling the argument list out again.

## Usage

```lua
local run = require("lib.nvim.cross.run")

-- async, via vim.system when available, else jobstart
run.run("echo hi", function(ok, res)
  -- res = { code, signal, stdout, stderr }
end)

-- blocking
local res = run.run_blocking("git rev-parse HEAD")
print(res.code, res.stdout)

-- detached (fire-and-forget, e.g. launching a GUI app)
local ok, err = run.run_detached({ "explorer.exe", "C:\\" })
```

### `run(cmd, cb, opts?)`

Runs `cmd` (a shell command string) through `shell()` asynchronously. Uses
`vim.system` when available; falls back to `vim.fn.jobstart` with buffered
stdout/stderr on older Neovim. `cb(ok, res)` always fires, with
`res = { code, signal, stdout, stderr }` (all defaulted so none are `nil`).
A process killed by a signal has exit status 0 on POSIX; `code` is then
`128 + signal` and `ok` is `false`, also for `run_blocking`.

### `run_blocking(cmd, opts?) -> OsRunResult`

Synchronous equivalent of `run`. Uses `vim.system(...):wait()` when
available; otherwise falls back to `vim.fn.systemlist()` plus
`vim.v.shell_error`, returning `stderr = "systemlist failed"` if that call
itself errors — the `opts.env`/enrichment below has no effect on this legacy
fallback path, since `systemlist()` takes no `env` of its own.

### `env` enrichment (default on)

Both `run` and `run_blocking` pass every spawned command through
`lib.nvim.cross.run.env.build()` by default — a guaranteed-complete `PATH`
plus recoverable session/keyring variables (see
[`docs/guides/subprocess-env.md`](../../../../../docs/guides/subprocess-env.md)).
No code changes needed to get that fix; `opts` only exists to tune or opt out
of it:

```lua
-- Default: env is cross.run.env.build() — completed PATH, session vars.
run.run_blocking("gh auth status")

-- Add/override specific vars, still on top of the completed environment.
run.run_blocking("echo $MY_TOKEN", { env = { MY_TOKEN = token } })

-- Tune the underlying build() call (see cross.run.env's own opts).
run.run_blocking("gh api /user", { env_opts = { login_shell = true } })

-- Opt out entirely — bare vim.system/jobstart inheritance, the
-- pre-cross.run.env behaviour.
run.run_blocking("echo $PATH", { env = false })
```

`opts.env` as a table is folded in as overrides on top of the built
environment (same precedence as `cross.run.env.apply()`); `opts.env_opts` is
passed straight through to `build()`.

Under Windows a name in `env` takes the spelling the inherited variable has (`cross.run.env.spelled`), so the child
never gets one variable twice. Two spellings in `env` with two different values the caller set itself are an error,
reported like a failed start; a copy of the inherited environment that has both is not one.

### `run_detached(argv) -> ok, err`

Launches `argv` (a string list, no shell string) detached from Neovim. On
Windows or WSL, routes through `vim.fn.jobstart(argv, { detach = true })`
rather than `vim.system(argv, { detach = true })`, because `vim.system`'s
process detachment is unreliable there for GUI processes (e.g.
`explorer.exe`, `notepad`) — `jobstart` with `detach = true` handles it
correctly. Elsewhere, uses `vim.system` when available, else falls back to
`jobstart` too. Returns `false, "argv must be a non-empty string list"` if
`argv` isn't a non-empty table.

`lib.nvim.cross.open_default` is built directly on `run_detached`.
