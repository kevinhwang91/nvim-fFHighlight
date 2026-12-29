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

local function hints()
    local byCol = {}
    for _, mark in ipairs(marks()) do
        local text, hl = unpack(mark[4].virt_text[1])
        if hl == 'fFHintChar' or hl == 'fFHintNumber' then
            assert(not byCol[mark[3]], 'duplicate character hint')
            byCol[mark[3]] = {text = text, priority = mark[4].priority}
        end
    end
    return byCol
end

line('x' .. ('中'):rep(30))
api.nvim_buf_set_lines(0, 1, 1, false, {'next'})
local other = api.nvim_create_namespace('other')
local high = {virt_text = {{'!'}}, priority = 65535}
api.nvim_buf_set_extmark(0, other, 1, 0, high)
motion('f中', 1)
plugin.move()
assert(hints()[1].priority == 2051)
api.nvim_buf_set_extmark(0, other, 0, 0, high)
motion('14f中', 43)
plugin.move()
local before = hints()
assert(before[43].priority == 65535)
assert(before[34].text == '3' and before[52].text == '3')

local writes = 0
local set = api.nvim_buf_set_extmark
api.nvim_buf_set_extmark = function(...)
    writes = writes + 1
    return set(...)
end
motion(';', 46)
plugin.move()
api.nvim_buf_set_extmark = set
assert(writes <= 17, 'repeat motion rewrote unchanged hints')
local after = hints()
assert(after[34].text == '4' and after[52].text == '中')
assert(after[19].text == '9' and after[73].text == '9')
assert(after[16].text == '中' and after[76].text == '中')
assert(vim.tbl_count(after) == 30)

local function words(group)
    local byCol = {}
    for _, mark in ipairs(marks()) do
        local text, hl = unpack(mark[4].virt_text[1])
        if hl == group then
            byCol[mark[3]] = text
        end
    end
    return byCol
end

vim.cmd('setlocal iskeyword+=-')
line('x 中-中 bb a中')
motion('f中', 2)
plugin.move()
assert(vim.deep_equal(words('fFHintWords'), {[2] = '中-中', [13] = 'a中'}))
assert(vim.deep_equal(words('fFHintCurrentWord'), {[2] = '中-中'}))
motion(';', 6)
plugin.move()
assert(vim.deep_equal(words('fFHintCurrentWord'), {[2] = '中-中'}))
motion(';', 14)
plugin.move()
assert(vim.deep_equal(words('fFHintCurrentWord'), {[13] = 'a中'}))
motion('F ', 12)
plugin.move()
assert(next(words('fFHintWords')) == nil)
assert(next(words('fFHintCurrentWord')) == nil)

-- Failed marks must not shift later IDs or produce one warning per match.
line('x a a a a a a')
motion('fa', 2)
local notify, warnings = vim.notify, 0
vim.notify = function()
    warnings = warnings + 1
end
api.nvim_buf_set_extmark = function(buf, namespace, row, col, opts)
    if col == 4 or col == 8 then
        error('simulated extmark failure')
    end
    return set(buf, namespace, row, col, opts)
end
plugin.move()
api.nvim_buf_set_extmark = set
vim.notify = notify
assert(warnings == 1)
assert(vim.tbl_count(hints()) == 4)
motion(';', 4)
plugin.move()
local recovered = hints()
assert(vim.tbl_count(recovered) == 6)
assert(recovered[8].text == 'a' and recovered[10].text == '3')
