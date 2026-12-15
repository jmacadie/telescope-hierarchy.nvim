---URI helpers: conversions between URIs, filenames and buffers, plus loading
---a URI into a background buffer. Works on Neovim 0.10 and later.
---Neovim 0.11 added the `vim.uri` table with `from_fname`, `to_buf` and so on.
---Neovim 0.10 has no `vim.uri` table, only the top-level `vim.uri_from_fname` style
---functions, which 0.11 keeps as deprecated aliases.
local vim_uri = vim.uri or {}

local M = {}

---@type fun(path: string): string
M.from_fname = vim_uri.from_fname or vim.uri_from_fname

---@type fun(uri: string): string
M.to_fname = vim_uri.to_fname or vim.uri_to_fname

---@type fun(bufnr: integer): string
M.from_buf = vim_uri.from_buf or vim.uri_from_bufnr

---@type fun(uri: string): integer
M.to_buf = vim_uri.to_buf or vim.uri_to_bufnr

---Load a file in a background buffer, so Tree-sitter can parse it, without
---changing the current buffer or cursor.
---@param uri string
---@return integer | nil bufnr
function M.load_buf(uri)
  local ok, bufnr = pcall(M.to_buf, uri)
  if not ok then
    return
  end
  if not vim.api.nvim_buf_is_loaded(bufnr) then
    local loaded = pcall(vim.fn.bufload, bufnr)
    if not loaded or not vim.api.nvim_buf_is_loaded(bufnr) then
      return
    end
  end
  return bufnr
end

return M
