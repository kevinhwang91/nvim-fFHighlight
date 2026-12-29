-- Run from the repository root with nvim -u NONE -i NONE -n --headless -l tests/highlight.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd())
local api = vim.api
local plugin = require('fFHighlight')
assert(not pcall(plugin.setup, {number_hint_threshold = 2.5}))
plugin.setup()
assert(vim.fn.sign_getdefined('PromptSign')[1].texthl == 'fFPromptSign')

local function line(text, col)
    api.nvim_buf_set_lines(0, 0, -1, false, {text})
    api.nvim_win_set_cursor(0, {1, col or 0})
end

local function motion(keys, expected)
    vim.cmd('normal ' .. keys)
    local col = api.nvim_win_get_cursor(0)[2]
    assert(col == expected, ('%s landed at byte %d, expected %d'):format(keys, col, expected))
end

line('a a a a !', 8)
motion('5Fa', 8)
motion('2Fa', 4)
motion('2Fa', 0)
motion('3fa', 6)

line('x中a中')
motion('f中', 1)
motion('f\027', 1)
motion(';', 5)
motion('F中', 1)
motion('vf中', 5)
assert(vim.fn.mode() == 'v')
motion('\027', 5)

line('xé🙂é🙂')
motion('2fé', 7)
motion('f🙂', 9)
motion('F🙂', 3)
vim.fn.setreg('q', 'fé')
motion('@q', 7)
local signs = vim.fn.sign_getplaced(api.nvim_get_current_buf(), {group = 'fFSignGroup'})
assert(#signs[1].signs == 0)

local ns = api.nvim_get_namespaces()['fF-highlight']
local function marks(buf)
    return api.nvim_buf_get_extmarks(buf or 0, ns, 0, -1, {details = true})
end

line('x中a中')
motion('f中', 1)
vim.cmd('doautocmd CursorMoved')
local count = #marks()
assert(count > 0)
vim.cmd('doautocmd TextChanged')
assert(#marks() == count)
api.nvim_set_current_line('edited')
vim.cmd('doautocmd TextChanged')
assert(#marks() == 0)

line('x a a')
motion('fa', 2)
plugin.move()
assert(#marks() > 0)
local old = api.nvim_get_current_buf()
vim.cmd('hide enew')
line('x b b', 2)
assert(#marks(old) == 0)
motion('fb', 4)
plugin.move()
vim.cmd('doautocmd InsertEnter')
assert(#marks() == 0)
motion('Fb', 2)
plugin.move()
vim.cmd('vsplit')
assert(#marks() == 0)
vim.cmd('close')
