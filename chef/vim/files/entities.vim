" Editing helpers for the src/entities/* files. The arrow keys in dap.vim call the entity_* functions at the bottom.

lua << EOF
-- Find the number under the cursor, or the next one along, skipping digits that are part of a name like mat3, light0 or 0xCD.
local function number_at_cursor(line, col)
  local from = 1
  while true do
    local first, last = line:find("%-?%d+%.?%d*", from)
    if not first then return nil end

    local before, after = line:sub(first - 1, first - 1), line:sub(last + 1, last + 1)
    local is_in_name = before:match("[%w_]") or (after:match("[%w_]") and after ~= "f") -- But allow the f in 1.5f.
    if not is_in_name and last >= col + 1 then return first, last end
    from = last + 1
  end
end

-- Return the value of the digit under the cursor to step by, e.g. 0.01 on the hundredths digit.
local function step_size_at_cursor(line, col)
  local first, last = number_at_cursor(line, col)
  if not first then return 0.1 end -- Not on a number, so default to 0.1.

  local text, within = line:sub(first, last), col + 2 - first
  local point = text:find("%.")
  if point and within > point then return 10 ^ -(within - point) end
  return 1
end

-- Return the name of the .field = number the cursor is on, e.g. "tx", or nil if it isn't on one.
local function field_at_cursor(line, col)
  local from = 1
  while true do
    local first, last, field = line:find("%.([%w_]+)%s*=%s*%-?%d+%.?%d*", from)
    if not first then return nil end
    if col + 1 >= first and col + 1 <= last then return field end
    from = last + 1
  end
end

