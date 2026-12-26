-- TESTS/fs_ask_program_foreign_spec.lua -- fs.open.ask_program: a path on another computer is asked about, with the
-- name of the computer, before anything looks at it (on Windows the look signs in there). Every look is recorded and
-- answered here; the dialog is the real one. Which path is on another computer: TESTS/fs_foreign_host_spec.lua.

return function(H)
  local eq, ok = H.eq, H.ok
  local ask_program = require("lib.nvim.fs.open.ask_program")
  local foreign_host = require("lib.nvim.fs.foreign_host")

  -- How long a question takes no answer is not what this spec is about (ui_kit_ask_grace_spec is): a short moment,
  -- which `press` still waits out.
  local confirm = require("lib.nvim.ui.kit.confirm")
  local grace = confirm.ASK_HOTKEY_GRACE_MS
  confirm.ASK_HOTKEY_GRACE_MS = 20
  H.after_spec(function()
    confirm.ASK_HOTKEY_GRACE_MS = grace
  end)

  local looks, opened, uis = {}, 0, { {} }
  local function open()
    opened = opened + 1
    return true
  end
  local function press(key)
    -- a question nobody asked for takes no answer in its first moment
    vim.wait(require("lib.nvim.ui.kit.confirm").ASK_HOTKEY_GRACE_MS + 50)
    vim.api.nvim_feedkeys(vim.keycode(key), "xt", false)
    vim.wait(30)
  end
  local function shown()
    return (table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), ""):gsub("%s+", ""))
  end
  ---@param name string
  ---@param answer any  for a path on another computer
  ---@param fn fun()
  local function recorded(name, answer, fn)
    local real = vim.uv[name]
    H.with_patched(vim.uv, name, function(path, ...)
      if type(path) == "string" and foreign_host(path) then
        looks[#looks + 1] = name .. " " .. path
        return answer
      end
      return real(path, ...)
    end, fn)
  end

  -- as on Windows, where `//server/x` is on another computer
  local ask_here = ask_program
  ask_program = function(path, fn, warn, opts)
    return ask_here(path, fn, warn, vim.tbl_extend("keep", opts or {}, { system = "windows" }))
  end

  ---The question about `path`, which has to come before any look.
  local function asked(path, opts)
    looks, opened = {}, 0
    eq(ask_program(path, open, nil, opts), nil, "asked: " .. path)
    eq(table.concat(looks, "\n"), "", "no look before the answer: " .. path)
    eq(opened, 0, path)
    return shown()
  end

  local buffer = vim.api.nvim_get_current_buf()
  local cwd = vim.uv.cwd()
  local done, err = pcall(function()
    H.with_patched(vim.api, "nvim_list_uis", function()
      return uis
    end, function()
      recorded("fs_stat", { type = "file", mode = 0 }, function()
        recorded("fs_realpath", nil, function()
          local file = "//far-server/share/notes.txt"
          for path, name in pairs({
            [file] = "far-server",
            ["\\\\Far-Server\\share\\notes.txt"] = "far-server",
            ["file://far-server/share/notes.txt"] = "far-server",
            ["//wsl.localhost/Distro/notes.txt"] = "wsl.localhost",
            ["//./C:/../UNC/far-server/notes.txt"] = "(itsnameisnotclear)",
          }) do
            local text = asked(path)
            ok(text:find("anothercomputer:" .. name, 1, true), "names the computer: " .. text)
            press("<CR>")
            eq(#looks + opened, 0, "<CR> is no: " .. path)
          end

          asked(file)
          press("y")
          eq(opened, 1, "yes opens it")

          -- a program on it: its own question, once the look is allowed
          asked("//far-server/share/tool.exe")
          press("y")
          eq(opened, 0, "yes to the computer is no yes to the program")
          ok(shown():find("Startit?", 1, true), "asked about the program")
          press("y")
          eq(opened, 1)

          -- the user has said yes already
          opened = 0
          eq(ask_program(file, open, nil, { host_asked = true }), true, "nobody is asked twice")
          eq(
            ask_program("//./pipe/notes.txt", open, nil, { host_asked = true }),
            true,
            "nor for an unclear one"
          )
          eq(opened, 2)
          asked(file, { host_asked = false })
          press("<CR>")

          -- the computers the user works on
          opened = 0
          eq(
            ask_program(file, open, nil, { own = { "/home/x", "//FAR-SERVER/project/a.md" } }),
            true
          )
          eq(opened, 1, "an own one is not asked about")
          asked("//./pipe/notes.txt", { own = { "//./pipe/a.md" } })
          press("<CR>")
          eq(opened, 0, "an unclear one is nobody's own")

          vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false))
          vim.api.nvim_buf_set_name(0, "//far-server/project/page.md")
          local named = foreign_host(vim.api.nvim_buf_get_name(0)) == "far-server"
          if named then
            eq(ask_program(file, open), true, "the computer of the current file")
          end
          ok(named, "the buffer keeps its name")
          vim.api.nvim_buf_delete(0, { force = true })
          H.with_patched(vim.uv, "cwd", function()
            return "\\\\far-server\\project"
          end, function()
            eq(ask_program(file, open), true, "the computer of the working directory")
            asked(file, { own = {} })
            press("<CR>")
          end)

          -- the system, as the platform modules say it; under WSL the file is there (`fs_stat` answers)
          for system, is in pairs({
            windows = { is_windows = true },
            wsl = { is_wsl = true },
            linux = {},
            macos = { is_macos = true },
          }) do
            local saved = {}
            for _, name in ipairs({ "is_windows", "is_wsl", "is_macos" }) do
              local module = "lib.nvim.cross.platform." .. name
              saved[name] = package.loaded[module] or false
              package.loaded[module] = function()
                return is[name] == true
              end
            end
            opened = 0
            local fine, result = pcall(ask_here, file, open)
            for name, module in pairs(saved) do
              package.loaded["lib.nvim.cross.platform." .. name] = module or nil
            end
            assert(fine, result)
            eq(result == nil, system == "windows", system .. ": asked about a path")
            if result == nil then
              press("<CR>")
            end
          end

          -- where `//x/y` is an ordinary path, only the place for a computer in an address names one
          for _, path in ipairs({
            file,
            "\\\\far-server\\x.txt",
            "//./pipe/x.txt",
            "file:////far-server/x.txt",
          }) do
            opened = 0
            eq(ask_here(path, open, nil, { system = "other" }), true, "not asked: " .. path)
            eq(opened, 1)
          end
          asked("file://far-server/share/notes.txt", { system = "other" })
          press("<CR>")
          for _, path in ipairs({ "file://far-server/notes.txt", "file:////far-server/notes.txt" }) do
            asked(path, { system = "wsl" })
            press("<CR>")
          end

          looks, opened, uis = {}, 0, {}
          local why
          eq(
            ask_program(file, open, function(message)
              why = message
            end),
            false,
            "nobody to ask"
          )
          eq(#looks + opened, 0, "nothing is looked at or started")
          ok(why and why:find(file, 1, true), "and it is said")
        end)
      end)
      -- WSL: a file Linux does not have; its name reaches the opener as it is
      uis = { {} }
      recorded("fs_stat", nil, function()
        eq(ask_here("//far-server/share/notes.txt", open, nil, { system = "wsl" }), nil)
        ok(shown():find("anothercomputer:far-server", 1, true), "asked under WSL")
        press("<CR>")
      end)
    end)
  end)
  -- a question left open by a failure keeps its window on its buffer
  pcall(vim.api.nvim_set_current_buf, buffer)
  eq(vim.uv.cwd(), cwd)
  if not done then
    error(err, 0)
  end
end
