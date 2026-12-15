local lsp_uri = require("telescope-hierarchy.uri")
local test = require("mini.test")
local eq = test.expect.equality
local lsp = require("telescope-hierarchy.lsp")
local state = require("telescope-hierarchy.state")
local direction = require("telescope-hierarchy.enums.direction")
local mode = require("telescope-hierarchy.enums.mode")

local saved_state, original_notify, original_load_buf, requests, notifications
local position = { textDocument = { uri = "file:///example.lua" }, position = { line = 0, character = 0 } }
local function respond(index, err, result)
  local responded = false
  vim.schedule(function()
    requests[index].callback(err, result)
    responded = true
  end)
  eq(
    vim.wait(1000, function()
      return responded
    end),
    true
  )
end
local T = test.new_set({
  hooks = {
    pre_case = function()
      saved_state = THGlobalState
      THGlobalState = {}
      requests, notifications = {}, {}
      original_notify = vim.notify
      original_load_buf = lsp_uri.load_buf
      vim.notify = function(message)
        table.insert(notifications, message)
      end
      local client = { offset_encoding = "utf-16" }
      local function request(method, params, callback, bufnr)
        table.insert(requests, { method = method, params = params, callback = callback, bufnr = bufnr })
        return true, #requests
      end
      if vim.version().minor == 10 then
        client.request = request
      else
        client.request = function(_, ...)
          return request(...)
        end
      end
      lsp.init(client, 17, mode.CALL, direction.INCOMING)
    end,
    post_case = function()
      vim.notify = original_notify
      lsp_uri.load_buf = original_load_buf
      THGlobalState = saved_state
    end,
  },
})

