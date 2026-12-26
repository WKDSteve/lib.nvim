-- TESTS/fs_ask_program_consent_spec.lua -- what a yes of fs.open.ask_program covers while `open` runs: the same
-- program, and no other place that is written alike. The disk, the working directory and the dialog are stand-ins;
-- nothing is looked at and nothing is started.

return function(H)
  local eq = H.eq
  local ask_program = require("lib.nvim.fs.open.ask_program")
  local uv = vim.uv

  local cwd, real, asked = "", {}, {}
  local function fs_stat()
    return { type = "file", mode = 493 }
  end

  ---Say yes to `first`; while its `open` runs, the situation changes by `between` and `second` is asked about.
  ---@return "shared"|"asked"
  local function nested(system, first, second, between)
    asked = {}
    local inner = "not called"
    local opts = { system = system, host_asked = true }
    ask_program(first, function()
      if between then
        between()
      end
      inner = ask_program(second, function()
        return true
      end, nil, opts)
      return true
    end, nil, opts)
    eq(#asked, 1, "the first is asked about: " .. first)
    asked[1]()
    eq(#asked, inner == nil and 2 or 1, "a second question or none: " .. second)
    return inner == nil and "asked" or "shared"
  end

  local function case(expected, system, first, second, between, from)
    cwd, real = from or "/work", {}
    eq(
      nested(system, first, second, between),
      expected,
      ("%s: %q then %q"):format(system, first, second)
    )
  end

  H.with_patched(vim.api, "nvim_list_uis", function()
    return { {} }
  end, function()
    H.with_patched(require("lib.nvim.ui.dialog"), "yesno", function(_, _, answer)
      asked[#asked + 1] = function()
        answer(true)
      end
    end, function()
      H.with_patched(uv, "fs_stat", fs_stat, function()
        H.with_patched(uv, "fs_realpath", function(path)
          return real[path] or path
        end, function()
          H.with_patched(uv, "cwd", function()
            return cwd
          end, function()
            -- ── one place ────────────────────────────────────────────────
            case("shared", "windows", "//srv/s/a.exe", "//srv/s/a.exe")
            case("shared", "windows", "\\\\srv\\s\\a.exe", "//srv/s/a.exe")
            case("shared", "windows", "C:\\d\\a.exe", "C:/d/a.exe")
            case("shared", "windows", "\\d\\a.exe", "/d/a.exe", nil, "C:\\work")
            case("shared", "other", "/d/a.exe", "/d/a.exe")
            case("shared", "other", "a.exe", "a.exe")

            -- ── two places ───────────────────────────────────────────────
            for _, system in ipairs({ "windows", "other", "wsl" }) do
              case("asked", system, "//srv/s/a.exe", "/srv/s/a.exe")
              case("asked", system, "/srv/s/a.exe", "//srv/s/a.exe")
              case("asked", system, "a.exe", "a.exe", function()
                cwd = "/elsewhere"
              end)
              case("asked", system, "/d/a.exe", "/d/b.exe")
              case("asked", system, "/d/x/../a.exe", "/d/a.exe")
              case("asked", system, "/d/a.exe", "/d/a.exe", function()
                real["/d/a.exe"] = "/other/a.exe"
              end)
            end
            case("asked", "windows", "\\srv\\s\\a.exe", "C:\\srv\\s\\a.exe", nil, "C:\\work")
            case("asked", "windows", "\\d\\a.exe", "\\d\\a.exe", function()
              cwd = "D:\\work"
            end, "C:\\work")
            case("asked", "windows", "\\d\\a.exe", "\\d\\a.exe", function()
              cwd = "\\\\srv\\s\\work"
            end, "C:\\work")
            case("asked", "windows", "C:a.exe", "C:a.exe")
            case("asked", "windows", "//?/C:/d/a.exe", "\\\\?\\C:\\d\\a.exe")
            case("asked", "windows", "//./C:/d/a.exe", "//?/C:/d/a.exe")
            case("asked", "windows", "C:/d/a.exe", "C:/d/A.EXE")
            -- a backslash is a letter of a name where it is no separator
            case("asked", "other", "/d\\a.exe", "/d/a.exe")
            case("asked", "other", "\\a.exe", "\\a.exe", function()
              cwd = "/elsewhere"
            end)
          end)
        end)
      end)
    end)
  end)
end
