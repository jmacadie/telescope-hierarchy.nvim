local TreeSitter = {}

---@class ContainingFunction
---@field name string
---@field range Range4 Zero-based byte coordinates, end-exclusive
---@field selection_range Range4 The callable identifier range, in the same byte coordinates

---@param node TSNode
---@return boolean
local function is_function_node(node)
  local node_type = node:type()
  return node_type:find("function") ~= nil and node_type:find("call") == nil
end

---Navigate outwards to the nearest function definition, not a function call.
---Do not skip anonymous functions: references inside them must not be attributed
---to an enclosing named function.
---@param node TSNode | nil
---@return TSNode | nil
local function find_outer_function_node(node)
  while node do
    if is_function_node(node) then
      return node
    end
    node = node:parent()
  end
end

---Resolve a Lua function literal directly assigned to a variable or table field.
---Match the RHS position to the LHS; do not walk past anonymous callbacks.
---@param outer TSNode
---@return TSNode | nil name
---@return TSNode | nil definition
local function assigned_lua_function(outer)
  local expressions = outer:parent()
  local assignment = expressions and expressions:parent()
  if not expressions or expressions:type() ~= "expression_list" then
    return
  end
  if not assignment or assignment:type() ~= "assignment_statement" then
    return
  end
  local variables = assignment:named_child(0)
  if not variables or variables:type() ~= "variable_list" then
    return
  end
  local names = variables:field("name")
  for index, value in ipairs(expressions:field("value")) do
    if value == outer then
      local name = names[index]
      -- Dynamic keys cannot be used as a stable callable identifier.
      if name and (name:type() == "identifier" or name:type() == "dot_index_expression") then
        return name, assignment
      end
      return
    end
  end
end

---Parse a loaded buffer without changing buffers or cursors.
---@param bufnr integer
---@return string | nil lang
local function parse(bufnr)
  if not vim.api.nvim_buf_is_loaded(bufnr) then
    return
  end

  local filetype = vim.bo[bufnr].filetype
  if filetype == "" then
    filetype = vim.filetype.match({ buf = bufnr })
  end
  local lang = filetype and vim.treesitter.language.get_lang(filetype)
  local ok, parser = pcall(vim.treesitter.get_parser, bufnr, lang)
  if not ok or not parser then
    return
  end

  -- Background buffers may not have a highlighter to keep their parse up to date.
  local parsed = pcall(function()
    parser:parse()
  end)
  if not parsed then
    return
  end
  return lang
end

---Describe a function definition node by its callable identifier.
---@param bufnr integer
---@param lang string
---@param outer TSNode A function definition node
---@return ContainingFunction | nil
---@return TSNode | nil outer The function node, whose body holds the calls
local function describe_function(bufnr, lang, outer)
  local names = outer:field("name")
  local target = #names == 1 and names[1] or nil
  ---@type TSNode | nil
  local definition = outer
  if not target and lang == "lua" and outer:type() == "function_definition" then
    target, definition = assigned_lua_function(outer)
  end
  if not target or not definition then
    return
  end

  local selection = target
  -- Lua's qualified name starts at the table, but references must target the
  -- final field/method identifier. Keep the full name for display.
  if target:type() == "dot_index_expression" then
    selection = target:field("field")[1] or target
  elseif target:type() == "method_index_expression" then
    selection = target:field("method")[1] or target
  end
  return {
    name = vim.treesitter.get_node_text(target, bufnr),
    range = { definition:range() },
    selection_range = { selection:range() },
  },
    outer
end

---Find the nearest containing named function without changing buffers or cursors.
---Positions and returned ranges use Tree-sitter's zero-based byte coordinates.
---Returns nil if no named function or parser is available.
---@param bufnr integer
---@param row integer
---@param byte_col integer
---@return ContainingFunction | nil
function TreeSitter.containing_function(bufnr, row, byte_col)
  if bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  local lang = parse(bufnr)
  if not lang then
    return
  end

  local node = vim.treesitter.get_node({ bufnr = bufnr, pos = { row, byte_col }, lang = lang })
  local outer = find_outer_function_node(node)
  if not outer then
    return
  end
  return (describe_function(bufnr, lang, outer))
end