for _, tree_direction in ipairs({ direction.INCOMING, direction.OUTGOING }) do
  T["waits for every " .. tree_direction.val .. " response before completing"] = function()
    state.set("direction", tree_direction)
    local batches, finished = {}, 0
    lsp.get_calls(position, function(calls)
      table.insert(batches, calls)
    end, function()
      finished = finished + 1
    end)
    eq(requests[1].method, "textDocument/prepareCallHierarchy")
    eq(requests[1].params, position)
    eq(requests[1].bufnr, 17)
    requests[1].callback(nil, { { name = "one" }, { name = "two" } })
    eq(#requests, 3)
    local method = tree_direction:is_incoming() and "callHierarchy/incomingCalls" or "callHierarchy/outgoingCalls"
    eq(requests[2].method, method)
    eq(requests[2].params, { item = { name = "one" } })
    requests[3].callback(nil, { "second" })
    eq(finished, 0)
    requests[2].callback(nil, { "first" })
    eq(batches, { { "second" }, { "first" } })
    eq(finished, 1)
  end
end

T["completes once when preparation returns nil"] = function()
  local finished = 0
  lsp.get_calls(position, function()
    error("No call batch expected")
  end, function()
    finished = finished + 1
  end)
  respond(1, nil, nil)
  eq(finished, 1)
  eq(#requests, 1)
end

T["reports preparation errors and still completes"] = function()
  local finished = 0
  lsp.get_calls(position, function() end, function()
    finished = finished + 1
  end)
  respond(1, { code = -32603, message = "failed" }, nil)
  eq(notifications, { "failed" })
  eq(finished, 1)
end

T["reports a call error without preventing the other responses from completing"] = function()
  local batches, finished = 0, 0
  lsp.get_calls(position, function()
    batches = batches + 1
  end, function()
    finished = finished + 1
  end)
  requests[1].callback(nil, { {}, {} })
  requests[2].callback({ message = "failed" }, nil)
  eq(finished, 0)
  requests[3].callback(nil, nil)
  eq(batches, 1)
  eq(finished, 1)
  eq(notifications, { "failed" })
end

for _, response in ipairs({ { name = "nil" }, { name = "empty", result = {} } }) do
  T["delivers one empty reference batch before completing for a " .. response.name .. " response"] = function()
    state.set("using_fallback", true)
    local events = {}
    lsp.get_calls(position, function(calls)
      eq(calls, {})
      table.insert(events, "batch")
    end, function()
      table.insert(events, "final")
    end)
    eq(#requests, 1)
    eq(requests[1].method, "textDocument/references")
    eq(requests[1].params, {
      textDocument = position.textDocument,
      position = position.position,
      context = { includeDeclaration = false },
    })
    eq(requests[1].bufnr, 17)
    eq(events, {})
    respond(1, nil, response.result)
    eq(events, { "batch", "final" })
    eq(notifications, {})
  end
end

T["reports reference errors, skips the batch callback and completes once"] = function()
  state.set("using_fallback", true)
  local finished = 0
  lsp.get_calls(position, function()
    error("No call batch expected on error")
  end, function()
    eq(notifications, { "failed" })
    finished = finished + 1
  end)
  eq(finished, 0)
  respond(1, { code = -32603, message = "failed" }, nil)
  eq(finished, 1)
  eq(#requests, 1)
end

T["completes once when preparation returns an empty list"] = function()
  local finished = 0
  lsp.get_calls(position, function()
    error("No call batch expected")
  end, function()
    finished = finished + 1
  end)
  eq(finished, 0)
  respond(1, nil, {})
  eq(finished, 1)
  eq(#requests, 1)
  eq(notifications, {})
end

for _, tree_direction in ipairs({ direction.INCOMING, direction.OUTGOING }) do
  for _, response in ipairs({
    { name = "nil" },
    { name = "empty", result = {} },
    { name = "error", err = { code = -32603, message = "failed" } },
  }) do
    T["completes asynchronous " .. tree_direction.val .. " " .. response.name .. " responses exactly once"] = function()
      state.set("direction", tree_direction)
      local batches, finished, responded = 0, 0, false
      lsp.get_calls(position, function(calls)
        eq(calls, {})
        batches = batches + 1
      end, function()
        finished = finished + 1
      end)
      requests[1].callback(nil, { { name = "one" }, { name = "two" }, { name = "three" } })
      eq(#requests, 4)
      eq(finished, 0)
      vim.schedule(function()
        -- Finish out of order; empty/error batches must still count down.
        requests[4].callback(response.err, response.result)
        eq(finished, 0)
        requests[2].callback(response.err, response.result)
        eq(finished, 0)
        requests[3].callback(response.err, response.result)
        responded = true
      end)
      eq(
        vim.wait(1000, function()
          return responded
        end),
        true
      )
      eq(finished, 1)
      eq(batches, response.err and 0 or 3)
      eq(notifications, response.err and { "failed", "failed", "failed" } or {})
      eq(#requests, 4)
    end
  end
end

T["delivers one empty definition batch without requests when no function is named at the position"] = function()
  state.set("using_fallback", true)
  state.set("direction", direction.OUTGOING)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. ".lua")
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "local function caller()", "  work()", "end" })
  vim.api.nvim_set_option_value("filetype", "lua", { buf = bufnr })
  local events = {}
  -- A position in the body, not on the function name, must not search the body.
  local body = { textDocument = { uri = lsp_uri.from_buf(bufnr) }, position = { line = 1, character = 2 } }
  lsp.get_calls(body, function(calls)
    eq(calls, {})
    table.insert(events, "batch")
  end, function()
    table.insert(events, "final")
  end)
  eq(events, { "batch", "final" })
  eq(requests, {})
  vim.api.nvim_buf_delete(bufnr, { force = true })
end

T["reports definition errors, keeps the callee as a leaf and completes once after out-of-order responses"] = function()
  state.set("using_fallback", true)
  state.set("direction", direction.OUTGOING)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. ".lua")
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "local function caller()", "  one()", "  two()", "end" })
  vim.api.nvim_set_option_value("filetype", "lua", { buf = bufnr })
  local uri = lsp_uri.from_buf(bufnr)
  local batches, finished = {}, 0
  lsp.get_calls({ textDocument = { uri = uri }, position = { line = 0, character = 15 } }, function(calls)
    table.insert(batches, calls)
  end, function()
    finished = finished + 1
  end)
  eq(#requests, 2)
  eq(requests[1].method, "textDocument/definition")
  eq(requests[1].bufnr, 17)
  respond(2, nil, nil)
  eq(finished, 0)
  respond(1, { code = -32603, message = "failed" }, nil)
  eq(finished, 1)
  eq(notifications, { "failed" })
  eq(#batches, 1)
  local names = {}
  for _, call in ipairs(batches[1]) do
    eq(call._hierarchy_leaf, true)
    eq(call.to.uri, uri)
    eq(#call.fromRanges, 1)
    table.insert(names, call.to.name)
  end
  eq(names, { "one", "two" })
  vim.api.nvim_buf_delete(bufnr, { force = true })
end

T["retries prepareCallHierarchy once the clangd file is loaded into a buffer"] = function()
  state.set("direction", direction.INCOMING)
  local path = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "local function f() end" }, path)
  local uri = lsp_uri.from_fname(path)
  lsp.get_calls(
    { textDocument = { uri = uri }, position = { line = 0, character = 0 } },
    function() end,
    function() end
  )
  respond(1, { code = -32602, message = "not added" }, nil)
  eq(#requests, 2)
  eq(requests[2].method, "textDocument/prepareCallHierarchy")
  eq(vim.api.nvim_buf_is_loaded(vim.fn.bufnr(path)), true)
  vim.api.nvim_buf_delete(vim.fn.bufnr(path), { force = true })
  vim.fn.delete(path)
end

T["stops with an empty result and a notification when clangd's file cannot be loaded"] = function()
  state.set("direction", direction.INCOMING)
  local batches = {}
  lsp_uri.load_buf = function()
    return nil
  end
  local finished = 0
  lsp.get_calls(
    { textDocument = { uri = "file:///unloadable.lua" }, position = { line = 0, character = 0 } },
    function(calls)
      table.insert(batches, calls)
    end,
    function()
      finished = finished + 1
    end
  )
  respond(1, { code = -32602, message = "not added" }, nil)
  eq(#requests, 1)
  eq(batches, {})
  eq(finished, 1)
  eq(#notifications, 1)
end

T["stops after one retry when clangd repeats InvalidParams for a loaded file"] = function()
  state.set("direction", direction.INCOMING)
  local path = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "local function f() end" }, path)
  local batches, finished = {}, 0
  lsp.get_calls(
    { textDocument = { uri = lsp_uri.from_fname(path) }, position = { line = 0, character = 0 } },
    function(calls)
      table.insert(batches, calls)
    end,
    function()
      finished = finished + 1
    end
  )
  respond(1, { code = -32602, message = "not added" }, nil)
  eq(#requests, 2)
  respond(2, { code = -32602, message = "still invalid" }, nil)
  eq(#requests, 2)
  eq(batches, {})
  eq(finished, 1)
  eq(#notifications, 1)
  eq(notifications[1], "still invalid")
  vim.api.nvim_buf_delete(vim.fn.bufnr(path), { force = true })
  vim.fn.delete(path)
end

return T
