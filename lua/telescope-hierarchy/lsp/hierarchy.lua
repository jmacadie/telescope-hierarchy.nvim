local lsp_uri = require("telescope-hierarchy.uri")
local state = require("telescope-hierarchy.state")
local lsp_client = require("telescope-hierarchy.lsp.client")

local M = {}

--- https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#textDocument_prepareCallHierarchy
---@async
---@param position lsp.TextDocumentPositionParams: The location in the code to search from
---@param callback fun(items: lsp.CallHierarchyItem[])
---@param retried? boolean Whether the file has already been loaded and prepare retried once
local function prepare_call_hierarchy(position, callback, retried)
  -- We should not proceed with call hierarchy when if the LSP is in type hierarchy mode
  local mode = assert(state.mode())
  if not mode:is_call() then
    return
  end

  ---clangd will error if you try to call prepareCallHierarchy on a file that is not
  ---loaded in memory. So let's catch the error code and if it's the right one
  ---open the file in a background buffer, before trying again
  ---https://github.com/jmacadie/telescope-hierarchy.nvim/issues/9
  ---@param result lsp.CallHierarchyItem[]
  ---@param err? lsp.ResponseError
  local catch_clangd_non_added_error = function(result, err)
    if err then
      if err.code == -32602 and not retried then
        --load the file into a background buffer...
        if not lsp_uri.load_buf(position.textDocument.uri) then
          vim.notify("Could not load the file for call hierarchy", vim.log.levels.ERROR)
          callback({})
          return
        end
        --& go again
        prepare_call_hierarchy(position, callback, true)
      else
        -- For any other type of error (or a repeat InvalidParams after the
        -- file was loaded) warn & carry on with an empty list
        vim.notify(err.message, vim.log.levels.ERROR)
        callback({})
      end
      return
    end
    callback(result)
  end

  lsp_client.make_request("textDocument/prepareCallHierarchy", position, catch_clangd_non_added_error)
end

---Run the incoming / outgoing calls LSP call
---It takes two callbacks, as interaction with the LSP is in two parts:
---1) We call prepareCallHierarchy, which returns a list of CallHierarchyItems
---2) Then with each CallHierarchyItem, we can make the incomingCalls or outgoingCalls call
---The `each_cb` callback is run for each return of return of step 2. This is intended to be a processing step, such as adding the results to a table.
---The `final_cb` callback is called after all step 2's have returned. This is intened to hold refernce to the following code to be run once all the requests to the LSP have been fully resolved
--- https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#callHierarchy_incomingCalls
--- https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#callHierarchy_outgoingCalls
---@async
---@param position lsp.TextDocumentPositionParams: The location in the code to search from
---@param each_cb fun(calls: HierarchyIncomingCall[] | HierarchyOutgoingCall[]) Callback to be run on every return from incomingCalls / outgoingCalls
---@param final_cb fun() Callback to be run once all requests have resolved
function M.get_calls(position, each_cb, final_cb)
  ---Callback function to be called after the initial call to prepareCallHierarchy
  ---Takes the list of locations that were returned by the call to prepareCallHierarchy and on each of them
  ---makes the actual call to resolve either the incoming or outgoing calls
  ---@async
  ---@param items lsp.CallHierarchyItem[]
  local after_prep = function(items)
    local items_counter = #items
    -- If there are no items returned by prepareCallHierarchy then just run the closing
    -- callback & quit out
    if items_counter == 0 then
      final_cb()
      return
    end

    ---Callback to process the return from incomingCalls or outgoingCalls
    ---Takes a list of calls that are the incoming / outgoing for each CallHierarchyItem
    ---On each return it will call `each_cb` on the resulting list of locations
    ---On the return from the final CallHierarchyItem, we also call `final_cb`
    ---
    ---Since we moved `make_request` to bubble up the error we need to handle it in
    ---this callback. We warn of the error but carry on processing as there are other
    ---countdown mechanisms in the code that are relying on all these inner calls returning
    ---correctly. This may not be the correct behaviour but it is what I have gone with
    ---for now
    ---@param calls HierarchyIncomingCall[] | HierarchyOutgoingCall[]
    ---@param err? lsp.ResponseError
    local process_calls = function(calls, err)
      if err then
        vim.notify(err.message, vim.log.levels.ERROR)
      else
        each_cb(calls)
      end
      items_counter = items_counter - 1
      if items_counter == 0 then
        final_cb()
      end
    end

    local direction = assert(state.direction())
    local method = direction:is_incoming() and "callHierarchy/incomingCalls" or "callHierarchy/outgoingCalls"
    for _, item in ipairs(items) do
      lsp_client.make_request(method, { item = item }, process_calls)
    end
  end

  prepare_call_hierarchy(position, after_prep)
end

return M
