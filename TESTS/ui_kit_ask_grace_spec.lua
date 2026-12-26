-- TESTS/ui_kit_ask_grace_spec.lua -- a question of `kit.ask` takes no answer in its first moment: not from a
-- hotkey, <CR>, a key that moves the focus or a click on a button. <Esc>, q and <C-c> cancel at once.
-- `kit.confirm`, which the user asked for, answers from the start.
-- The keys and clicks are typed into an embedded Neovim from outside, as a UI sends them.

return function(H)
  local eq, ok = H.eq, H.ok
  local lib_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
  local chan = vim.fn.jobstart(
    { vim.v.progpath, "-n", "-i", "NONE", "-u", "NONE", "--embed", "--headless" },
    { rpc = true }
  )
  ok(chan > 0, "the child Neovim starts")
  local function lua(code, ...)
    return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
  end

  local passed, err = pcall(function()
    vim.rpcrequest(chan, "nvim_ui_attach", 80, 24, {})
    lua(
      [[local root = ...
        vim.opt.runtimepath:prepend(root)
        vim.o.mouse = "a"
        local confirm = require("lib.nvim.ui.kit.confirm")
        --- Ask through `how`; `busy` ms before it the editor takes nothing in.
        function _G.question(how, grace, busy)
          _G.answers = {}
          confirm.ASK_HOTKEY_GRACE_MS = grace
          vim.uv.sleep(busy)
          require("lib.nvim.ui.kit")[how]({
            question = "Delete?",
            choices = "&No\n&Yes",
            default = 1,
            on_answer = function(answer)
              table.insert(_G.answers, answer or "cancelled")
            end,
          })
        end
        --- The screen cell of the button "Yes", 0-based.
        function _G.yes_cell()
          local win = vim.api.nvim_get_current_win()
          for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
            local col = line:find("Yes", 1, true)
            if col then
              local pos = vim.fn.screenpos(win, i, col)
              return { pos.row - 1, pos.col - 1 }
            end
          end
        end]],
      lib_root
    )

    --- What the dialog answered so far; the typed keys are worked off first.
    local function answers()
      local quiet = vim.wait(5000, function()
        return lua("return vim.fn.getchar(1) == 0")
      end, 5)
      ok(quiet, "the keys are worked off")
      return table.concat(lua("return _G.answers"), ",")
    end
    local function type_keys(keys)
      vim.rpcrequest(chan, "nvim_input", keys)
    end
    local function click_yes()
      local cell = lua("return _G.yes_cell()")
      vim.rpcrequest(chan, "nvim_input_mouse", "left", "press", "", 0, cell[1], cell[2])
      vim.rpcrequest(chan, "nvim_input_mouse", "left", "release", "", 0, cell[1], cell[2])
    end
    local function cancel()
      lua([[require("lib.nvim.ui.kit.confirm").cancel()]])
      eq(lua([[return require("lib.nvim.ui.kit.confirm").is_open()]]), false, "fixture: closed")
    end

    local HOUR = 3600 * 1000 -- the first moment lasts for the whole case
    for _, keys in ipairs({
      "y",
      "Y",
      "n",
      "2",
      "<CR>",
      "l<CR>",
      "<Right><CR>",
      "<Tab><CR>",
      "h<CR>",
      "<Left><CR>",
      "<S-Tab><CR>",
    }) do
      lua("_G.question(...)", "ask", HOUR, 0)
      type_keys(keys)
      eq(answers(), "", keys .. " right after the question came up is no answer")
      cancel()
    end
    lua("_G.question(...)", "ask", HOUR, 0)
    click_yes()
    eq(answers(), "", "nor is a click on a button")
    cancel()

    -- the focus did not move either: a <CR> after the first moment still means the default
    lua("_G.question(...)", "ask", 400, 0)
    type_keys("l<Right><Tab>")
    eq(answers(), "", "fixture")
    vim.wait(700)
    type_keys("<CR>")
    eq(answers(), "No", "keys of the first moment moved nothing")

    -- the safe direction is open from the start
    for _, keys in ipairs({ "<Esc>", "q", "<C-c>" }) do
      lua("_G.question(...)", "ask", HOUR, 0)
      type_keys(keys)
      eq(answers(), "cancelled", keys .. " cancels at once")
    end

    -- after it everything answers
    for _, keys in ipairs({
      "y",
      "l<CR>",
      "<Right><CR>",
      "<Tab><CR>",
      "h<CR>",
      "<Left><CR>",
      "<S-Tab><CR>",
    }) do
      lua("_G.question(...)", "ask", 30, 0)
      vim.wait(80)
      type_keys(keys)
      eq(answers(), "Yes", keys .. " answers later")
    end
    lua("_G.question(...)", "ask", 30, 0)
    vim.wait(80)
    click_yes()
    eq(answers(), "Yes", "and so does a click")

    -- the moment begins when the question is shown, not when the editor last took something in
    lua("_G.question(...)", "ask", 3000, 3500)
    type_keys("l<CR>y")
    eq(answers(), "", "after a caller that kept the editor busy")
    cancel()

    -- a question the user asked for
    for _, keys in ipairs({ "y", "l<CR>" }) do
      lua("_G.question(...)", "confirm", HOUR, 0)
      type_keys(keys)
      eq(answers(), "Yes", keys .. " answers a confirm at once")
    end
    lua("_G.question(...)", "confirm", HOUR, 0)
    click_yes()
    eq(answers(), "Yes", "a click too")
  end)
  dofile(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/support/stop_child.lua")(chan)
  if not passed then
    error(err, 0)
  end
end
