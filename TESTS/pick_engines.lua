-- TESTS/pick_engines.lua -- the foreign plugins of the pick_engine_real_*_spec.lua files: which commit of each the CI
-- checks out below .deps/, and where a checkout is looked for. The one place that names the commits: .github/workflows/ci.yml has
-- the same ones, and under CI the spec fails when a checkout is missing or is another commit.
--
-- Raising one: put the new commit here and in ci.yml, and run the spec against that checkout.

local M = {}

---`owner/name` on GitHub and the commit, by the name of the folder.
---@type table<string, { repo: string, commit: string }>
M.PLUGINS = {
  ["plenary.nvim"] = {
    repo = "nvim-lua/plenary.nvim",
    commit = "b9fd5226c2f76c951fc8ed5923d85e4de065e509",
  },
  ["telescope.nvim"] = {
    repo = "nvim-telescope/telescope.nvim",
    commit = "5255aa27c422de944791318024167ad5d40aad20",
  },
  ["fzf-lua"] = {
    repo = "ibhagwan/fzf-lua",
    commit = "029a162a6671fdd453001fc1bca047ee3ecd5481",
  },
  ["snacks.nvim"] = {
    repo = "folke/snacks.nvim",
    commit = "a049339328e2599ad6e85a69fa034ac501e921b2",
  },
}

---Whether a plugin that is not there is a failure, elsewhere a skipped case. Only the workflow of lib.nvim asks for that
---(LIB_PICK_ENGINES_REQUIRED): other repositories run this suite on their CI without the engines (testing.nvim,
---lib-suite.yml).
---@return boolean
function M.is_ci()
  local wanted = vim.env.LIB_PICK_ENGINES_REQUIRED
  return wanted ~= nil and wanted ~= "" and wanted ~= "0"
end

---The checkout of `name`: in $LIB_PICK_ENGINES_DIR, .deps/, beside the checkout of lib.nvim, in lazy.nvim's folder.
---@param root string  the checkout of lib.nvim
---@param name string
---@return string|nil
function M.find(root, name)
  root = root:gsub("/$", "")
  local dirs = { root .. "/.deps", vim.fs.dirname(root) }
  if (vim.env.LIB_PICK_ENGINES_DIR or "") ~= "" then
    table.insert(dirs, 1, vim.env.LIB_PICK_ENGINES_DIR)
  end
  dirs[#dirs + 1] = vim.fn.stdpath("data") .. "/lazy"
  dirs[#dirs + 1] = vim.fs.normalize("~/.local/share/nvim/lazy")
  for _, dir in ipairs(dirs) do
    if vim.fn.isdirectory(dir .. "/" .. name .. "/lua") == 1 then
      return dir .. "/" .. name
    end
  end
  return nil
end

---Why the checkout in `dir` is not the commit named above, nil when it is. For a CI checkout, whose HEAD is the
---commit itself.
---@param dir string
---@param name string
---@return string|nil reason
function M.other_commit(dir, name)
  local file = io.open(dir .. "/.git/HEAD", "r")
  local head = file and file:read("*l") or "no git checkout"
  if file then
    file:close()
  end
  local want = M.PLUGINS[name].commit
  return head ~= want and ("%s is at %s, not at %s"):format(name, head, want) or nil
end

return M
