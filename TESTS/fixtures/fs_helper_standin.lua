-- TESTS/fixtures/fs_helper_standin.lua -- a stand-in for `filetree-helper` that speaks just enough
-- msgpack-RPC on stdin/stdout for lib.nvim.fs.helper's start: it answers the request `ping` with the
-- protocol in $STANDIN_PROTOCOL (default 3), after $STANDIN_DELAY_MS (a slow first start), or never
-- when $STANDIN_SILENT is set, ignores every notification and prints that protocol for `--version`. Run as `nvim -n --clean --headless -l TESTS/fixtures/fs_helper_standin.lua`.

local uv = vim.uv or vim.loop

local protocol = tonumber(os.getenv("STANDIN_PROTOCOL") or "") or 3
if arg and arg[1] == "--version" then
  -- a slow or silent program is slow or silent to `--version` too (the start check)
  local wait_ms = (os.getenv("STANDIN_SILENT") or "") ~= "" and 600000
    or tonumber(os.getenv("STANDIN_DELAY_MS") or "")
    or 0
  if wait_ms > 0 then
    vim.wait(wait_ms)
  end
  io.write(("filetree-helper 0.0.0-standin (protocol %d)\n"):format(protocol))
  return
end

local stdin = assert(uv.new_pipe(false))
local stdout = assert(uv.new_pipe(false))
stdin:open(0)
stdout:open(1)

local silent = (os.getenv("STANDIN_SILENT") or "") ~= ""
local delay = tonumber(os.getenv("STANDIN_DELAY_MS") or "") or 0
local unpacker = vim.mpack.Unpacker()
local buffer = ""
local done = false

stdin:read_start(function(err, chunk)
  if err or not chunk then
    done = true
    return
  end
  buffer = buffer .. chunk
  local pos = 1
  while pos <= #buffer do
    local msg, nextpos = unpacker(buffer, pos)
    if msg == nil then
      break
    end
    pos = nextpos
    if type(msg) == "table" and msg[1] == 0 and msg[3] == "ping" and not silent then
      local answer = vim.mpack.encode({
        1,
        msg[2],
        vim.NIL,
        {
          name = "filetree-helper",
          version = "0.0.0-standin",
          protocol = protocol,
          pid = uv.os_getpid(),
        },
      })
      if delay > 0 then
        local timer = assert(uv.new_timer())
        timer:start(delay, 0, function()
          timer:close()
          stdout:write(answer)
        end)
      else
        stdout:write(answer)
      end
    end
  end
  buffer = buffer:sub(pos)
end)

while not done do
  uv.run("once")
end
