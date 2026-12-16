if vim.g.loaded_ibudo_nvim then return end
vim.g.loaded_ibudo_nvim = 1
require("ibudo").setup()
