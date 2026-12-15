local lsp_uri = require("telescope-hierarchy.uri")
local ts = require("telescope-hierarchy.treesitter")
local lsp_client = require("telescope-hierarchy.lsp.client")
local position = require("telescope-hierarchy.lsp.position")

local M = {}

---The LSP request used to find the functions called by a function.
M.method = "textDocument/definition"

---Normalise a definition response to its first target location.
---@param result lsp.Location | lsp.LocationLink | (lsp.Location | lsp.LocationLink)[] | nil
---@return lsp.Location | nil
local function first_definition(result)
  if not result then
    return
  end
  local first = (result.uri or result.targetUri) and result or result[1]
  if not first then
    return
  end
  if first.targetUri then
    return { uri = first.targetUri, range = first.targetSelectionRange or first.targetRange }
  end
  ---@cast first lsp.Location
  return first
end

---Resolve a definition location to the function it names.
---@param location lsp.Location
---@param encoding string
---@return lsp.CallHierarchyItem | nil
local function find_named_function(location, encoding)
  local bufnr = lsp_uri.load_buf(location.uri)
  if not bufnr then
    return
  end
  local start = location.range.start
  local text = vim.api.nvim_buf_get_lines(bufnr, start.line, start.line + 1, false)[1]
  if not text then
    return
  end
  local target = ts.named_function(bufnr, start.line, position.to_byte_col(text, start.character, encoding))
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

---@class ResolvedCallSite
---@field name string The callee as written at the call site
---@field range lsp.Range The callee identifier at the call site
---@field definition lsp.Location | nil

---Group call sites by the function they resolve to.
---@param uri string The caller's URI
---@param sites ResolvedCallSite[]
---@param encoding string
---@return HierarchyOutgoingCall[]
local function call_sites_to_calls(uri, sites, encoding)
  ---@type table<string, HierarchyOutgoingCall>
  local grouped = {}
  ---@type HierarchyOutgoingCall[]
  local calls = {}

  for _, site in ipairs(sites) do
    local callee = site.definition and find_named_function(site.definition, encoding)
    local unresolved = callee == nil
    local key
    if callee then
      local start = callee.selectionRange.start
      key = string.format("%s#%d#%d", callee.uri, start.line, start.character)
    else
      -- Unresolved callees remain jump targets, at their definition if the
      -- server found one, but must not be searched as if they were functions.
      local location = site.definition or { uri = uri, range = site.range }
      local start = location.range.start
      key = site.definition and string.format("%s#%d#%d", location.uri, start.line, start.character)
        or ("unresolved#" .. site.name)
      callee = {
        name = site.name,
        uri = location.uri,
        kind = vim.lsp.protocol.SymbolKind.Function,
        range = location.range,
        selectionRange = location.range,
      }
    end
    local call = grouped[key]
    if not call then
      call = { to = callee, fromRanges = {}, _hierarchy_leaf = unresolved }
      grouped[key] = call
      table.insert(calls, call)
    end
    table.insert(call.fromRanges, site.range)
  end

  return calls
end

---Convert the calls in a function body to a batch of outgoing calls, by
---resolving each callee's definition.
---This is used as a fallback when the LSP doesn't support call hierarchy
--- https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#textDocument_definition
---@async
---@param location lsp.TextDocumentPositionParams: The function name to search from
---@param add_calls_cb fun(calls: HierarchyOutgoingCall[]) Callback to process the resolved outgoing calls
---@param final_cb fun() Callback to be run once all definitions have been processed
function M.get_calls(location, add_calls_cb, final_cb)
  local client = assert(lsp_client.get_state())
  local encoding = client.offset_encoding
  local uri = location.textDocument.uri
  local bufnr = lsp_uri.load_buf(uri)
  local start = location.position
  local text = bufnr and vim.api.nvim_buf_get_lines(bufnr, start.line, start.line + 1, false)[1]
  local fn = bufnr
    and text
    and ts.function_calls(bufnr, start.line, position.to_byte_col(text, start.character, encoding))
  if not bufnr or not fn or #fn.calls == 0 then
    add_calls_cb({})
    final_cb()
    return
  end

  ---@type ResolvedCallSite[]
  local sites = {}
  local remaining = #fn.calls
  for index, call in ipairs(fn.calls) do
    local range = position.to_lsp_range(bufnr, call.range, encoding)
    sites[index] = { name = call.name, range = range }

    ---@param result lsp.Location | lsp.LocationLink | (lsp.Location | lsp.LocationLink)[] | nil
    ---@param err? lsp.ResponseError
    local process_definition = function(result, err)
      if err then
        vim.notify(err.message, vim.log.levels.ERROR)
      else
        sites[index].definition = first_definition(result)
      end
      remaining = remaining - 1
      if remaining == 0 then
        add_calls_cb(call_sites_to_calls(uri, sites, encoding))
        final_cb()
      end
    end

    lsp_client.make_request(M.method, { textDocument = { uri = uri }, position = range.start }, process_definition)
  end
end

return M
