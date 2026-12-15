local lsp_uri = require("telescope-hierarchy.uri")
local ts = require("telescope-hierarchy.treesitter")
local lsp_client = require("telescope-hierarchy.lsp.client")
local position = require("telescope-hierarchy.lsp.position")

local M = {}

---The LSP request used to find the callers of a function.
M.method = "textDocument/references"

---Resolve a reference's caller without changing the current buffer or cursor.
---Load referenced files in background buffers so Tree-sitter can parse them.
---@param location lsp.Location
---@param encoding string
---@return lsp.CallHierarchyItem | nil
local function find_containing_function(location, encoding)
  local bufnr = lsp_uri.load_buf(location.uri)
  if not bufnr then
    return
  end

  local start = location.range.start
  local text = vim.api.nvim_buf_get_lines(bufnr, start.line, start.line + 1, false)[1]
  if not text then
    return
  end
  local target = ts.containing_function(bufnr, start.line, position.to_byte_col(text, start.character, encoding))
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

---Preserve the existing display fallback for unresolved references.
---@param location lsp.Location
---@return lsp.CallHierarchyItem
local function hierarchy_item_from_location(location)
  local name = "reference"
  local bufnr = vim.fn.bufnr(lsp_uri.to_fname(location.uri))
  if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
    local line = location.range.start.line
    local text = vim.api.nvim_buf_get_lines(bufnr, line, line + 1, false)[1]
    if text then
      name = text:match("^%s*(.-)%s*$") or name
    end
  end
  return {
    name = name,
    uri = location.uri,
    kind = vim.lsp.protocol.SymbolKind.Function,
    range = location.range,
    selectionRange = location.range,
  }
end

---Group by URI and the containing function's name position.
---@param locations lsp.Location[]
---@param encoding string
---@return HierarchyIncomingCall[]
local function locations_to_calls(locations, encoding)
  ---@type table<string, HierarchyIncomingCall>
  local grouped = {}
  ---@type HierarchyIncomingCall[]
  local calls = {}

  for _, location in ipairs(locations) do
    local caller = find_containing_function(location, encoding)
    local unresolved = caller == nil
    caller = caller or hierarchy_item_from_location(location)
    local start = caller.selectionRange.start
    local key = string.format("%s#%d#%d", location.uri, start.line, start.character)
    local call = grouped[key]
    if not call then
      -- Unresolved call sites remain jump targets, but must not be searched as
      -- if they were function definitions.
      call = { from = caller, fromRanges = {}, _hierarchy_leaf = unresolved }
      grouped[key] = call
      table.insert(calls, call)
    end
    table.insert(call.fromRanges, location.range)
  end

  return calls
end

---Convert LSP references to a batch of incoming calls
---This is used as a fallback when the LSP doesn't support call hierarchy
--- https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#textDocument_references
---@async
---@param location lsp.TextDocumentPositionParams: The location in the code to search from
---@param add_calls_cb fun(calls: HierarchyIncomingCall[]) Callback to process the resolved incoming calls
---@param final_cb fun() Callback to be run once all references have been processed
function M.get_calls(location, add_calls_cb, final_cb)
  local client = assert(lsp_client.get_state())
  local encoding = client.offset_encoding
  local params = {
    textDocument = location.textDocument,
    position = location.position,
    context = {
      includeDeclaration = false, -- Exclude the definition itself
    },
  }

  ---@param locations lsp.Location[]
  ---@param err? lsp.ResponseError
  local process_references = function(locations, err)
    if err then
      vim.notify(err.message, vim.log.levels.ERROR)
      final_cb()
      return
    end

    local calls = locations_to_calls(locations, encoding)
    add_calls_cb(calls)
    final_cb()
  end

  lsp_client.make_request(M.method, params, process_references)
end

return M