---@param range Range4
---@param row integer
---@param byte_col integer
---@return boolean
local function range_contains(range, row, byte_col)
  local after_start = row > range[1] or (row == range[1] and byte_col >= range[2])
  local before_end = row < range[3] or (row == range[3] and byte_col <= range[4])
  return after_start and before_end
end

---Find the function whose callable identifier is at the position. Unlike
---`containing_function`, a position inside the function body does not match.
---@param bufnr integer
---@param lang string
---@param row integer
---@param byte_col integer
---@return ContainingFunction | nil
---@return TSNode | nil outer
local function function_named_at(bufnr, lang, row, byte_col)
  local current = vim.treesitter.get_node({ bufnr = bufnr, pos = { row, byte_col }, lang = lang })
  while current do
    ---@type TSNode[]
    local candidates = {}
    if is_function_node(current) then
      candidates = { current }
    elseif lang == "lua" and current:type() == "assignment_statement" then
      -- The name of an assigned function is not inside the function node.
      for child in current:iter_children() do
        if child:type() == "expression_list" then
          for _, value in ipairs(child:field("value")) do
            if value:type() == "function_definition" then
              table.insert(candidates, value)
            end
          end
        end
      end
    end
    for _, candidate in ipairs(candidates) do
      local fn, outer = describe_function(bufnr, lang, candidate)
      if fn and range_contains(fn.selection_range, row, byte_col) then
        return fn, outer
      end
    end
    current = current:parent()
  end
end

---Find the named function whose callable identifier is at the position, without
---requiring the position to be inside its body. Returns nil if no parser is available
---or no function is named at the position.
---@param bufnr integer
---@param row integer
---@param byte_col integer
---@return ContainingFunction | nil
function TreeSitter.named_function(bufnr, row, byte_col)
  if bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  local lang = parse(bufnr)
  if not lang then
    return
  end
  return (function_named_at(bufnr, lang, row, byte_col))
end

---Narrow a callee expression to the identifier the language server can resolve,
---e.g. `foo` in `M.foo`, `obj:foo` or `a::foo`.
---@param node TSNode
---@return TSNode
local function callee_identifier(node)
  local fields = { "method", "field", "property", "attribute", "name", "function" }
  while node:named_child_count() > 0 do
    local next_node
    for _, field in ipairs(fields) do
      next_node = node:field(field)[1]
      if next_node then
        break
      end
    end
    node = next_node or node:named_child(node:named_child_count() - 1)
  end
  return node
end

---Indirect callees have no single identifier to resolve: `get_fn()` in
---`get_fn()(arg)` is itself a call, and `t[k]` in `t[k]()` is a dynamic key.
---The inner call is still visited on its own, so only the outer call is skipped.
---@param callee TSNode
---@return boolean
local function is_indirect_callee(callee)
  local callee_type = callee:type()
  return callee_type:find("call") ~= nil
    or callee_type == "bracket_index_expression"
    or callee_type == "subscript_expression"
end

---@class FunctionCall
---@field name string The callee as written at the call site
---@field range Range4 The callee identifier, in zero-based byte coordinates

---@class FunctionCalls: ContainingFunction
---@field calls FunctionCall[] Call sites in source order

---Find the calls made directly by the function whose name is at the position.
---Calls in nested functions belong to those functions, matching how incoming
---references are attributed by `containing_function`.
---Returns nil if no parser is available or no function is named at the position.
---@param bufnr integer
---@param row integer
---@param byte_col integer
---@return FunctionCalls | nil
function TreeSitter.function_calls(bufnr, row, byte_col)
  if bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  local lang = parse(bufnr)
  if not lang then
    return
  end
  local fn, outer = function_named_at(bufnr, lang, row, byte_col)
  if not fn or not outer then
    return
  end

  ---@type FunctionCall[]
  local calls = {}
  ---@param node TSNode
  local function visit(node)
    for child in node:iter_children() do
      if child:named() and not is_function_node(child) then
        if child:type():find("call") then
          local callee = child:field("name")[1] or child:field("function")[1] or child:named_child(0)
          if callee and not is_indirect_callee(callee) then
            table.insert(calls, {
              name = vim.treesitter.get_node_text(callee, bufnr),
              range = { callee_identifier(callee):range() },
            })
          end
        end
        visit(child)
      end
    end
  end
  visit(outer)

  ---@cast fn FunctionCalls
  fn.calls = calls
  return fn
end

return TreeSitter
