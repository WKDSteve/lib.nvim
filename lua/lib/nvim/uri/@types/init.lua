---@meta
---@module 'lib.nvim.uri.@types'

---@class Lib.Uri
---@field encode fun(str: string, rfc?: "rfc2396"|"rfc2732"|"rfc3986"): string Percent-encode
---@field decode fun(str: string): string Decode `%XX` escapes
---@field from_fname fun(path: string): string File name to `file://` URI
---@field to_fname fun(uri: string): string `file:` URI to file name (forward slashes)
---@field from_buf fun(buf: integer): string URI of a buffer's name
---@field to_buf fun(uri: string): integer Buffer of a URI, added if needed
