---@meta
---@module 'lib.nvim.image_preview.@types'

---Which in-Neovim image preview backend was detected.
---@alias Lib.ImagePreview.Provider "images.nvim"|"snacks"|"image.nvim"

---@class Lib.ImagePreview.DrawOpts
---@field on_done fun(ok: boolean, err: string|nil)|nil # Outcome of an accepted draw, once.
---@field on_ready fun()|nil # The picture exists and is drawn next: take a placeholder down here.
---@field position string|nil # images.nvim only: where inside the window.
---@field scale number|nil # images.nvim only: 0 < scale <= 1.
---@field inset integer|nil # images.nvim only: margin in cells.
---@field page integer|nil # images.nvim only: page of a PDF (default: the first, or its `pdf.page`).
---@field dpi integer|nil # images.nvim only: resolution of a PDF page.

---@class Lib.ImagePreview.Drawn
---@field provider "images.nvim"|"image.nvim"
---@field clear fun() # Take the picture away again; safe to call twice.

--- `lib.nvim.image_preview` module surface.
---@class Lib.ImagePreview
---@field detect fun(): Lib.ImagePreview.Provider|nil # Which provider is available, if any. images.nvim preferred when several are installed.
---@field available fun(): boolean # Whether an in-Neovim preview is possible at all (`detect() ~= nil`).
---@field preview fun(path: string): boolean, string|nil # Preview `path` in a floating window using the detected provider.
---@field draw fun(path: string, winid: integer, opts: Lib.ImagePreview.DrawOpts|nil): Lib.ImagePreview.Drawn|nil, string|nil # Draw into a window the caller owns.

return {}
