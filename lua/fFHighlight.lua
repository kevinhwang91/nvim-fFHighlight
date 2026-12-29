local M = {}

local cmd = vim.cmd
local api = vim.api
local fn = vim.fn

local ns

local initialized
local signGroup
local signPriority
local wordRegex
local has09
local disableWordsHl
local disablePromptSign
local numberHintThreshold

local function setVirtTextOverlap(bufnr, row, col, char, hlName, opts)
    opts = opts or {}
    -- may throw error: value outside range while editing
    local ok, res = pcall(api.nvim_buf_set_extmark, bufnr, ns, row, col, {
        id = opts.id,
        virt_text = {{char, hlName}},
        virt_text_pos = 'overlay',
        hl_mode = 'combine',
        priority = opts.priority
    })
    return ok and res or nil
end

local function getHighestVirtTextPriorityInLine(bufnr, row)
    local marks
    if has09 then
        marks = api.nvim_buf_get_extmarks(bufnr, -1, {row, 0}, {row + 1, 0}, {details = true})
    else
        marks = {}
        for _, n in pairs(api.nvim_get_namespaces()) do
            if n ~= ns then
                for _, m in ipairs(api.nvim_buf_get_extmarks(bufnr, n, {row, 0}, {row + 1, 0}, {details = true})) do
                    table.insert(marks, m)
                end
            end
        end
    end
    local max = 2048
    for _, m in ipairs(marks) do
        local details = m[4]
        if details.virt_text and max < details.priority then
            max = details.priority
        end
    end
    return max
end

local context

