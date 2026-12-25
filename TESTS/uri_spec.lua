-- TESTS/uri_spec.lua — lib.nvim.uri
--
-- Three parts: the answers on the running Neovim (whichever branch that is), the branch with
-- `vim.uri.*` and the branch with the old `vim.uri_*()`, both against a stand-in `vim` table.

return function(H)
  local eq, ok = H.eq, H.ok

  local uri = require("lib.nvim.uri")
  local windows = package.config:sub(1, 1) == "\\"

  -- File names and their URIs, the same on every version and both ways.
  local pairs_both = {
    { "/tmp/a b", "file:///tmp/a%20b", "space" },
    { "/tmp/100%", "file:///tmp/100%25", "percent" },
    { "/tmp/\195\164", "file:///tmp/%c3%a4", "umlaut" },
    { "/tmp/a#b?c", "file:///tmp/a%23b%3fc", "hash and question mark" },
    { "C:/a b/\195\188", "file:///C:/a%20b/%c3%bc", "drive letter" },
    { "//server/share/a b", "file://server/share/a%20b", "UNC" },
  }

  local function check_names(label)
    for _, case in ipairs(pairs_both) do
      local fname, expected, what = case[1], case[2], case[3]
      eq(uri.from_fname(fname), expected, label .. " from_fname: " .. what)
      eq(uri.to_fname(expected), fname, label .. " to_fname: " .. what)
    end
    eq(uri.from_fname("C:\\a\\b"), "file:///C:/a/b", label .. " from_fname: drive backslashes")
    if windows then
      eq(
        uri.from_fname("\\\\server\\share\\a"),
        "file://server/share/a",
        label .. " from_fname: UNC backslashes"
      )
    end
    eq(uri.from_fname("jdt://a/b"), "jdt://a/b", label .. " from_fname: a URL stays")
    eq(uri.to_fname("jdt://a/b"), "jdt://a/b", label .. " to_fname: another scheme stays")
    eq(uri.to_fname("file:///C%3A/x"), "C:/x", label .. " to_fname: encoded drive colon")
    eq(uri.to_fname("file://C:/x"), "C:/x", label .. " to_fname: drive in host position")
    eq(uri.to_fname("file://localhost/tmp/a"), "/tmp/a", label .. " to_fname: localhost")
    eq(uri.to_fname("file:///tmp/a?q#f"), "/tmp/a", label .. " to_fname: query, fragment")
    ok(not pcall(uri.to_fname, "/no/scheme"), label .. " to_fname: a path raises")

    local relative = uri.from_fname("a b")
    ok(relative:find("^file:///") ~= nil, label .. " from_fname: relative is absolute")
    ok(relative:find("/a%%20b$") ~= nil, label .. " from_fname: relative keeps the name")
  end

  -- The running Neovim ------------------------------------------------------
  eq(uri.encode("/a b\195\164%"), "/a%20b%c3%a4%25", "encode: default keeps the path chars")
  eq(uri.encode("/a b", "rfc2396"), "%2fa%20b", "encode: rfc2396")
  eq(uri.encode("[x]", "rfc2732"), "[x]", "encode: rfc2732 keeps brackets")
  eq(uri.decode("%2fa%20b%C3%A4%25"), "/a b\195\164%", "decode")
  check_names("real")

  do
    local buf = uri.to_buf("file:///tmp/lib-uri%20spec")
    eq(uri.to_fname(uri.from_buf(buf)):match("[^/]+$"), "lib-uri spec", "buf round trip")
    vim.api.nvim_buf_delete(buf, { force = true })
  end

  -- New names present: each function is taken from `vim.uri` -----------------
  do
    local seen = {}
    local fake = {}
    for _, name in ipairs({ "encode", "decode", "from_fname", "to_fname", "from_buf", "to_buf" }) do
      fake[name] = function(a, b)
        seen[name] = { a, b }
        return "new:" .. name
      end
    end
    H.with_patched(vim, "uri", fake, function()
      eq(uri.encode("s", "rfc2396"), "new:encode", "new: encode")
      eq(uri.decode("s"), "new:decode", "new: decode")
      eq(uri.from_fname("p"), "new:from_fname", "new: from_fname")
      eq(uri.to_fname("u"), "new:to_fname", "new: to_fname")
      eq(uri.from_buf(3), "new:from_buf", "new: from_buf")
      eq(uri.to_buf("u"), "new:to_buf", "new: to_buf")
    end)
    eq(seen.encode[2], "rfc2396", "new: encode passes rfc on")
    eq(seen.from_fname[1], "p", "new: from_fname passes the path on")
  end

  -- Old names only: the stand-ins answer as Neovim 0.12 does ------------------
  do
    local calls
    local keep = {
      rfc2396 = "^A-Za-z0-9%-_.!~*'()",
      rfc2732 = "^A-Za-z0-9%-_.!~*'()%[%]",
      rfc3986 = "^A-Za-z0-9%-._~!$&'()*+,;=:@/",
    }
    local function encode(s, rfc)
      calls.uri_encode = true
      return (
        s:gsub("([" .. (keep[rfc] or keep.rfc3986) .. "])", function(c)
          return ("%%%02x"):format(c:byte())
        end)
      )
    end
    local function decode(s)
      calls.uri_decode = true
      return (
        s:gsub("%%(%x%x)", function(hex)
          return string.char(tonumber(hex, 16))
        end)
      )
    end
    local function from_fname(path)
      calls.uri_from_fname = true
      local volume, rest = path:match("^(%a:)(.*)")
      if volume then
        return "file:///" .. volume .. encode((rest:gsub("\\", "/")))
      end
      return "file://" .. encode(path)
    end
    local function to_fname(u)
      calls.uri_to_fname = true
      u = decode(u)
      if u:match("^file:/+%a:") then
        return (u:gsub("^file:/+", ""):gsub("/", "\\"))
      end
      return (u:gsub("^file:/+", "/"))
    end

    for text, want in pairs({
      ["file:///a b%20c"] = "file:///a b%20c",
      ["FILE://Server/X"] = "file://Server/X",
      [" \t\nurl:URL:File:x"] = "file:x",
      ["url:https://example.com"] = false,
      ["url:/x"] = false,
      ["xfile:/x"] = false,
      ["/file:/x"] = false,
      [""] = false,
    }) do
      eq(uri.as_file(text), want or nil, "as_file: " .. text)
    end

    -- An empty namespace and a missing one both mean "no new function".
    -- (`false`, not nil: Neovim 0.13 loads `vim.uri` again as soon as it is nil.)
    for _, namespace in ipairs({ {}, false }) do
      calls = {}
      H.with_patched(vim, "uri", namespace, function()
        H.with_patched(vim, "uri_encode", encode, function()
          H.with_patched(vim, "uri_decode", decode, function()
            H.with_patched(vim, "uri_from_fname", from_fname, function()
              H.with_patched(vim, "uri_to_fname", to_fname, function()
                eq(uri.encode("/a b", "rfc2396"), "%2fa%20b", "old: encode with rfc")
                eq(uri.decode("a%20b"), "a b", "old: decode")
                check_names("old")
              end)
            end)
          end)
        end)
      end)
      for _, name in ipairs({ "uri_encode", "uri_decode", "uri_from_fname", "uri_to_fname" }) do
        ok(calls[name], "old: vim." .. name .. " was used")
      end
    end
  end
end
