---Neovim version switches shared across the plugin. The plugin supports Neovim 0.10
---and 0.11+, which differ in a few `vim.str_*` and `vim.lsp.Client` signatures.
local M = {}

---True when running on Neovim 0.10, which uses the older call signatures.
---@type boolean
M.nvim_010 = vim.version().minor == 10

return M
