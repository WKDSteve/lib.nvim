-- TESTS/composer_docgen_markers_spec.lua -- docgen "section" mode replaces the marked block only: a marker
-- that stands alone (an unclosed BEGIN, an END mentioned above the block) must not cost hand-written text.

return function(H)
  local eq, ok = H.eq, H.ok
  local docgen = require("lib.nvim.bindings.usercmd.composer.docgen")

  local BEGIN = "<!-- lib.nvim:composer -->"
  local END = "<!-- /lib.nvim:composer -->"

  local function write_read(initial, times)
    local path = H.tmpfile(".md")
    local f = assert(io.open(path, "wb"))
    f:write(initial)
    f:close()
    for _ = 1, times or 1 do
      ok(docgen.write({}, path, "section"), "write succeeds")
    end
    local r = assert(io.open(path, "rb"))
    local content = r:read("*a")
    r:close()
    vim.fn.delete(path)
    return (content:gsub("\r\n", "\n"))
  end

  local function count(s, needle)
    local n, at = 0, 1
    while true do
      local i = s:find(needle, at, true)
      if not i then
        return n
      end
      n, at = n + 1, i + #needle
    end
  end

  -- an unclosed BEGIN above hand-written text: writing twice must keep that text
  local orphan = "intro\n" .. BEGIN .. "\nHAND WRITTEN\n"
  local out = write_read(orphan, 2)
  eq(count(out, "HAND WRITTEN"), 1, "text after an unclosed BEGIN survives a second write")

  -- an END mentioned above the real block: nothing may be duplicated
  local mentioned = "close with "
    .. END
    .. " please\nMIDDLE\n"
    .. BEGIN
    .. "\nold\n"
    .. END
    .. "\ntail\n"
  out = write_read(mentioned, 1)
  eq(count(out, "MIDDLE"), 1, "text above the block is not duplicated")
  eq(count(out, BEGIN), 1, "the block is replaced, not repeated")
  eq(count(out, "\nold\n"), 0, "the old block content is gone")
  eq(count(out, "tail"), 1, "the text below stays")
end
