# Glossary

The words this repository uses, explained as far as they matter here. It is not
a manual: each entry says what the term means in lib.nvim and where to read
more. To find a module, see [modules.md](modules.md).

- [Structure of the library](#structure-of-the-library)
- [User interface and messages](#user-interface-and-messages)
- [Files, projects and tools](#files-projects-and-tools)
- [Contracts and connections](#contracts-and-connections)
- [Family libraries](#family-libraries)

## Structure of the library

| Term | Meaning here | More |
| --- | --- | --- |
| **`lib.lua.*`** / **`lib.nvim.*`** | The first is plain Lua without the `vim` API, the second everything that needs Neovim. | [architecture.md](architecture.md) |
| **Aggregator** / **strategy** | `require("lib")` as one handle for the modules. The strategy (`metatable`, the default, `lazy`, `eager`) only says when a submodule loads. Requiring a module by its path ignores it. | [configuration.md](configuration.md) |
| **Composer** (verb, route) | Builds one user command with subcommands, completion and generated docs from a table of routes. The verb is the command name. | [composer](../lua/lib/nvim/bindings/usercmd/composer/README.md) |
| **Registry** | Who is responsible for a key: entries register themselves and lookups answer in registration order. | [registry](../lua/lib/nvim/registry/README.md) |
| **Hooks** | Callbacks on the named stages of a pipeline. A `before_*` hook can stop the step. | [hooks](../lua/lib/nvim/hooks/README.md) |

## User interface and messages

| Term | Meaning here | More |
| --- | --- | --- |
| **UI kit** / **preset** | The themed floats, pickers, prompts and menus of `lib.nvim.ui.kit`. A preset is a named look applied to all of them. | [ui.kit](../lua/lib/nvim/ui/kit/README.md) |
| **Dialog backend** | What answers a plugin's yes/no, choice or text prompt: ui.nvim's kit, the kit of lib.nvim, or `vim.ui`. `:checkhealth lib` names it. | [dialog](../lua/lib/nvim/ui/dialog/README.md) |
| **Context menu** | Menu entries that show only where they apply, drawn by the kit. `ui.contextmenu` is the same module under another name. | [contextmenu](../lua/lib/nvim/contextmenu/README.md) |
| **Popup notification** (toast) | A notification shown as a small window instead of in the message area, kept in a history (`:Lib notify history`). | [notify](../lua/lib/nvim/notify/README.md) |
| **Logger** | Beside notify: structured entries in memory, optionally in a JSONL file, with a dump on a crash. | [logger](../lua/lib/nvim/logger/README.md) |
| **Progress style** | How a long operation is shown: notification, statusline, fidget, float or kit. Callers only report progress. | [progress](../lua/lib/nvim/progress/README.md) |

## Files, projects and tools

| Term | Meaning here | More |
| --- | --- | --- |
| **Named root** | A directory with a name, such as `$REPOS_DIR`, that paths can be expanded from and shortened to. | [fs.roots](../lua/lib/nvim/fs/roots/README.md) |
| **Project store** | Persistent state filed under the project (the git root) rather than under a path you choose. | [store.project](../lua/lib/nvim/store/project/README.md) |
| **Checkpoint** | A copy of files taken before a change to many of them, to restore them byte for byte. | [checkpoint](../lua/lib/nvim/checkpoint/README.md) |
| **Frecency** | Ranking by how often and how recently something was picked. | [frecency](../lua/lib/nvim/frecency/README.md) |
| **Declared tool** (deps) | An external program a plugin lists, with the reason. `:Lib deps` shows what is missing and offers the install command; you run it yourself. | [deps](../lua/lib/nvim/deps/README.md) |
| **First-run popup** | A one-time report of a plugin's declared tools. Off unless `vim.g.lib_nvim_deps_first_run = true`. | [deps](../lua/lib/nvim/deps/README.md#libnvimdepsfirst_run--tell-me-on-first-install-not-from-the-readme) |
| **`vim.g.lib_binaries`** | One switch for plugins that download binaries: `auto` (default), `manual` or `never`. | [binaries](../lua/lib/nvim/binaries/README.md) |
| **Data class** | `public`, `internal`, `private` or `unclassified`, per area or repository. Only the first two may leave the machine; what nothing classifies is unclassified. | [data_classes](../lua/lib/nvim/data_classes/README.md) |
| **Model rule** | What a person wrote about the AI models of this machine, read as off, only and prefer per model family. | [model_rule](../lua/lib/nvim/model_rule/README.md) |

## Contracts and connections

| Term | Meaning here | More |
| --- | --- | --- |
| **Machine contract** | The way programs outside the editor ask a plugin and change its data: fixed JSON documents, never a thrown error. | [contract.api](../lua/lib/nvim/contract/api/README.md) |
| **Engine process** (host) | A headless Neovim that stays running and answers many contract requests over stdin and stdout. | [contract.host](../lua/lib/nvim/contract/host/README.md) |
| **MCP server** | Lets a plugin offer tools to AI agents over the Model Context Protocol. | [mcp.server](../lua/lib/nvim/mcp/server/README.md) |
| **Cross-feature** | A connection where one plugin or app of the family uses another; present, planned or an idea. | [crossfeature](../lua/lib/nvim/crossfeature/README.md) |
| **Companion window** | A second Neovim in its own terminal window, showing what the main one sends. Keys pressed there act in the main one. | [companion](../lua/lib/nvim/companion/README.md) |

## Family libraries

| Term | Meaning here | More |
| --- | --- | --- |
| **ui.nvim** | Optional here: where installed, its toast draws the popup notifications and its kit answers the dialogs; without it lib.nvim's own copies do. | [ui.nvim](https://github.com/WKDSteve/ui.nvim) |
| **testing.nvim** | Test runner of this family; runs the specs headless. | [testing.nvim](https://github.com/WKDSteve/testing.nvim) |
