---@meta
---@module 'lib.nvim.ui.statusline.@types.provider'

---What a plugin's `statusline.lua` offers a statusline (lualine, or the ui.nvim modules, which read it
---through `package.loaded[...]` without `require`). Checked by `lib.nvim.ui.statusline.provider`.
---@class Lib.Statusline.Provider
---@field status fun(buf?: integer|table): string Statusline string (may hold `%#Group#`), `""` when there is nothing to show; always a string, also before `setup`
---@field invalidate? fun(buf?: integer) Drop what `status` cached, for one buffer or all
---@field lualine_component fun(...): any The lualine component (often `status` itself)
