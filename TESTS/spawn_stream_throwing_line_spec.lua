-- TESTS/spawn_stream_throwing_line_spec.lua — spawn_stream with a line callback that throws.
-- libuv is a fake: no process is started.

return function(H)
  local eq = H.eq

  local reads = {}
  local fake = {
    new_pipe = function()
      return {
        read_start = function(_, cb)
          reads[#reads + 1] = cb
        end,
        close = function() end,
      }
    end,
    spawn = function()
      return { close = function() end, kill = function() end }
    end,
  }

  local seen = {}
  H.with_patched(vim, "uv", fake, function()
    require("lib.nvim.cross.uv.spawn_stream")({ "fake" }, {}, function(line)
      seen[#seen + 1] = line
      if line == "b" then
        error("boom")
      end
    end)
  end)

  local read = reads[1]
  local ok, err = pcall(read, nil, "a\nb\nc\n")
  eq(ok, false, "the callback's error still surfaces")
  H.ok(tostring(err):find("boom", 1, true), "with its message: " .. tostring(err))
  read(nil, "d\n")
  eq(table.concat(seen, ","), "a,b,c,d", "every line once, in order")
end
