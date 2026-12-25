---@meta
---@module 'lib.lua.model_rule.@types'

---@alias Lib.ModelRule.Family "fable"|"opus"|"sonnet"|"haiku"|"gpt"|"gemini"|"local"

---Why a part of the text is unread: a word that is not known (`word`), no model in it, no instruction in it, two
---instructions in one part, or a list that can be read two ways.
---@alias Lib.ModelRule.UnreadReason "word"|"no_model"|"no_directive"|"two_directives"|"unclear"

---Why a family is not simply ok: it is off, another one is the only one, a part about it is unread, or the whole rule
---cannot be read.
---@alias Lib.ModelRule.Why "off"|"only"|"unread"|"unreadable"

---@class Lib.ModelRule.Unread
---@field text string the part as written
---@field reason Lib.ModelRule.UnreadReason
---@field word? string the first word that is not known (reason `word`)

---@class Lib.ModelRule.Rule
---@field text string the text as written
---@field off Lib.ModelRule.Family[]
---@field only? Lib.ModelRule.Family[] absent when nothing is the only one
---@field prefer Lib.ModelRule.Family[] in the order of the text
---@field ask Lib.ModelRule.Family[] named in an unread part that wants something off or alone; the whole cloud for "only"
---@field unread Lib.ModelRule.Unread[]
---@field conflicts Lib.ModelRule.Family[] wanted and off at once (`off` wins), or preferred beside another "only"
---@field versions Lib.ModelRule.Family[] written with a version, which the rule does not look at
---@field unreadable? boolean the text is there but could not be read

---@class Lib.ModelRule.ChooseOpts
---@field recommended? Lib.ModelRule.Family what the task or the step recommends
---@field default? string the model id taken today; nil when the program behind it picks one itself
---@field default_local? boolean the default runs on this machine
---@field default_named? boolean the default is a real model even where its family is not known
---@field can? Lib.ModelRule.Family[] the families the caller may start at all; nil: every one. Private data: none of the cloud

---@class Lib.ModelRule
---@field FAMILIES Lib.ModelRule.Family[]
---@field parse fun(text: string|nil): Lib.ModelRule.Rule
---@field unreadable fun(text: string|nil): Lib.ModelRule.Rule
---@field is_active fun(rule: Lib.ModelRule.Rule|nil): boolean
---@field family fun(id: string|nil, is_local: boolean?): Lib.ModelRule.Family|nil
---@field decide fun(rule: Lib.ModelRule.Rule|nil, family: Lib.ModelRule.Family|nil): "ok"|"off"|"ask", Lib.ModelRule.Why|nil
---@field choose fun(rule: Lib.ModelRule.Rule|nil, opts: Lib.ModelRule.ChooseOpts): string|nil, string
---@field describe fun(rule: Lib.ModelRule.Rule|nil): string

return {}
