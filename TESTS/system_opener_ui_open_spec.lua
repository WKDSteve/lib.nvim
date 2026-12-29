-- TESTS/system_opener_ui_open_spec.lua -- fs.open.url.system_opener through Neovim's real `vim.ui.open`, which
-- normalizes a path: "./" goes away, a leading "~" is the home folder, `$NAME` is a variable. Only the start of
-- the program is replaced, so that this is the argument list an opener would get. Nothing is started.

return function(H)
  local function eq(got, want, message)
    H.eq(vim.inspect(got), vim.inspect(want), message)
  end
  if vim.fn.has("win32") == 1 then
    print("n/a  vim.ui.open is not used on Windows")
    return
  end
  local builtin = vim.ui.open
  H.ok(debug.getinfo(builtin, "S").source:find("vim/ui%.lua$"), "vim.ui.open is Neovim's own")
  local open = require("lib.nvim.fs.open.url.system_opener").open

  local mac
  local saved = {}
  for _, name in ipairs({ "is_windows", "is_wsl", "is_macos" }) do
    local module = "lib.nvim.cross.platform." .. name
    saved[module] = package.loaded[module] or false
    package.loaded[module] = function()
      return mac and name == "is_macos"
    end
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/$LIB_UI_OPEN", "p")
  dir = vim.fs.normalize(assert(vim.uv.fs_realpath(dir)), { expand_env = false })
  local cwd = assert(vim.uv.cwd())
  for _, name in ipairs({ "-n.md", "~n.md", "$LIB_UI_OPEN.md", "val.md", "n.md" }) do
    vim.fn.writefile({ name }, dir .. "/" .. name)
  end

  local argv, starter ---@type string[]|nil, string|nil
  ---@param by string
  ---@return fun(cmd: string[]): any
  local function stand_in(by, answer)
    return function(cmd)
      argv, starter = cmd, by
      return answer
    end
  end

  local function body()
    ---What the opener gets for `target`.
    ---@param target string
    ---@param cfg? table
    ---@return string
    local function argument(target, cfg)
      argv, starter = nil, nil
      local opened, why = open(target, cfg)
      H.ok(opened, target .. ": dispatched: " .. tostring(why))
      local got = assert(argv, target .. ": nothing was started")
      eq({ #got, got[1] }, { 2, mac and "open" or "xdg-open" }, target .. ": one argument")
      return got[2]
    end

    for _, on_mac in ipairs({ false, true }) do
      mac = on_mac
      local on = mac and "macos: " or "linux: "

      for _, target in ipairs({ "-n.md", "./-n.md", "$LIB_UI_OPEN/../-n.md", "-gone.md" }) do
        local name = target:match("[^/]*$")
        eq(argument(target):gsub("/%$LIB_UI_OPEN/%.%.", ""), dir .. "/" .. name, on .. target)
      end
      eq(argument("-n.md", { prefer_ui_open = false }), "./-n.md", on .. "without vim.ui.open")
      eq(argument("~n.md"), dir .. "/~n.md", on .. "~n.md is a name")
      eq(argument("~gone.md"), dir .. "/~gone.md", on .. "... also when it is not there")

      for _, target in ipairs({
        "$LIB_UI_OPEN.md",
        dir .. "/$LIB_UI_OPEN.md",
        "www.example.com/$LIB_UI_OPEN",
        "www.example.com/%LIB_UI_OPEN%",
        "https://example.com/?q=$LIB_UI_OPEN&r=%20",
        "https://not a host:x/$LIB_UI_OPEN",
        "mailto:a@example.com?body=$LIB_UI_OPEN",
        "file:///srv/$LIB_UI_OPEN.md",
        "<https://example.com/$LIB_UI_OPEN",
        dir .. "/%LIB_UI_OPEN%.md",
      }) do
        eq(argument(target), target, on .. "arrives as it is")
        eq(
          argument(target, { prefer_ui_open = false }),
          target,
          on .. "... also without vim.ui.open"
        )
      end

      -- typed, and not there: expanded as before
      eq(argument("$LIB_UI_OPEN/gone.md"), "val/gone.md", on .. "a variable")
      eq(argument(dir .. "/$LIB_UI_OPEN.txt"), dir .. "/val.txt", on .. "... in a path")
      H.with_patched(vim.uv, "os_homedir", function()
        return dir
      end, function()
        eq(argument("~/gone.md"), dir .. "/gone.md", on .. "the home folder")
        eq(argument("~/$LIB_UI_OPEN.md"), dir .. "/$LIB_UI_OPEN.md", on .. "... and a file in it")
      end)

      -- the order: vim.ui.open whenever it hands over what it got
      for _, target in ipairs({ "https://example.com/a", "n.md", "-n.md", "$LIB_UI_OPEN_UNSET.md" }) do
        argument(target)
        eq(starter, "vim.system", on .. target .. ": by vim.ui.open")
      end
      argument("www.example.com/$LIB_UI_OPEN")
      eq(starter, "jobstart", on .. "not where it would put a value")
    end

    -- an override of the user is called for every target, with the name as it is
    local asked
    H.with_patched(vim.ui, "open", function(target)
      asked = target
      return {}
    end, function()
      for target, want in pairs({
        ["www.example.com/$LIB_UI_OPEN"] = "www.example.com/$LIB_UI_OPEN",
        ["$LIB_UI_OPEN.md"] = "$LIB_UI_OPEN.md",
        ["https://example.com/a"] = "https://example.com/a",
        ["-n.md"] = dir .. "/-n.md",
      }) do
        argv, asked = nil, nil
        H.ok(open(target), "override: " .. target)
        eq(asked, want, "override: it gets the target")
        eq(argv, nil, "override: ... alone")
      end
    end)
  end

  vim.env.LIB_UI_OPEN = "val"
  local real_has = vim.fn.has
  local passed, err = pcall(function()
    vim.uv.chdir(dir)
    H.with_patched(vim, "system", stand_in("vim.system", { pid = 1 }), function()
      H.with_patched(vim.fn, "jobstart", stand_in("jobstart", 1), function()
        H.with_patched(vim.fn, "executable", function(name)
          return name == "xdg-open" and 1 or 0
        end, function()
          H.with_patched(vim.fn, "has", function(feature)
            if feature == "mac" or feature == "macunix" then
              return mac and 1 or 0
            end
            return real_has(feature)
          end, body)
        end)
      end)
    end)
  end)

  vim.uv.chdir(cwd)
  vim.env.LIB_UI_OPEN = nil
  for module, value in pairs(saved) do
    package.loaded[module] = value or nil
  end
  vim.fn.delete(dir, "rf")
  if not passed then
    error(err, 0)
  end
end
