# `lib.lua.model_rule`

What a person wrote about AI models in plain words, read as a rule. Pure Lua; no
model is asked, and the same text always gives the same rule. The file the text
lives in is [`lib.nvim.model_rule`](../../nvim/model_rule/README.md).

```lua
local model_rule = require("lib.lua.model_rule")

local rule = model_rule.parse("bevorzugt Opus, kein Fable")
model_rule.describe(rule)                        --> "off: fable; prefer: opus"

model_rule.family("claude-fable-5-2")            --> "fable"
model_rule.decide(rule, "fable")                 --> "off", "off"
model_rule.choose(rule, { default = "claude-fable-5-2" })  --> "opus", "prefer"
```

## What is understood

Commas, line ends, dashes and "aber" cut the text into parts. A part needs **one
instruction** and at least **one model**.

| Instruction | Words |
|---|---|
| off | kein, ohne, nicht, nie, aus, gesperrt, alles außer, weder … noch / no, without, not, never, off, everything except, neither … nor |
| only | nur, alles auf, ausschließlich / only, everything on, exclusively |
| prefer | bevorzugt, lieber, am liebsten, möglichst / prefer, preferably |

Words like "momentan", "bitte" or "for now" may stand beside them. **Any other
word makes the whole part unread**: "Opus nur für Oberflächen" does not become
"only Opus". Nothing is dropped in silence; `rule.unread` holds the part as
written and why.

| Text | Rule |
|---|---|
| momentan alles auf Sonnet | only Sonnet |
| kein Fable oder Haiku | both off |
| kein Fable und Opus | unread: it can be meant two ways |
| kein Fable bis Montag | unread; Fable is asked about |
| Sonnet | unread: no instruction |

A model that an unread part wants off or alone lands in `rule.ask`: it is not
started without asking.

## Families

`fable`, `opus`, `sonnet`, `haiku`, `gpt`, `gemini`, `local`. Never a version: a
rule would be out of date with every new one. A version in the text is noted in
`rule.versions` and otherwise not looked at. `claude` in a text means all four
Claude families.

`family(id, is_local)` gives the family of a model id, nil for one nobody knows.
Only the caller knows whether a model runs on this machine, so it says so:
`family("gpt-oss:20b", true)` is `local`. `claude-code` alone has no family,
because Claude Code then takes the model of its own settings.

## Deciding

`decide(rule, family)` returns `ok`, `off` or `ask`, and why.

- `off` wins over `only`, `only` over the rest. A contradiction is in
  `rule.conflicts`.
- `only` speaks about models in the cloud. A local one is off only when it is named.
- An unknown model is taken for one of the cloud: off under `only`, ok under `off`,
  unless the whole cloud is off.
- "Cloud" is every model that is not local: "keine Cloud" turns all of them off,
  "nur Cloud" turns the local ones off. In an unread part it asks about all of them.
- An unread "only ..." asks about every model of the cloud: the word that is not known
  may name any of them.
- Ollama passes models with the tag `cloud` or `...-cloud` on to its own cloud:
  `family(id, true)` does not call them local. One that was given another name looks
  like any other; ask Ollama (`remote_host` in `/api/tags`) before you say `true`.
- It knows nothing about privacy or an allow-list of providers. A rule never lifts
  such a barrier: check those first.

`choose(rule, opts)` is for a program that has to pick, when nobody chose a model
for this run. The order: `recommended` (what the task recommends), what the rule
prefers, `default`, then the first family that is left. It never falls back to a
local model by itself. nil with `nothing_left` means: start nothing and say why.

| `opts` | |
|---|---|
| `recommended` | a family |
| `default` | the model id taken today; leave it out when the program behind it picks one itself |
| `default_local` | the default runs on this machine |
| `default_named` | the default is a real model even if its family is unknown |
| `can` | the families the caller may start at all; with private data this has to be without every family of the cloud |

**With private data, always pass `can`.** Without it `choose` moves a local default to
the cloud: "prefer Opus" with `default_local` gives `opus`, and so does "no local
model". With `can = { "local" }` a local default stays, or nothing is left. `can` holds
for the default too, also without a rule: one of the cloud is never the answer then, and a
model whose family nobody knows counts as one of the cloud.

```lua
local opts = { default = "llama3.1:8b", default_local = true }
model_rule.choose(rule, opts)            --> "opus", "prefer"
opts.can = { "local" }
model_rule.choose(rule, opts)            --> "llama3.1:8b", "default"
```

A person who picks a model that is off sees the contradiction and confirms it for
that one run; `choose` is not asked then.

## The same cases on both sides

ai-desktop reads the same text in C++. Both are held to
`TESTS/fixtures/model_rule_cases.json`; a change here goes into that file first and
is copied there unchanged.
