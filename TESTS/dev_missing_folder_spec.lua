-- TESTS/dev_missing_folder_spec.lua — a folder that is not there: `vim.fn.readdir` does not raise for one, it writes
-- E484 into `:messages`. Nothing that looks for the plugin of a repository or scans sibling repositories may do that.

return function(H)
  local eq, ok = H.eq, H.ok

  local root = (vim.fn.tempname():gsub("\\", "/"))
  local gone = root .. "/gone"
  vim.fn.mkdir(root .. "/empty", "p")
  vim.fn.mkdir(root .. "/one/lua/single", "p")
  vim.fn.writefile({}, root .. "/one/lua/loose.lua")
  vim.fn.mkdir(root .. "/two/lua/a", "p")
  vim.fn.mkdir(root .. "/two/lua/b", "p")

  ---@param what string
  ---@param fn fun(): any
  ---@return any
  local function silent(what, fn)
    vim.cmd("messages clear")
    local result = fn()
    eq(vim.trim(vim.fn.execute("messages")), "", what .. " writes nothing into :messages")
    return result
  end

  -- ------------------------------------------------- the plugin of a repository
  local util = require("lib.nvim.bindings.docs_util")
  silent("only_plugin", function()
    eq(util.only_plugin(gone), nil, "no repository")
    eq(util.only_plugin(root .. "/empty"), nil, "no lua folder")
    eq(util.only_plugin(root .. "/one"), "single", "the one folder; a file does not count")
    eq(util.only_plugin(root .. "/two"), nil, "two folders: nobody can pick")
  end)

  silent("the audit", function()
    require("lib.nvim.bindings.audit").keymap_actions(root .. "/empty")
  end)

  -- Called from outside any `lua/` folder, the plugin is looked up below `root`.
  for _, name in ipairs({ "autocmd", "usercmd" }) do
    local docs = require("lib.nvim.bindings." .. name .. ".docs")
    local err = silent(name .. ".docs.write", function()
      return (select(2, docs.write({ root = root .. "/empty" })))
    end)
    ok(
      tostring(err):find("could not infer the target directory", 1, true),
      name .. ": " .. tostring(err)
    )
  end

  -- ------------------------------------------------------- the scans and their commands
  local kit = require("lib.nvim.ui.kit")
  for module, command in pairs({
    duplicates = "SpecDuplicates",
    notify_scan = "SpecNotify",
    handrolled_scan = "SpecHandrolled",
  }) do
    local scan = require("lib.nvim.dev." .. module)
    eq(#silent(module .. ".scan", function()
      return scan.scan(gone)
    end), 0, module .. ": nothing found in no folder")

    scan.create_usercmd(command)
    local said, shown = {}, 0
    H.with_patched(kit, "viewer", function()
      shown = shown + 1
    end, function()
      H.with_patched(vim, "notify", function(msg)
        said[#said + 1] = msg
      end, function()
        silent(":" .. command, function()
          vim.cmd(command .. " " .. gone)
          vim.wait(1000, function()
            return #said > 0
          end, 5)
        end)
        eq(#said, 1, command .. ": one message")
        ok(tostring(said[1]):find("no such folder: " .. gone, 1, true), tostring(said[1]))
        eq(shown, 0, command .. ": no empty report")

        vim.cmd(command .. " " .. root)
        eq(shown, 1, command .. ": a folder that is there gives the report")
        eq(#said, 1, command .. ": and no message")
      end)
    end)
    vim.api.nvim_del_user_command(command)
  end

  -- "/" stays a folder: without its slash it would be an empty name
  local slash = require("lib.nvim.dev._repos").from_args("/")
  ok(tostring(slash):match("[/\\]$"), "the root folder: " .. tostring(slash))

  vim.fn.delete(root, "rf")
end
