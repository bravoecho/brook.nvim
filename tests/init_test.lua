-- Run with:
--   nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/init_test.lua" -c "q"

local h = require('tests.harness')
local test = h.test
local eq = h.eq
local brook = require('brook')

--- Calls setup() and returns the last message it shows.
---
---@param cfg table
---@return string|nil message
local function setup_message(cfg)
  local message
  local notify = vim.notify
  vim.notify = function(msg) message = msg end
  local ok, err = pcall(brook.setup, cfg)
  vim.notify = notify
  if not ok then error(err, 0) end
  return message
end

--------------------------------------------------------------------------------
--- setup: validations ---------------------------------------------------------
--------------------------------------------------------------------------------

test('setup: invalid output_format', function()
  local got = setup_message({ output_format = 'x' })
  local want = "brook.nvim: invalid output_format 'x', expected 'one-line-per-match' or 'unique-lines'"
  eq(got, want)
end)

test('setup: invalid quoting_mode', function()
  local got = setup_message({ quoting_mode = 'x' })
  local want = "brook.nvim: invalid quoting_mode 'x', expected 'literal' or 'posix'"
  eq(got, want)
end)

--------------------------------------------------------------------------------
--- Summary --------------------------------------------------------------------
--------------------------------------------------------------------------------

h.summary()