local function refreshHint(ctx, backwardColIdx, forwardColIdx)
    local bufnr, lnum, cols, char = ctx.bufnr, ctx.lnum, ctx.cols, ctx.char
    local changedIds = {}
    local priority = ctx.hlPriority
    if not ctx.virtTextIds then
        local virtTextIds = {}
        for _, col in ipairs(cols) do
            local id = setVirtTextOverlap(bufnr, lnum - 1, col - 1, char, 'fFHintChar',
                {priority = priority})
            if id then
                table.insert(virtTextIds, id)
                changedIds[id] = true
            end
        end
        ctx.virtTextIds = virtTextIds
    end

    for i = math.min(backwardColIdx - numberHintThreshold, #cols), 1, -1 do
        local id = ctx.virtTextIds[i]
        local col = cols[i]
        local num = backwardColIdx - i
        if num > 9 then
            break
        end
        setVirtTextOverlap(bufnr, lnum - 1, col - 1, tostring(num), 'fFHintNumber',
            {id = id, priority = priority})
        changedIds[id] = true
    end
    for i = forwardColIdx + numberHintThreshold, #cols do
        local id = ctx.virtTextIds[i]
        local col = cols[i]
        local num = i - forwardColIdx
        if num > 9 then
            break
        end
        setVirtTextOverlap(bufnr, lnum - 1, col - 1, tostring(num), 'fFHintNumber',
            {id = id, priority = priority})
        changedIds[id] = true
    end
    for i, id in ipairs(ctx.virtTextIds) do
        if not changedIds[id] then
            local col = cols[i]
            setVirtTextOverlap(bufnr, lnum - 1, col - 1, char, 'fFHintChar',
                {id = id, priority = priority})
        end
    end
end

local function refreshCurrentWord(ctx, curColIdx)
    if not ctx.wordRanges then
        return
    end
    local bufnr, lnum = ctx.bufnr, ctx.lnum
    local curCol = ctx.cols[curColIdx]
    local startCol, endCol
    for _, range in ipairs(ctx.wordRanges) do
        local s, e = unpack(range)
        if s <= curCol and curCol <= e then
            startCol, endCol = s, e
            break
        end
    end

    if startCol and endCol then
        local curLine = api.nvim_get_current_line()
        ctx.curWordVirtTextId = setVirtTextOverlap(bufnr, lnum - 1, startCol - 1,
            curLine:sub(startCol, endCol), 'fFHintCurrentWord',
            {id = ctx.curWordVirtTextId, priority = ctx.hlPriority - 1})
    end
end

local function findColIndex(cols, col)
    local min, max = 1, #cols
    while min <= max do
        local mid = math.floor((min + max) / 2)
        if cols[mid] == col then
            return mid
        elseif cols[mid] > col then
            max = mid - 1
        else
            min = mid + 1
        end
    end
end

local function findCharColsInLine(line, char, col)
    local cols = {}
    local i = 0
    local s
    local e = 0
    while true do
        s, e = line:find(char, e + 1, true)
        if not s then
            break
        end
        table.insert(cols, s)
        if s == col then
            i = #cols
        elseif s < col then
            i = - #cols
        end
    end
    return cols, i
end

local function findWordRangesInLineWithCols(line, cols)
    local ranges = {}
    local lastIdx = 1
    local lastOff = 1
    local col = cols[lastIdx]
    while col and #line > 0 do
        -- s is inclusive and e is exclusive
        local s, e = wordRegex:match_str(line)
        if not s then
            break
        end
        local startCol, endCol = s + lastOff, e + lastOff - 1
        if col >= startCol and col <= endCol then
            table.insert(ranges, {startCol, endCol})
            while col and col <= endCol do
                lastIdx = lastIdx + 1
                col = cols[lastIdx]
            end
        end
        lastOff = lastOff + e
        line = line:sub(e + 1)
    end
    return ranges
end

local function isFloatWin(winid)
    return fn.win_gettype(winid) == 'popup'
end

local function validMode(mode)
    if mode == 'n' or mode == 'nt' or mode:lower():sub(1, 1) == 'v' or mode:byte(1, 1) == 22 then
        return true
    end
    return false
end

--- Find the character to be typed on the current line
---@param backward? boolean the direction of finding character. true is backward, otherwise is forward
function M.findChar(backward)
    assert(initialized, [[Not initialized yet, `require('fFHighlight').setup()` is required]])
    local mode = api.nvim_get_mode().mode
    assert(validMode(mode), 'Only support normal or visual mode')

    local bufnr = api.nvim_get_current_buf()
    local winid = api.nvim_get_current_win()
    local lnum, curCol = unpack(api.nvim_win_get_cursor(0))
    curCol = curCol + 1
    local signId
    if not disablePromptSign then
        if not (vim.wo.signcolumn == 'auto' and isFloatWin(winid)) then
            signId = fn.sign_place(0, signGroup, 'PromptSign', bufnr,
                {lnum = lnum, priority = signPriority})
            cmd('redraw')
        end
    end
    -- getchar() consumes typeahead and returns a codepoint, or a string for special keys.
    local ok, key = pcall(fn.getchar)
    if signId and api.nvim_buf_is_valid(bufnr) then
        fn.sign_unplace(signGroup, {buffer = bufnr, id = signId})
    end
    if not ok or type(key) ~= 'number' or key <= 0 or key == 3 or key == 27 then
        return
    end
    if winid ~= api.nvim_get_current_win() or bufnr ~= api.nvim_get_current_buf() then
        return
    end
    local char = fn.nr2char(key)
    local curLine = api.nvim_get_current_line()
    local cols, curColIdx = findCharColsInLine(curLine, char, curCol)
    fn.setcharsearch({char = char, forward = backward and 0 or 1, ['until'] = 0})
    if #cols == 0 then
        M.dispose()
        return
    end
    if context and context.bufnr ~= bufnr then
        M.dispose()
    end
    if context then
        api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    else
        cmd([[
            augroup fFHighlight
                au!
                au CursorMoved <buffer> lua require('fFHighlight').move()
                au InsertEnter,BufLeave,WinLeave <buffer> lua require('fFHighlight').dispose()
                au TextChanged <buffer> lua require('fFHighlight').dispose(true)
            augroup END
        ]])
    end
    local hlPriority = getHighestVirtTextPriorityInLine(bufnr, lnum - 1) + 3

    local wordRanges
    if not disableWordsHl then
        wordRanges = findWordRangesInLineWithCols(curLine, cols)
        for _, range in ipairs(wordRanges) do
            local startCol, endCol = unpack(range)
            setVirtTextOverlap(bufnr, lnum - 1, startCol - 1, curLine:sub(startCol, endCol),
                'fFHintWords', {priority = hlPriority - 2})
        end
    end
    context = {
        char = char,
        lnum = lnum,
        cols = cols,
        wordRanges = wordRanges,
        bufnr = bufnr,
        winid = winid,
        changedtick = api.nvim_buf_get_changedtick(bufnr),
        hlPriority = hlPriority
    }
    local nextColIdx
    local cnt = vim.v.count1
    if backward then
        nextColIdx = curColIdx <= 0 and -curColIdx - cnt + 1 or curColIdx - cnt
    else
        nextColIdx = curColIdx < 0 and -curColIdx + cnt or curColIdx + cnt
    end
    if 0 < nextColIdx and nextColIdx <= #cols then
        api.nvim_win_set_cursor(0, {lnum, cols[nextColIdx] - 1})
    else
        local backwardColIdx, forwardColIdx = curColIdx, curColIdx
        if curColIdx < 0 then
            curColIdx = -curColIdx
            backwardColIdx, forwardColIdx = curColIdx + 1, curColIdx
        end
        refreshHint(context, backwardColIdx, forwardColIdx)
    end
end

function M.move()
    local ctx = context
    if not ctx then
        return
    end
    local lnum, col = unpack(api.nvim_win_get_cursor(0))
    if ctx.winid ~= api.nvim_get_current_win() or ctx.bufnr ~= api.nvim_get_current_buf()
        or ctx.lnum ~= lnum or ctx.changedtick ~= api.nvim_buf_get_changedtick(ctx.bufnr) then
        M.dispose()
        return
    end
    local idx = findColIndex(ctx.cols, col + 1)
    if not idx then
        M.dispose()
        return
    end
    refreshHint(ctx, idx, idx)
    refreshCurrentWord(ctx, idx)
    local fdo = vim.o.foldopen
    if fdo:find('all', 1, true) or fdo:find('hor', 1, true) then
        cmd('norm! zv')
    end
end

function M.dispose(onlyIfChanged)
    if not context then
        return
    end
    local bufnr = context.bufnr
    if api.nvim_buf_is_loaded(bufnr) then
        -- TextChanged can be delivered after a search for an edit that preceded it.
        if onlyIfChanged and context.changedtick == api.nvim_buf_get_changedtick(bufnr) then
            return
        end
        api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    end
    context = nil
    cmd('au! fFHighlight')
end

local function initialize(config)
    ns = api.nvim_create_namespace('fF-highlight')

    if not config.disable_keymap then
        local kopt = {noremap = true, silent = true}
        api.nvim_set_keymap('n', 'f', [[<Cmd>lua require('fFHighlight').findChar()<CR>]], kopt)
        api.nvim_set_keymap('x', 'f', [[<Cmd>lua require('fFHighlight').findChar()<CR>]], kopt)
        api.nvim_set_keymap('n', 'F', [[<Cmd>lua require('fFHighlight').findChar(true)<CR>]], kopt)
        api.nvim_set_keymap('x', 'F', [[<Cmd>lua require('fFHighlight').findChar(true)<CR>]], kopt)
    end
    disableWordsHl = config.disable_words_hl
    numberHintThreshold = config.number_hint_threshold

    cmd([[
        hi default fFHintChar ctermfg=yellow cterm=bold guifg=yellow gui=bold
        hi default fFHintNumber ctermfg=yellow cterm=bold guifg=yellow gui=bold
        hi default fFHintWords cterm=underline gui=underline
        hi default link fFHintCurrentWord fFHintWords
        hi default fFPromptSign ctermfg=yellow cterm=bold guifg=yellow gui=bold
    ]])

    wordRegex = vim.regex([[\k\+]])
    has09 = fn.has('nvim-0.9') == 1
    signPriority = 90
    signGroup = 'fFSignGroup'
    if type(config.prompt_sign_define) ~= 'table' then
        disablePromptSign = true
    else
        disablePromptSign = false
        fn.sign_define('PromptSign', config.prompt_sign_define)
    end
end

function M.setup(opts)
    local config = vim.tbl_deep_extend('keep', opts or {}, {
        disable_keymap = false,
        disable_words_hl = false,
        number_hint_threshold = 3
    })

    if config.prompt_sign_define and vim.tbl_isempty(config.prompt_sign_define) then
        config.prompt_sign_define = nil
    else
        config.prompt_sign_define = vim.tbl_deep_extend('keep', config.prompt_sign_define or {}, {
            text = '->',
            texthl = 'fFPromptSign',
            culhl = 'fFPromptSign'
        })
    end
    vim.validate({
        disable_keymap = {config.disable_keymap, 'boolean'},
        disable_words_hl = {config.disable_words_hl, 'boolean'},
        number_hint_threshold = {
            config.number_hint_threshold, function(v)
                return type(v) == 'number' and v >= 2 and v % 1 == 0
            end, 'an integer greater than or equal to 2'
        },
        prompt_sign_define = {config.prompt_sign_define, 'table', true}
    })

    if not initialized then
        initialize(config)
        initialized = true
    end
end

return M
