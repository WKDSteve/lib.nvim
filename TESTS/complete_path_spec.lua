-- TESTS/complete_path_spec.lua — lib.nvim.fs.complete_path
--
-- Real folders in a temp directory, which is the working directory meanwhile. Every name is taken
-- literally; for ordinary leads `getcompletion` is the reference.

return function(H)
  local eq, ok = H.eq, H.ok

  local complete_path = require("lib.nvim.fs.complete_path")
  local argtypes = require("lib.nvim.bindings.usercmd.composer.argtypes")
  local uv = vim.uv or vim.loop
  local windows = vim.fn.has("win32") == 1

  local base = vim.fn.tempname()
  vim.fn.mkdir(base, "p")
  base = (assert(uv.fs_realpath(base)):gsub("\\", "/"))

  local function dir(rel)
    assert(vim.fn.mkdir(base .. "/" .. rel, "p") == 1)
  end
  local function file(rel)
    assert(io.open(base .. "/" .. rel, "w")):close()
  end
  local function list(...)
    return table.concat(complete_path(...), "|")
  end

  local odd = {
    "x`mkdir marker`",
    "it's",
    "$(mkdir marker)",
    "50% off",
    "%h",
    "#1",
    "a#b",
    "app [old]",
    "[x]",
    "{a,b}",
    "{open",
    "a,b",
    "with space",
    "-dash",
    "+plus",
    "Ünal",
    "~tilde",
    "$LIB_CP_UNSET",
  }
  if not windows then
    vim.list_extend(odd, { 'say "hi"', "a*b", "a?b", "two\nlines", "back\\slash" })
  end

  local cwd = uv.cwd()
  local saved = vim.env.LIB_CP_BASE
  local passed, err = pcall(function()
    vim.cmd.cd({ base, magic = { file = false, bar = false } })
    vim.env.LIB_CP_BASE = base

    -- ---------------------------------------------- names are literal

    for _, name in ipairs(odd) do
      dir("odd/" .. name .. "/sub")
      file("odd/" .. name .. "/file.txt")
    end
    for _, name in ipairs(odd) do
      local label = "complete_path: " .. vim.inspect(name)
      local at = "odd/" .. name
      eq(list(at .. "/"), at .. "/file.txt|" .. at .. "/sub/", label .. " as the folder")
      eq(list(at .. "/", "dir"), at .. "/sub/", label .. " as the folder, directories only")
      eq(list(at .. "/f"), at .. "/file.txt", label .. " with a partial name behind it")
      eq(list(at), at .. "/", label .. " as the last part")
      ok(
        vim.tbl_contains(complete_path("odd/" .. name:sub(1, 1)), at .. "/") or name:byte() >= 0x80,
        label .. " from its first character"
      )
      eq(list(base .. "/" .. at .. "/s"), base .. "/" .. at .. "/sub/", label .. " absolute")
      eq(list("$LIB_CP_BASE/" .. at .. "/s"), base .. "/" .. at .. "/sub/", label .. " below $NAME")
      for _, type_name in ipairs({ "PATH", "DIR", "FILE" }) do
        eq(
          table.concat(argtypes.get(type_name).complete(at .. "/s"), "|"),
          at .. "/sub/",
          label .. " through the composer's " .. type_name
        )
      end
    end
    eq(uv.fs_stat(base .. "/marker"), nil, "complete_path: no name was run as a command")
    eq(list("odd/*"), "", "complete_path: a pattern is no pattern")

    -- ---------------------------------------------- ordinary leads

    dir("plain/my dir/in")
    dir("plain/Ärger")
    dir("plain/.hidden")
    file("plain/my dir/a b.txt")
    for _, name in ipairs({ "b.txt", "a.txt", "B.txt", "_u.txt", "note~1.txt", ".rc", "z.o" }) do
      file("plain/" .. name)
    end
    local linked = uv.fs_symlink(base .. "/plain/my dir", base .. "/plain/link")
    if linked then
      uv.fs_symlink(base .. "/plain/nowhere", base .. "/plain/dangling")
    end

    local function reference(lead, kind)
      return (table.concat(vim.fn.getcompletion(lead, kind), "|"):gsub("\\", "/"))
    end
    local leads = {
      "pl",
      "plain/",
      "plain//",
      "./plain/",
      "plain/b",
      "plain/my d",
      "plain/my dir/",
      "plain/my dir/a b",
      "plain/Är",
      "plain/.",
      "plain/..",
      "plain/.r",
      "plain/../pl",
      "plain/note~",
      "plain/nothing",
      "nowhere/x",
      base .. "/plain/m",
      "$LIB_CP_BASE",
      "$LIB_CP_BASE/plain/m",
    }
    if not windows then
      vim.list_extend(leads, { "plain/my\\ d", "plain/my\\ dir/", "${LIB_CP_BASE}/plain/m" })
    end
    for _, lead in ipairs(leads) do
      for _, kind in ipairs({ "file", "dir" }) do
        eq(
          list(lead, kind),
          reference(lead, kind),
          ("complete_path: %q (%s) as getcompletion"):format(lead, kind)
        )
      end
    end
    eq(list("plain/my"), "plain/my dir/", "complete_path: kind defaults to file")

    H.with_patched(uv, "os_homedir", function()
      return base
    end, function()
      eq(list("~/pl"), "~/plain/", "complete_path: ~ stays as typed")
      eq(list("~/plain/my dir/"), "~/plain/my dir/a b.txt|~/plain/my dir/in/", "... with a blank")
      eq(list("~"), base .. "/", "complete_path: ~ alone is the home folder")
    end)

    -- ---------------------------------------------- letter case

    local fic, wic = vim.o.fileignorecase, vim.o.wildignorecase
    local in_case, case_err = pcall(function()
      vim.o.fileignorecase, vim.o.wildignorecase = false, true
      eq(list("plain/MY"), "plain/my dir/", "complete_path: 'wildignorecase'")
      eq(list("plain/är"), "plain/Ärger/", "complete_path: ... beyond ASCII")
      vim.o.fileignorecase, vim.o.wildignorecase = true, false
      eq(list("plain/MY"), "plain/my dir/", "complete_path: 'fileignorecase'")
    end)
    vim.o.fileignorecase, vim.o.wildignorecase = fic, wic
    ok(in_case, tostring(case_err))

    -- ---------------------------------------------- a candidate, escaped and typed again

    local function again(cand)
      return (cand:gsub(" ", "\\ "))
    end
    dir("deep dir/in ner/last one")
    if not windows then
      dir("deep dir/x\\y z/q r")
      eq(list(again("deep dir/x\\y z/")), "deep dir/x\\y z/q r/", "complete_path: a name with both")
    end
    eq(
      list(again("deep dir/in")),
      "deep dir/in ner/",
      "complete_path: the escaped candidate goes on"
    )
    eq(list(again("deep dir/in ner/")), "deep dir/in ner/last one/", "complete_path: ... and on")
    require("lib.nvim.bindings.usercmd").create("SpecCompletePathDir", function() end, {
      nargs = "*",
      complete = "dir",
    })
    local typed = "deep"
    for _ = 1, 3 do
      typed = vim.fn.getcompletion("SpecCompletePathDir " .. typed, "cmdline")[1] or "nothing"
    end
    vim.api.nvim_del_user_command("SpecCompletePathDir")
    eq(typed, again("deep dir/in ner/last one/"), "complete_path: Tab by Tab through a command")

    -- ---------------------------------------------- no path at all

    eq(#complete_path("a\0b"), 0, "complete_path: a NUL byte")
    eq(#complete_path(nil), 0, "complete_path: no string")
  end)

  vim.env.LIB_CP_BASE = saved
  vim.cmd.cd({ cwd, magic = { file = false, bar = false } })
  vim.fn.delete(base, "rf")
  ok(passed, tostring(err))
end
