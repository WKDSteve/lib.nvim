-- TESTS/collapse_dots_spec.lua -- lib.nvim.cross.fs.separators.collapse_dots: `.` and `..` as text, and the root they
-- never leave. Nothing is looked up, so the Windows rules run on every system.

return function(H)
  local collapse = require("lib.nvim.cross.fs.separators.collapse_dots")
  local IS_WINDOWS = "lib.nvim.cross.platform.is_windows"

  -- { path, on Windows, elsewhere (when it is another) }
  local CASES = {
    { "a/./b/../c", "a/c" },
    { "/a/../../b", "/b" },
    { "/a//b/", "/a/b" },
    { "E:/../x", "E:/x" },
    { "C:\\a\\..\\b", "C:/b" },
    { "C://a", "C:/a" },
    { "../a/./b", "../a/b" },
    { "a//server/share", "a/server/share" },
    { "", "" },
    { "/", "/" },
    { "//", "/" },
    { "\\\\\\", "/" },
    -- a share
    { "//nas/share/a", "//nas/share/a", "/nas/share/a" },
    { "\\\\nas\\share\\a\\.\\b", "//nas/share/a/b", "/nas/share/a/b" },
    { "\\/nas/share//a/", "//nas/share/a", "/nas/share/a" },
    { "///nas/share/a", "//nas/share/a", "/nas/share/a" },
    { "//wsl.localhost/Distro/a/../b", "//wsl.localhost/Distro/b", "/wsl.localhost/Distro/b" },
    { "//nas/share/a/../../../b", "//nas/share/b", "/b" },
    { "//nas/share/..", "//nas/share", "/nas" },
    { "//nas/../other/share/a", "//nas/other/share/a", "/other/share/a" },
    { "//nas", "//nas", "/nas" },
    -- a device path
    { "//?/C:/a/../../b", "//?/C:/b", "/?/C:/b" },
    { "\\\\.\\pipe\\a", "//./pipe/a", "/pipe/a" },
    { "//?/UNC/nas/share/a/../../../b", "//?/UNC/nas/share/b", "/?/UNC/b" },
  }
  for _, c in ipairs(CASES) do
    H.eq(collapse(c[1], { win = true }), c[2], ("%s on Windows"):format(c[1]))
    H.eq(collapse(c[1], { win = false }), c[3] or c[2], ("%s elsewhere"):format(c[1]))
  end

  -- without the option the system decides; a second value of `gsub` is no option
  local real = package.loaded[IS_WINDOWS]
  local ok_run, err = pcall(function()
    for _, win in ipairs({ true, false }) do
      package.loaded[IS_WINDOWS] = function()
        return win
      end
      local want = win and "//nas/share/b" or "/nas/share/b"
      H.eq(collapse("//nas/share/a/../b"), want, "the system decides")
      H.eq(collapse(("//nas/share/x"):gsub("x", "b")), want, "a count is no option")
    end
  end)
  package.loaded[IS_WINDOWS] = real
  assert(ok_run, err)
end
