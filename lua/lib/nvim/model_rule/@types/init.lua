---@meta
---@module 'lib.nvim.model_rule.@types'

---@class Lib.ModelRule.State
---@field state "none"|"ok"|"unreadable" no rule, a rule, or a file that cannot be read
---@field path? string
---@field text string
---@field rule Lib.ModelRule.Rule never nil: limits nothing for `none`, asks about the cloud for `unreadable`
---@field etag string for `write`'s `expect`; "" when there is no file
---@field set_at? string UTC, `2026-12-25T12:40:00Z`
---@field set_by? string the program it was set with
---@field err? string why it is unreadable

---@class Lib.ModelRuleFile
---@field SCHEMA integer
---@field MAX_TEXT integer
---@field path fun(): string|nil
---@field read fun(path?: string): Lib.ModelRule.State
---@field write fun(text: string, opts?: { by?: string, expect?: string, path?: string }): boolean, string|nil, "changed"|"refused"|"failed"|nil

return {}
