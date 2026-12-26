# `lib.nvim_usrcmds`

Utility user commands that don't belong in a more specific plugin. Each
command is opt-in and can be toggled independently in `setup()`.

Two surfaces: the flat commands and the `:Lib` verb. Where both offer an
action, they dispatch to the exact same function:

- **Flat commands** (kept for muscle memory): `:CwdHere`, `:PowershellProfile`
- **The `:Lib` verb** (composer-built, `<Tab>`-completable, dogfoods
  [`lib.nvim.bindings.usercmd.composer`](../nvim/bindings/usercmd/composer/README.md)): `:Lib cwd-here`,
  `:Lib ps-profile`, `:Lib helptags`, the notification history (`:Lib notify ...`),
  `:Lib cache ...` and `:Lib deps ...`

## Usage

```lua
require("lib.nvim_usrcmds").setup({
  helptags = true,             -- regenerate helptags after lazy.nvim installs/updates/syncs
  cwd_here = true,              -- :CwdHere / :Lib cwd-here
  powershell_profile = vim.fn.has("win32") == 1,  -- :PowershellProfile / :Lib ps-profile
  lib_verb = true,               -- register the :Lib verb at all
  deps = true,                   -- :Lib deps ...
})
```

## Commands

- `:CwdHere` / `:Lib cwd-here` — `:lcd` to the current buffer's directory
  (no-op on an unnamed buffer).
- `:PowershellProfile` / `:Lib ps-profile` — open the active PowerShell
  profile (`$PROFILE`) in Neovim; errors if `powershell` isn't on `PATH` or
  the profile path can't be resolved. Defaults to enabled only on
  `vim.fn.has("win32")`.
- `helptags = true` registers a `User` autocmd (`LazyInstall`, `LazyUpdate`,
  `LazySync`) that runs `:helptags ALL`, so help docs are indexed after plugins
  change. It does not run on every start; `:Lib helptags` does it on demand.

In `:Lib`, only `ps-profile` and `deps` follow their flag. `helptags`,
`cwd-here` (also with `cwd_here = false`), `notify` and `cache` are always
there.
