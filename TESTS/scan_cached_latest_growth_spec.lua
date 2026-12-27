-- TESTS/scan_cached_latest_growth_spec.lua -- the table of running walks holds a key only until the
-- walk started last for it ended. The walks are fakes: they end when the spec says so.

return function(H)
  local eq = H.eq
  local scan_cached = require("lib.nvim.fs.scan_cached")
  local collect_recursive = require("lib.nvim.fs.collect_recursive")

  --- The upvalue `name` of `fn`, or of a function `fn` holds as an upvalue.
  local function upvalue(fn, name, deeper)
    for i = 1, math.huge do
      local found, value = debug.getupvalue(fn, i)
      if not found then
        return nil
      end
      if found == name then
        return value
      end
      if deeper and type(value) == "function" then
        local nested = upvalue(value, name, false)
        if nested then
          return nested
        end
      end
    end
  end

  local latest = upvalue(scan_cached.scan_async, "latest", true)
  H.ok(type(latest) == "table", "the table of running walks is found")
  local function size()
    return vim.tbl_count(latest)
  end
  local before = size()

  local root = "lib-spec-scan-growth"
  local walks = {}
  local function opts()
    return {
      ignore = function()
        return false
      end,
    }
  end

  H.with_patched(collect_recursive, "collect", function()
    return {}
  end, function()
    for _ = 1, 3 do
      scan_cached.scan(root, opts())
    end
  end)
  eq(size(), before, "a blocking walk leaves no key behind")

  local shared = { refresh = true }
  H.with_patched(collect_recursive, "collect_async", function(_, _, done)
    walks[#walks + 1] = done
  end, function()
    scan_cached.scan_async(root, opts(), function() end)
    scan_cached.scan_async(root, opts(), function() end)
    scan_cached.scan_async(root, shared, function() end)
    scan_cached.scan_async(root, shared, function() end)
  end)
  walks[1]({})
  walks[2]({}, { "unreadable" })
  eq(size(), before + 1, "a walk that ended, with or without errors, leaves no key behind")
  walks[3]({ "old" })
  eq(size(), before + 1, "an overtaken walk leaves the key to the newer one")
  walks[4]({ "new" })
  eq(size(), before, "the walk started last removes it")

  -- the newer walk ends first and removes the key: the older one still must not fill the entry
  H.with_patched(collect_recursive, "collect_async", function(_, _, done)
    walks[#walks + 1] = done
  end, function()
    scan_cached.scan_async(root, shared, function() end)
    scan_cached.scan_async(root, shared, function() end)
  end)
  walks[6]({ "newer" })
  walks[5]({ "older" })
  eq(scan_cached.scan(root, { ttl_seconds = 60 })[1], "newer", "the newer list stays")
end
