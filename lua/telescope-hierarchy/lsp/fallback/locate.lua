local lsp_uri = require("telescope-hierarchy.uri")
local position = require("telescope-hierarchy.lsp.position")

local M = {}

---@alias FunctionLookup fun(bufnr: integer, row: integer, byte_col: integer): ContainingFunction | nil

---Resolve a location to the function that `lookup` finds at it, as a call hierarchy item.
---The file is loaded in a background buffer so Tree-sitter can parse it, without
---changing the current buffer or cursor.
---@param location lsp.Location
---@param encoding string
---@param lookup FunctionLookup
---@return lsp.CallHierarchyItem | nil
function M.function_item(location, encoding, lookup)
  local bufnr = lsp_uri.load_buf(location.uri)
  if not bufnr then
    return
  end

  local start = location.range.start
  local text = vim.api.nvim_buf_get_lines(bufnr, start.line, start.line + 1, false)[1]
  if not text then
    return
  end
  local target = lookup(bufnr, start.line, position.to_byte_col(text, start.character, encoding))
  if not target then
    return
  end

  return {
    name = target.name,
    uri = location.uri,
    kind = vim.lsp.protocol.SymbolKind.Function,
    range = position.to_lsp_range(bufnr, target.range, encoding),
    selectionRange = position.to_lsp_range(bufnr, target.selection_range, encoding),
  }
end

return M
