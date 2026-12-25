# Design

The library is split by responsibility into two namespaces:

| Namespace    | Purpose                                                      | `vim` API |
| ------------ | ----------------------------------------------------------- | --------- |
| `lib.lua.*`  | General, **editor-independent** Lua helpers                 | no (see below) |
| `lib.nvim.*` | **Neovim-specific** helpers (adapters onto the `vim` API)   | yes       |

**Guiding rule:** anything that does not need the `vim` API belongs in `lib.lua.*`. `lib.nvim.*` is merely an adapter onto Neovim. (A third namespace, [`lib.vim.*`](../lua/lib/vim/README.md), is a mirror of `lib.nvim.*` for classic Vim that consists of stubs only: every call raises `not yet implemented`.)

A few `lib.lua.*` functions do call `vim`: `time.diff` (`vim.uv.hrtime`), `json.decode.to_string_array` (`vim.split`, `vim.inspect`) and `memo`'s `memoize2` without a custom keyer on a table argument (`vim.inspect`).

This keeps the generic parts independently testable and reusable, and they can later move into a dedicated `lib.lua` repository.

See also: [Namespaces & modules](modules.md) for the full module reference, and [Conventions](conventions.md) for the per-module documentation rules that keep this structure consistent.
