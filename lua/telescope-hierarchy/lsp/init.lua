local state = require("telescope-hierarchy.state")
local hierarchy = require("telescope-hierarchy.lsp.hierarchy")
local position = require("telescope-hierarchy.lsp.position")
local fallback = require("telescope-hierarchy.lsp.fallback")

---Plugin-owned call metadata. Native LSP calls omit this field.
---@class HierarchyCallMetadata
---@field _hierarchy_leaf? boolean Whether the call is an unresolved reference that must not be searched

---@class HierarchyIncomingCall: lsp.CallHierarchyIncomingCall, HierarchyCallMetadata
---@class HierarchyOutgoingCall: lsp.CallHierarchyOutgoingCall, HierarchyCallMetadata

local lsp = {}
lsp.__index = lsp

---Create a new LSP instance, which will cache all the info to make repeated
---requests to the LSP client
---@param client vim.lsp.Client
---@param bufnr integer
---@param mode Mode
---@param direction Direction
---@param using_fallback? boolean Whether we're using the reference fallback
function lsp.init(client, bufnr, mode, direction, using_fallback)
  state.set("lsp", {
    client = client,
    bufnr = bufnr,
  })
  state.set("mode", mode)
  state.set("direction", direction)
  state.set("using_fallback", using_fallback or false)
end

lsp.make_position = position.make_params
lsp.fallback_method = fallback.method
lsp.fallback_can_switch = fallback.can_switch

---Retrieve incoming / outgoing calls using the selected backend.
---@async
---@param location lsp.TextDocumentPositionParams: The location in the code to search from
---@param each_cb fun(calls: HierarchyIncomingCall[] | HierarchyOutgoingCall[]) Callback to process each successful batch
---@param final_cb fun() Callback to be run once all requests have resolved
function lsp.get_calls(location, each_cb, final_cb)
  if state.get("using_fallback") then
    fallback.get_calls(location, each_cb, final_cb)
  else
    hierarchy.get_calls(location, each_cb, final_cb)
  end
end

return lsp
