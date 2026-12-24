-- TESTS/composer_path_literal_spec.lua — the composer's PATH, DIR and FILE with names like `$NAME`
--
-- Every folder really called `$LIB_CPL` has the folder of the variable (`val`) beside it, with the same
-- files in it: what is meant shows in the path, and a wrong reading finds a file too.

return function(H)
  local eq, ok = H.eq, H.ok
  local argtypes = require("lib.nvim.bindings.usercmd.composer.argtypes")
  local composer = require("lib.nvim.bindings.usercmd.composer")
  local core = require("lib.nvim.fs.complete_path.core")
  local uv = vim.uv or vim.loop

  local base = vim.fn.tempname()
  vim.fn.mkdir(base, "p")
  base = (assert(uv.fs_realpath(base)):gsub("\\", "/"))

  local function file(rel)
    vim.fn.mkdir(vim.fs.dirname(base .. "/" .. rel), "p")
    assert(io.open(base .. "/" .. rel, "w")):close()
  end
  local function value(kind, raw)
    local valid, path = argtypes.get(kind).validate(raw)
    return valid and path or "rejected"
  end

  local cwd = uv.cwd()
  local passed, err = pcall(function()
    vim.env.LIB_CPL = "val"
    vim.env.LIB_CPL_BASE = base
    vim.env.LIB_CPL_UNSET = nil
    uv.chdir(base)

    local folders =
      { "$LIB_CPL", "%LIB_CPL%", "a $LIB_CPL b", "50% off", "with blank", "~$LIB_CPL" }
    for _, name in ipairs(folders) do
      file(name .. "/f.txt")
      file(name .. "/sub/g.txt")
      file("in/" .. name .. "/f.txt")
      file("in/" .. name .. "/sub/g.txt")
    end
    for _, name in ipairs({ "val", "a val b", "~val", "in/val", "in/a val b", "in/~val" }) do
      file(name .. "/f.txt")
      file(name .. "/sub/g.txt")
    end
    file("$LIB_CPL.txt")
    file("val.txt")
    file("val/only.txt")
    file("~/f.txt")
    file("~$LIB_CPL.docx")

    -- ---------------------------------------------- absolute, as it is there

    for _, name in ipairs(folders) do
      local at = base .. "/" .. name
      eq(value("PATH", at .. "/f.txt"), at .. "/f.txt", "PATH: a file in " .. name)
      eq(value("FILE", at .. "/f.txt"), at .. "/f.txt", "FILE: a file in " .. name)
      eq(value("DIR", at .. "/sub"), at .. "/sub", "DIR: a folder in " .. name)
      eq(value("DIR", at), at, "DIR: " .. name)
      eq(value("PATH", at .. "/new.txt"), at .. "/new.txt", "PATH: a new file in " .. name)
      eq(value("PATH", at .. "/n/e/w.txt"), at .. "/n/e/w.txt", "PATH: new folders in " .. name)
    end
    eq(value("FILE", base .. "/$LIB_CPL.txt"), base .. "/$LIB_CPL.txt", "FILE: a file $NAME.txt")

    -- ---------------------------------------------- typed: expanded as ever

    vim.fn.mkdir(base .. "/plain/val", "p")
    file("plain/val/f.txt")
    eq(value("PATH", base .. "/plain/$LIB_CPL/f.txt"), base .. "/plain/val/f.txt", "no such folder")
    eq(value("FILE", base .. "/plain/${LIB_CPL}/f.txt"), base .. "/plain/val/f.txt", "... ${NAME}")
    eq(value("DIR", base .. "/plain/%LIB_CPL%"), base .. "/plain/val", "... %NAME%")
    eq(value("PATH", base .. "/none/$LIB_CPL/x"), base .. "/none/val/x", "... nor its parent")
    eq(value("PATH", base .. "/$LIB_CPL/$LIB_CPL.new"), base .. "/$LIB_CPL/val.new", "a new name")
    eq(value("PATH", "$LIB_CPL_BASE/x"), base .. "/x", "$NAME at the start")
    eq(
      value("PATH", "$LIB_CPL/f.txt"),
      "val/f.txt",
      "$NAME at the start, a folder of that name here"
    )
    eq(value("PATH", "$LIB_CPL_UNSET/x"), "$LIB_CPL_UNSET/x", "an unset variable")
    eq(value("PATH", ""), "", "nothing")
    eq(
      value("FILE", base .. "/$LIB_CPL/only.txt"),
      base .. "/val/only.txt",
      "FILE: only there expanded"
    )
    eq(value("FILE", base .. "/$LIB_CPL/none.txt"), "rejected", "FILE: nowhere")
    H.with_patched(uv, "os_homedir", function()
      return base
    end, function()
      eq(value("PATH", "~/x"), base .. "/x", "~")
      eq(value("PATH", "~/plain/$LIB_CPL/x"), base .. "/plain/val/x", "~ and a variable")
      eq(value("FILE", "~/$LIB_CPL/f.txt"), base .. "/$LIB_CPL/f.txt", "~ and a folder $NAME")
    end)

    -- ---------------------------------------------- what <Tab> offers is what is taken

    local function real(path)
      return (uv.fs_realpath(path) or path):gsub("\\", "/")
    end
    -- folder as listed -> leads that list it
    local leads = {
      [""] = { "", base .. "/", "$LIB_CPL_BASE/", "~/", "./" },
      ["$LIB_CPL"] = {
        base .. "/$LIB_CPL/",
        "$LIB_CPL_BASE/$LIB_CPL/",
        "~/$LIB_CPL/",
        "./$LIB_CPL/",
      },
      ["in"] = { "in/", base .. "/in/", "~/in/" },
      ["in/$LIB_CPL"] = { "in/$LIB_CPL/", base .. "/in/$LIB_CPL/" },
      ["a $LIB_CPL b"] = { "a $LIB_CPL b/", "~/a $LIB_CPL b/" },
      ["~$LIB_CPL"] = { "~$LIB_CPL/", base .. "/~$LIB_CPL/" },
      ["50% off"] = { "50% off/" },
    }
    if vim.fn.has("win32") == 0 then
      table.insert(leads["$LIB_CPL"], "\\$LIB_CPL/") -- the "$" escaped
    end
    H.with_patched(uv, "os_homedir", function()
      return base
    end, function()
      for folder, list in pairs(leads) do
        for _, lead in ipairs(list) do
          for _, kind in ipairs({ "PATH", "FILE", "DIR" }) do
            local seen = 0
            for _, cand in ipairs(argtypes.get(kind).complete(lead)) do
              local name = cand:gsub("/$", ""):match("[^/]*$")
              local entry = (base .. "/" .. folder):gsub("/$", "") .. "/" .. name
              local is_folder = cand:sub(-1) == "/"
              -- FILE offers folders on the way to a file, but takes only files
              if not (kind == "FILE" and is_folder) then
                eq(real(value(kind, cand)), entry, ("%s: %q offers %q"):format(kind, lead, cand))
              end
              seen = seen + 1
            end
            ok(seen > 0, ("%s: %q offers something"):format(kind, lead))
          end
        end
      end
    end)

    -- ---------------------------------------------- through a command

    local got
    composer.verb("SpecComposerPathLiteral", {
      desc = "spec",
      routes = {
        {
          path = { "go" },
          args = { { name = "path", type = "PATH" } },
          run = function(ctx)
            got = ctx.args.path
          end,
        },
      },
    })
    vim.cmd({ cmd = "SpecComposerPathLiteral", args = { "go", base .. "/$LIB_CPL/f.txt" } })
    eq(got, base .. "/$LIB_CPL/f.txt", "a command gets the file it was given")

    -- ---------------------------------------------- Windows, on a made-up file system

    local there = { ["C:\\d"] = true, ["C:\\d\\$LIB_CPL"] = true, ["C:"] = true }
    local windows = {
      windows = true,
      exists = function(path)
        return there[path] == true
      end,
    }
    eq(
      core.resolve("C:\\d\\$LIB_CPL\\new", windows),
      "C:\\d\\$LIB_CPL\\new",
      "Windows: a folder $NAME"
    )
    eq(core.resolve("C:\\d\\%LIB_CPL%\\new", windows), "C:\\d\\val\\new", "Windows: a variable")
    eq(core.resolve("%LIB_CPL%\\new", windows), "val\\new", "Windows: a variable at the start")
  end)

  pcall(vim.api.nvim_del_user_command, "SpecComposerPathLiteral")
  uv.chdir(cwd)
  vim.env.LIB_CPL = nil
  vim.env.LIB_CPL_BASE = nil
  vim.fn.delete(base, "rf")
  ok(passed, tostring(err))
end
