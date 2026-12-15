local lsp_uri = require("telescope-hierarchy.uri")
local lsp_client = require("telescope-hierarchy.lsp.client")
local compat = require("telescope-hierarchy.compat")

local M = {}

---Convert between LSP character offsets and Tree-sitter byte offsets.
---Neovim 0.11 added the encoding argument to these string helpers.
---@param text string
---@param character integer
---@param encoding string
---@return integer
function M.to_byte_col(text, character, encoding)
  if encoding == "utf-8" then
    return character
  end
  if compat.nvim_010 then
    return vim.str_byteindex(text, character, encoding == "utf-16") ---@diagnostic disable-line:param-type-mismatch
  end
  return vim.str_byteindex(text, encoding, character, false)
end

---@param bufnr integer
---@param row integer Zero-based row
---@param byte_col integer Zero-based byte column
---@param encoding string
---@return lsp.Position
function M.to_lsp_position(bufnr, row, byte_col, encoding)
  local text = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
  local character = byte_col
  if encoding ~= "utf-8" then
    if compat.nvim_010 then
      local utf32, utf16 = vim.str_utfindex(text, byte_col) ---@diagnostic disable-line:param-type-mismatch
      character = encoding == "utf-16" and utf16 or utf32
    else
      character = vim.str_utfindex(text, encoding, byte_col, false)
    end
  end
  return { line = row, character = character }
end

---@param bufnr integer
---@param range Range4 Zero-based Tree-sitter range, with byte columns
---@param encoding string
---@return lsp.Range
function M.to_lsp_range(bufnr, range, encoding)
  return {
    start = M.to_lsp_position(bufnr, range[1], range[2], encoding),
    ["end"] = M.to_lsp_position(bufnr, range[3], range[4], encoding),
  }
end

---Format an explicit buffer position for the selected LSP, without moving the cursor.
---@param bufnr integer
---@param row integer Zero-based row
---@param byte_col integer Zero-based byte column
---@return lsp.TextDocumentPositionParams
function M.make_params(bufnr, row, byte_col)
  local client = assert(lsp_client.get_state())
  return {
    textDocument = { uri = lsp_uri.from_buf(bufnr) },
    position = M.to_lsp_position(bufnr, row, byte_col, client.offset_encoding),
  }
end

return M
