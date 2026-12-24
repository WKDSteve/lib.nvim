-- TESTS/sheets/minit.lua -- the init of the child editor of the test sheets (not of the specs: those run in
-- TESTS/run.lua). This checkout is on the runtimepath.

vim.opt.rtp:prepend(vim.fn.getcwd())
vim.o.swapfile = false
vim.opt.shortmess:append("I")
