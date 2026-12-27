# Report contract: what a file needs to be read as a report

The head of a machine-readable report, the rules a reader follows, and the list of who writes what where. It
describes the state of the code; what is decided but not built yet says so.

## The head

[`lib.nvim.contract.doc`](../lua/lib/nvim/contract/doc/README.md) builds it (`head`):

```json
{
  "schema": 1,
  "plugin": "tasks.nvim",
  "kind": "tasks.list",
  "generated_at": "2026-01-01T00:00:00Z",
  "vault": { "id": "my-vault" },
  "engine": { "version": "0.1.0", "git": "0a1b2c3", "nvim": "0.11.0" }
}
```

| Field | Content |
| --- | --- |
| `schema` | whole number from 1 (`new` refuses anything else) |
| `plugin` | name of the writing plugin |
| `kind` | `<prefix>.<name>`; the prefix is the plugin name without `.nvim` unless the builder is given another (`d.kind`) |
| `generated_at` | UTC, `YYYY-MM-DDTHH:MM:SSZ` |
| `vault` or another scope key | `{ "id": ... }`, the last part of the source root; `""` without a root |
| `engine` | version of the engine, short commit of its checkout or `"unknown"`, version of Neovim |

A document that comes from a scan is also sealed (`seal`): `rev` says what the source looked like, `digest` is the hash
of the document without `generated_at` and `engine`.

`head` only writes these fields. The library has **no reader that checks a head**; each reader checks what it reads.

### What the writer gets from the library

- `encode` writes canonical bytes (the same document gives the same bytes).
- A document bigger than 8 MiB (`MAX_DOC_BYTES`, a builder may set another limit) is the error `payload_too_large`, never
  a cut-off document. An error document is exempt.
- `relative`, `safe_path` and `redact` keep paths of the machine out of a document. They act only where the writer calls
  them: `encode` does not check for paths.

### `testing-export/1`

testing.nvim's export is older than this form and differs from it: `schema` is the text `testing-export/1`, `kind` has
no prefix (`fleet`, `repo`, `manifest`), and the head has `form` and `capabilities` and no scope key. It stays as it is;
a reader takes `testing-export/<n>` as major version `n`.

## Rules for a reader

- Refuse a higher major version of `schema`.
- Ignore fields you do not know. A field that is missing or `null` is unknown, never `0`.
- Refuse a document of another `kind` than the one asked for, and one bigger than 8 MiB.
- Treat every text as foreign: never insert it as HTML, cut what is long.

hub-desktop reads `testing-export/1` this way (`crates/hub-desktop/src/monitor.rs`): the manifest first, then only the
files the manifest lists, with the size it says.

## Who writes what where

| Plugin | Documents | Head | Where |
| --- | --- | --- | --- |
| testing.nvim | export of the fleet and of each repository, with a manifest | `testing-export/1` (see above) | the folder of `testing export --out <dir>`; the export after `ci commit` and `ci land` goes to `TESTING_EXPORT_DIR` |
| tasks.nvim | documents of its contract (`tasks.*`) | this head, `schema = 1` | answers to calls; no fixed file |
| rules.nvim | documents of its contract (`rules.*`) | this head, `schema = 1` | answers to calls; no fixed file |
| github_stats.nvim | digest per repository | `schema = 1`, `repo`, `generated` (not `generated_at`); no `plugin`, no `kind` | `<digest_dir>/digest/<repo>.json`; `digest_dir` defaults to `stdpath('data')/github_stats.nvim` |

`root.json` of the digest is not a report: it holds absolute paths.

### Decided, not built

A plugin whose documents only go to the caller today gets **one fixed folder of its own below the state folder**, which
a viewer only reads and never fills by starting the plugin. No writer and no reader implements this yet, and the folder
names are not chosen.
