-- TESTS/scan_cached_latest_spec.lua -- a walk that ends late does not put its older list over the
-- cache entry of a walk that was started after it. The walk is a fake: it ends when the spec says so.

return function(H)
  local eq = H.eq
  local scan_cached = require("lib.nvim.fs.scan_cached")
  local collect_recursive = require("lib.nvim.fs.collect_recursive")

  local root = "lib-spec-scan-latest"
  local opts = { ttl_seconds = 60, refresh = true }
  local walks, answers = {}, {}

  H.with_patched(collect_recursive, "collect_async", function(_, _, done)
    walks[#walks + 1] = done
  end, function()
    for i = 1, 2 do
      scan_cached.scan_async(root, opts, function(paths)
        answers[i] = paths[1]
      end)
    end
  end)

  walks[2]({ "new" })
  walks[1]({ "old" })

  eq(answers[1], "old", "the older walk still answers its own caller")
  eq(answers[2], "new", "and the newer one its caller")
  eq(scan_cached.scan(root, { ttl_seconds = 60 })[1], "new", "the cache keeps the newer list")

  -- a blocking rescan while a walk is under way is newer than that walk, too
  H.with_patched(collect_recursive, "collect_async", function(_, _, done)
    walks[3] = done
  end, function()
    scan_cached.scan_async(root, opts, function() end)
  end)
  H.with_patched(collect_recursive, "collect", function()
    return { "newest" }
  end, function()
    scan_cached.scan(root, opts)
  end)
  walks[3]({ "stale" })
  eq(scan_cached.scan(root, { ttl_seconds = 60 })[1], "newest", "the blocking rescan stays")
end