-- Add delta to the .field = number on this line, if it has one, keeping enough decimals for delta, e.g. 3.0 plus 0.01 is 3.01.
local function step_field(line, field, delta)
  return (line:gsub("(%." .. field .. "%s*=%s*)(%-?%d+%.?%d*)", function(prefix, value)
    local decimals = math.max(#(value:match("%.(%d*)") or ""), math.floor(0.5 - math.log(math.abs(delta), 10)))
    return prefix .. string.format("%." .. decimals .. "f", tonumber(value) + delta)
  end, 1))
end

-- Change the number under the cursor by the value of the digit the cursor is on, e.g. by 0.1 on the tenths digit.
local function step_number_at_cursor(direction)
  local line = vim.api.nvim_get_current_line()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0)) -- col is 0 based
  local first, last = number_at_cursor(line, col)
  if not first then return false end

  local text = line:sub(first, last)
  local point = text:find("%.")
  local decimals = point and (#text - point) or 0
  local within = col + 2 - first -- Which character of the number the cursor is on, from 1.
  local step = step_size_at_cursor(line, col)

  local formatted = string.format("%." .. decimals .. "f", tonumber(text) + direction * step)
  vim.api.nvim_set_current_line(line:sub(1, first - 1) .. formatted .. line:sub(last + 1))

  -- In visual mode, also step the same field on the other selected lines, e.g. every .tx, if the cursor is on a field.
  local field = field_at_cursor(line, col)
  for i = math.min(vim.fn.line("v"), row), math.max(vim.fn.line("v"), row) do
    if field and i ~= row then vim.fn.setline(i, step_field(vim.fn.getline(i), field, direction * step)) end
  end

  -- Keep the cursor on the same digit so that pressing again steps by the same amount.
  local moved = point and (first - 1) + formatted:find("%.") + (within - point) or first - 1 + within
  vim.api.nvim_win_set_cursor(0, {row, math.max(0, math.min(moved - 1, #vim.api.nvim_get_current_line() - 1))})
  return true
end

-- Add delta to a field of the mat3(...) on this line, e.g. .sx, and add the field if it isn't written yet.
local function add_to_mat3_field(line, field, delta, decimals)
  local pattern = "(%." .. field .. "%s*=%s*)(%-?%d+%.?%d*)(f?)"
  local prefix, value, suffix = line:match(pattern)
  if not value then -- The field isn't written, so it's zero and we append it.
    if delta == 0 then return line end
    return line:gsub("(mat3%b())", function(call)
      local written = string.format("%." .. decimals .. "f", delta):gsub("(%..-)0+$", "%1"):gsub("%.$", ".0")
      return call:sub(1, -2) .. string.format(", .%s = %sf", field, written) .. ")"
    end, 1)
  end
  local places = math.max(decimals, #(value:match("%.(%d*)") or ""))
  local formatted = string.format("%." .. places .. "f", tonumber(value) + delta)
  formatted = formatted:gsub("(%..-)0+$", "%1"):gsub("%.$", ".0") -- Drop trailing zeros, e.g. 0.30 becomes 0.3.
  return line:gsub(pattern, prefix .. formatted .. suffix, 1)
end

-- Resize the mat3(...) on this line along the axis under the cursor, keeping one edge where it is, or on every selected line in visual mode.
local function resize_mat3_at_cursor(direction)
  local line = vim.api.nvim_get_current_line()
  if not line:find("mat3%(") then return false end

  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local field = field_at_cursor(line, col)
  if field ~= "sx" and field ~= "sy" and field ~= "ty" then field = "tx" end -- e.g. .r, which resizing doesn't change.
  local axis = field:sub(2, 2)                        -- "x" or "y"
  local towards = field:sub(1, 1) == "s" and -1 or 1  -- On .sx/.sy keep the right/top edge still, and on .tx/.ty the left/bottom edge.
  local step = step_size_at_cursor(line, col) * direction
  local decimals = math.max(0, math.ceil(-math.log(math.abs(step) / 2, 10))) -- Enough for half a step, since the centre moves by half.

  for i = math.min(vim.fn.line("v"), row), math.max(vim.fn.line("v"), row) do
    local other = vim.fn.getline(i)
    if other:find("mat3%(") then vim.fn.setline(i, (add_to_mat3_field(add_to_mat3_field(other, "s" .. axis, step, decimals), "t" .. axis, step / 2 * towards, decimals))) end
  end
  return true
end

-- Make the change [count] times and then rebuild the game, unless there was nothing to change, e.g. no number under the cursor.
local repeated_change, repeated_count
local function change_and_build()
  for _ = 1, repeated_count do
    if not repeated_change() then return end
  end
  _G.build_project("minimal.")
  vim.b.entity_change = vim.fn.changenr() -- So that u in visual mode undoes it, see below.
end

-- Run the change through g@ in normal mode so that . repeats it, e.g. 10<Up> then . adds another 10.
_G.entity_repeat_change = function() repeated_count = vim.v.count1 change_and_build() end -- The count changes with e.g. 3.
local function repeatable(change)
  return function()
    repeated_change, repeated_count = change, vim.v.count1
    if vim.fn.mode() ~= "n" then return change_and_build() end -- Visual mode keeps the selection, and its . is mapped below.
    vim.o.operatorfunc = "v:lua.entity_repeat_change"
    vim.api.nvim_feedkeys(repeated_count .. "g@l", "n", false)
  end
end

_G.entity_increment_number = repeatable(function() return step_number_at_cursor(1) end)
_G.entity_decrement_number = repeatable(function() return step_number_at_cursor(-1) end)
_G.entity_grow = repeatable(function() return resize_mat3_at_cursor(1) end)
_G.entity_shrink = repeatable(function() return resize_mat3_at_cursor(-1) end)

-- Repeat the last action on the selection with . in visual mode, since Vim's . only works in normal mode, e.g. V, 10<Up>, then . adds another 10.
vim.keymap.set("x", ".", function()
  if vim.fn.changenr() ~= vim.b.entity_change then return end -- Only after the arrow keys, see below.
  if vim.v.count > 0 then repeated_count = vim.v.count end
  change_and_build()
end)

-- Undo with u and redo with <C-r> in visual mode if the last change was from the arrow keys, rather than lowercasing the selection, and rebuild.
for key, command in pairs({u = "undo", ["<C-r>"] = "redo"}) do
  vim.keymap.set("x", key, function()
    if vim.fn.changenr() ~= vim.b.entity_change then return vim.api.nvim_feedkeys(vim.keycode(key), "n", false) end
    local cursor = vim.api.nvim_win_get_cursor(0) -- Undo moves the cursor, which would change the selection.
    for _ = 1, vim.v.count1 do vim.cmd(command) end
    pcall(vim.api.nvim_win_set_cursor, 0, cursor)
    _G.build_project("minimal.")
    vim.b.entity_change = vim.fn.changenr() -- So that pressing u or <C-r> again carries on.
  end)
end

-- Write the selected_location.txt which the game uses to move the camera to the selected entity.
vim.keymap.set("n", "<leader>e", function()
  local view = vim.fn.winsaveview()
  local found = vim.fn.search("entity_create(", "bcW") > 0
  if found then vim.cmd("keepjumps normal! f(%") end
  local location = vim.fn.expand("%:.") .. ":" .. vim.fn.line(".")
  vim.fn.winrestview(view)
  if not found then return end

  vim.fn.writefile({location}, "build/debug/selected_location.txt.tmp")
  vim.fn.rename("build/debug/selected_location.txt.tmp", "build/debug/selected_location.txt")
end)
EOF
