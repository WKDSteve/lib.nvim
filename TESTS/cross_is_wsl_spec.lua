-- TESTS/cross_is_wsl_spec.lua -- cross.platform.is_wsl: a WSL kernel counts only together with `wslpath`; the
-- environment markers of WSL count on their own. A Linux container on the WSL2 kernel ("microsoft" in the release
-- string, no wslpath, no WSL variables) is not WSL: nothing there can reach the Windows side.
---@diagnostic disable: missing-fields, duplicate-set-field

return function(H)
  local uv = vim.uv or vim.loop
  local real_uname, real_stat = uv.os_uname, uv.fs_stat
  local env_keys = { "WSL_DISTRO_NAME", "WSL_INTEROP" }
  local saved_env = {}
  for _, k in ipairs(env_keys) do
    saved_env[k] = vim.env[k]
  end
  local saved_module = package.loaded["lib.nvim.cross.platform.is_wsl"]

  ---@param release string
  ---@param wslpath boolean
  ---@param env? table<string, string>
  ---@return boolean
  local function detect(release, wslpath, env)
    uv.os_uname = function()
      return { release = release }
    end
    uv.fs_stat = function(path)
      if path:find("wslpath", 1, true) then
        return wslpath and {} or nil
      end
      return real_stat(path)
    end
    for _, k in ipairs(env_keys) do
      vim.env[k] = env and env[k] or nil
    end
    package.loaded["lib.nvim.cross.platform.is_wsl"] = nil
    return require("lib.nvim.cross.platform.is_wsl")()
  end

  local ok, err = pcall(function()
    H.eq(detect("5.15.153.1-microsoft-standard-WSL2", true), true, "WSL kernel with wslpath is WSL")
    H.eq(
      detect("5.15.153.1-microsoft-standard-WSL2", false),
      false,
      "WSL kernel without wslpath (container) is not WSL"
    )
    H.eq(
      detect("6.8.0-generic", false, { WSL_DISTRO_NAME = "Arch" }),
      true,
      "the WSL_DISTRO_NAME marker counts alone"
    )
    H.eq(
      detect("6.8.0-generic", false, { WSL_INTEROP = "/run/WSL/1_interop" }),
      true,
      "the WSL_INTEROP marker counts alone"
    )
    H.eq(
      detect("6.8.0-generic", true),
      false,
      "a plain Linux kernel is not WSL even if wslpath exists"
    )
    -- the release file is only a fallback for a missing uname: run inside WSL, it names the real (WSL) kernel and
    -- must not overrule the release uname gave
    local real_open = io.open
    -- luacheck: push ignore 122 (a stand-in for the one file the module reads)
    io.open = function(path, ...)
      if path == "/proc/sys/kernel/osrelease" then
        return {
          read = function()
            return "5.15.153.1-microsoft-standard-WSL2"
          end,
          close = function() end,
        }
      end
      return real_open(path, ...)
    end
    local ok_fb, plain = pcall(detect, "6.8.0-generic", true)
    io.open = real_open
    -- luacheck: pop
    H.eq(ok_fb and plain, false, "uname answered: the release file is not read")

    -- the first call may come from a libuv callback, where `vim.env` raises E5560
    detect("6.8.0-generic", false)
    vim.env.WSL_DISTRO_NAME = "Arch"
    package.loaded["lib.nvim.cross.platform.is_wsl"] = nil
    local is_wsl = require("lib.nvim.cross.platform.is_wsl")
    local answer ---@type { ok: boolean, value: any }?
    local timer = assert(uv.new_timer())
    timer:start(0, 0, function()
      timer:close()
      local called, value = pcall(is_wsl)
      answer = { ok = called, value = value }
    end)
    vim.wait(2000, function()
      return answer ~= nil
    end, 5)
    H.eq(answer and answer.value, true, "asked in a fast event")
  end)

  uv.os_uname, uv.fs_stat = real_uname, real_stat
  for _, k in ipairs(env_keys) do
    vim.env[k] = saved_env[k]
  end
  package.loaded["lib.nvim.cross.platform.is_wsl"] = saved_module
  if not ok then
    error(err, 0)
  end
end
