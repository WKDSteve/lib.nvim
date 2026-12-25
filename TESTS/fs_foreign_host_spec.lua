-- TESTS/fs_foreign_host_spec.lua -- lib.nvim.fs.foreign_host: the computer in a path or a `file:` URI, from the text
-- alone. One table for what gopath.nvim (`gopath.util.share`) and lsp.nvim (`lsp.core.foreign`) each had for
-- themselves; the last column names the one a case comes from ("both" had it, "new" is from neither).

return function(H)
  local LOCAL = false
  local UNNAMED = ""

  -- { text, the answer, where the case comes from }
  local CASES = {
    -- plain and mixed separators
    { "//server/share/x", "server", "both" },
    { "//Server/share/x", "server", "lsp" },
    { "\\\\server\\share\\x", "server", "both" },
    { "\\\\SERVER\\Share\\x", "server", "new" },
    { "/\\server/share/x", "server", "both" },
    { "\\/server/share/x", "server", "both" },
    { "///server/share/x", "server", "both" },
    { "//server", "server", "gopath" },
    { "\\\\server", "server", "gopath" },
    { "//server/", "server", "gopath" },
    { "//server/share/a%20b.md", "server", "gopath" },
    { "\\\\server\\share\\it's.md", "server", "gopath" },
    { "//server/share/$HOME.md", "server", "gopath" },
    { "//server/share/a#b.md", "server", "gopath" },
    { "//server/share/my notes.md", "server", "gopath" },
    { "//server/share/folder/", "server", "gopath" },
    -- the name is what the text has
    { "//server?/share/x", "server?", "gopath" },
    { "\\\\server?\\share\\x", "server?", "gopath" },
    { "//server:445/share/x", "server:445", "gopath" },
    { "//server@80/share/x", "server@80", "gopath" },
    { "//localhost/c$/x", "localhost", "lsp" },
    { "//wsl.localhost/Distro/x", "wsl.localhost", "lsp" },
    { "//wsl$/Distro/x", "wsl$", "new" },
    { "//C:/x", "c:", "new" },
    -- whether a text is a path at all is up to the caller
    { "// see x.md", " see x.md", "gopath" },

    -- this computer
    { "", LOCAL, "lsp" },
    { "/", LOCAL, "new" },
    { "//", LOCAL, "new" },
    { "x.lua", LOCAL, "lsp" },
    { "src//x.lua", LOCAL, "both" },
    { "/home/me/x", LOCAL, "both" },
    { "/home//me/x", LOCAL, "lsp" },
    { "/home/me/../../x", LOCAL, "new" },
    { "C:/x", LOCAL, "both" },
    { "C:\\x", LOCAL, "lsp" },
    { "C:\\\\Users\\\\x.md", LOCAL, "gopath" },
    { "jdt://contents/x.class", LOCAL, "lsp" },
    { "https://server/x", LOCAL, "lsp" },

    -- device paths
    { "//?/UNC/server/share/x", "server", "both" },
    { "\\\\?\\UNC\\server\\share\\x", "server", "both" },
    { "\\\\.\\UNC\\server\\share\\x", "server", "gopath" },
    { "\\\\.\\unc\\server\\share\\x", "server", "lsp" },
    { "/??/UNC/server/share/x", "server", "lsp" },
    { "\\\\?\\C:\\x", LOCAL, "both" },
    { "//?/C:/x", LOCAL, "lsp" },
    { "//?/c:/x", LOCAL, "gopath" },
    { "//./C:/x", LOCAL, "both" },
    { "\\??\\C:\\x", LOCAL, "new" },
    { "\\\\?\\Volume{0a1b}\\x", LOCAL, "both" },
    { "//?/GLOBALROOT/Device/x", UNNAMED, "lsp" },
    { "//./pipe/x", UNNAMED, "lsp" },
    { "//?/UNC", UNNAMED, "new" },
    { "//?/UNC/./server/x", UNNAMED, "new" },
    { "//?", UNNAMED, "new" },
    { "///?/C:/x", UNNAMED, "new" },
    { "//?//C:/x", UNNAMED, "new" },
    { "//?//UNC/server/x", UNNAMED, "new" },

    -- ".." that leads to another computer
    { "//server/share/a/../x", "server", "lsp" },
    { "//server/./share/x", "server", "new" },
    { "//near/../server/share/x", UNNAMED, "lsp" },
    { "//near/share/../../server/x", UNNAMED, "lsp" },
    { "\\\\near\\share\\..\\..\\server\\x", UNNAMED, "new" },
    { "//../server/x", UNNAMED, "new" },
    { "//./C:/../UNC/server/x", UNNAMED, "lsp" },
    { "//?/Volume{0a1b}/../UNC/server/x", UNNAMED, "new" },
    { "//?/UNC/near/../server/share/x", UNNAMED, "lsp" },
    { "//?/C:/a/..", UNNAMED, "new" },
    { "//?/C:/a..b/x", LOCAL, "new" },

    -- file: URIs
    { "file://server/share/x", "server", "both" },
    { "FILE://server/share/x", "server", "lsp" },
    { "file://SERVER/share/x", "server", "new" },
    { "file:////server/share/x", "server", "both" },
    { "file:////Server/share/x", "server", "new" },
    { "file://///server/share/x", "server", "lsp" },
    { "file:\\\\server\\share\\x", "server", "new" },
    { "file:///home/me/x", LOCAL, "both" },
    { "file:///home//me/x", LOCAL, "lsp" },
    { "file:///C:/x", LOCAL, "both" },
    { "file://C:/x", LOCAL, "lsp" },
    { "file://C%3A/x", LOCAL, "new" },
    { "file://C:%5Cx", LOCAL, "new" },
    { "file:x", LOCAL, "new" },
    { "file://", LOCAL, "new" },
    -- what the handler of Windows drops in front of the scheme
    { "url:file://server/share/x", "server", "new" },
    { "URL:url:FILE:\\\\server\\share\\x", "server", "new" },
    { " file://server/share/x", "server", "new" },
    { "\tfile:////server/share/x", "server", "new" },
    { "url:file:///C:/x", LOCAL, "new" },
    { "url:https://server/x", LOCAL, "new" },
    { "url:/server/x", LOCAL, "new" },
    { " //server/x", LOCAL, "new" },
    -- a port or a user is no drive
    { "file://c:445/share/x", "c:445", "new" },
    { "file://a:b@server/share/x", "a:b@server", "new" },
    -- percent-escapes, decoded once
    { "file:///%2Fserver/share/x", "server", "lsp" },
    { "file:%2f%2fserver/share/x", "server", "lsp" },
    { "file:///%5C%5Cserver%5Cshare%5Cx", "server", "lsp" },
    { "file://%5C%5Cserver/share/x", "server", "new" },
    { "file://serve%72/share/x", "server", "new" },
    { "file:///%252Fserver/share/x", LOCAL, "new" },
    { "//%73erver/share/x", "%73erver", "new" },
    -- device paths and ".." in a URI
    { "file:////%3F/UNC/server/share/x", "server", "lsp" },
    { "file:///%3F%3F/UNC/server/share/x", "server", "new" },
    { "file:////%3F/C:/x", LOCAL, "new" },
    { "file://%3F/UNC/server/share/x", "server", "new" },
    { "file://%3F/C:/x", UNNAMED, "new" },
    { "file://./C:/x", UNNAMED, "new" },
    { "file://server/share/a/../x", "server", "new" },
    { "file://near/../server/share/x", UNNAMED, "new" },
    { "file://near/%2E%2E/server/share/x", UNNAMED, "new" },
    { "file:////near/%2E%2E/server/share/x", UNNAMED, "new" },
  }

  local file = vim.api.nvim_get_runtime_file("lua/lib/nvim/fs/foreign_host/init.lua", false)[1]
  H.ok(file, "the module is there")
  local chunk = assert(loadfile(file))
  require("lib.nvim.uri").decode("%41") -- loaded before the recorder is on

  -- Everything that reaches the disk, the system or another program is replaced while the module loads and answers.
  local touched = {}
  local function recorder(name)
    return setmetatable({}, {
      __index = function(_, key)
        return function(arg)
          touched[#touched + 1] = ("%s.%s(%s)"):format(name, tostring(key), tostring(arg))
        end
      end,
    })
  end
  local function recorded(fn)
    local run = fn
    for _, name in ipairs({ "uv", "loop", "fn", "fs", "api" }) do
      local inner = run
      run = function()
        H.with_patched(vim, name, recorder(name), inner)
      end
    end
    for _, name in ipairs({ "io", "os" }) do
      local inner = run
      run = function()
        H.with_patched(_G, name, recorder(name), inner)
      end
    end
    H.with_patched(vim, "system", recorder("system").run, run)
  end

  recorded(function()
    vim.uv.fs_stat("a")
    vim.fn.fnamemodify("b", ":p")
    io.open("c")
  end)
  H.eq(table.concat(touched, " "), "uv.fs_stat(a) fn.fnamemodify(b) io.open(c)", "the recorder")
  touched = {}

  local wrong = {}
  recorded(function()
    local foreign_host = chunk("lib.nvim.fs.foreign_host")
    for _, case in ipairs(CASES) do
      local text, want, from = case[1], case[2] or nil, case[3]
      local got = foreign_host(text)
      if got ~= want then
        wrong[#wrong + 1] = ("%s (%s): expected %s, got %s"):format(
          text,
          from,
          want and ("%q"):format(want) or "nil",
          got and ("%q"):format(got) or "nil"
        )
      end
    end
  end)
  H.eq(table.concat(wrong, "\n"), "", "the answers")
  H.eq(table.concat(touched, "\n"), "", "nothing is looked at")
end
