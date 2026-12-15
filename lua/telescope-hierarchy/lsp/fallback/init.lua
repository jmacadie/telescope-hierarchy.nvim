local state = require("telescope-hierarchy.state")
local references = require("telescope-hierarchy.lsp.fallback.references")
local definitions = require("telescope-hierarchy.lsp.fallback.definitions")
local lsp_client = require("telescope-hierarchy.lsp.client")
local compat = require("telescope-hierarchy.compat")

local M = {}

---The LSP method backing the reference fallback in each direction.
---@param direction Direction
---@return string
function M.method(direction)
  return direction:is_incoming() and references.method or definitions.method
end

---Can the selected client provide the fallback in the other direction?
---@return boolean
function M.can_switch()
  local client, bufnr = assert(lsp_client.get_state())
  local direction = assert(state.direction()):switch()
  local method = M.method(direction)
  if compat.nvim_010 then
    return client.supports_method(method, { bufnr = bufnr }) ---@diagnostic disable-line:param-type-mismatch
  end
  return client:supports_method(method, bufnr)
end

---Retrieve incoming / outgoing calls using the fallback for the current direction.
---The references fallback provides incoming calls; the definitions fallback provides outgoing.
---@async
---@param position lsp.TextDocumentPositionParams: The location in the code to search from
---@param each_cb fun(calls: HierarchyIncomingCall[] | HierarchyOutgoingCall[]) Callback to process each successful batch
---@param final_cb fun() Callback to be run once all requests have resolved
function M.get_calls(position, each_cb, final_cb)
  local direction = assert(state.direction())
  if direction:is_incoming() then
    references.get_calls(position, each_cb, final_cb)
  else
    definitions.get_calls(position, each_cb, final_cb)
  end
end

return M
