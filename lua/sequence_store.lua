-- sequence_store.lua —— 万象手动排序（super_sequence）的文本存储层
--
-- 把原来放在 sequence.userdb（LevelDB 二进制库）里的个性化排序状态，改存到
-- Rime 用户目录下的纯文本 sequence.tsv，随配置用 git 追踪、可读可手改。
--
-- 记录语义（与 super_sequence.lua 原逻辑对应）：
--   文件每行：编码 <TAB> 词 <TAB> 位置
--   位置 1 = 最前，最大 500；同一个 (编码, 词) 只保留一条；删掉某行即恢复自然顺序。
--   super_sequence 内部使用的 raw_key = 编码 .. " \t" .. 词，
--   value = "c=<版本*512 + 槽位> d=0 t=<tick>" 在这里被翻译成位置：
--     槽位 = 501 - 位置；负数（重置墓碑）对应删除行。
--
-- 首次使用（sequence.tsv 不存在）时会从旧的 sequence.userdb 只读导入一次；
-- 此后只读写文本文件，旧的 sequence.userdb 不再使用也不会被修改。
--
-- 挂接方式：lua/wanxiang/super_sequence.lua 的 get_sequence_state 里
--   local db = sequence_store.open(db_name)  -- 原为 userdb.LevelDb(db_name)
-- 可用 scripts/apply_sequence_store.py 在上游文件被覆盖后重新打上。

local M = {}

local FILE_SUFFIX = ".tsv"
local POSITION_BASE = 512
local MAX_POSITION = 500
local MIN_POSITION = 1
local SYNTH_VERSION = 1
local RECORD_SEPARATOR = " \t"

local DEFAULT_HEADER = {
    "# 万象手动排序（super_sequence）持久化状态 —— 由快捷键自动维护，也可手改",
    "# 每行：编码<TAB>词<TAB>位置（1=最前，数字越小越靠前，范围 1~500）",
    "# 删掉某行 = 这个词回到词库自然位置；手改后重启小狼毫或切一次方案生效",
}

local function log_warn(msg)
    if log and log.warning then
        log.warning("[sequence_store] " .. tostring(msg))
    end
end

local function get_user_dir()
    if not (rime_api and rime_api.get_user_data_dir) then return nil end
    local dir = rime_api.get_user_data_dir()
    if not dir or dir == "" then return nil end
    dir = dir:gsub("[/\\]+$", "")
    return dir
end

local function encode_safe_name(name)
    name = tostring(name or "sequence")
    name = name:gsub("[\\/]+", "_")
    name = name:gsub("[^%w_%-%.]", "_")
    if name == "" then name = "sequence" end
    return name
end

local function escape_field(s)
    s = tostring(s)
    s = s:gsub("\\", "\\\\")
    s = s:gsub("\t", "\\t")
    s = s:gsub("\r", "\\r")
    s = s:gsub("\n", "\\n")
    return s
end

local function unescape_field(s)
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local ch = s:sub(i, i)
        if ch == "\\" and i < n then
            local nx = s:sub(i + 1, i + 1)
            if nx == "t" then
                out[#out + 1] = "\t"
            elseif nx == "n" then
                out[#out + 1] = "\n"
            elseif nx == "r" then
                out[#out + 1] = "\r"
            elseif nx == "\\" then
                out[#out + 1] = "\\"
            else
                out[#out + 1] = nx
            end
            i = i + 2
        else
            out[#out + 1] = ch
            i = i + 1
        end
    end
    return table.concat(out)
end

------------------------------------------------------------
-- 编码 / 解码（与 super_sequence.lua 的 encode_active / decode_state 对齐）
------------------------------------------------------------
local function decode_commits_to_position(commits)
    commits = tonumber(commits)
    if not commits then return nil end
    if commits < 0 then return nil end -- 墓碑：不保留
    local magnitude = math.abs(commits)
    local slot = magnitude % POSITION_BASE
    if slot < MIN_POSITION or slot > MAX_POSITION then return nil end
    return MAX_POSITION + 1 - slot
end

local function position_to_tail(pos)
    pos = math.max(MIN_POSITION, math.min(MAX_POSITION, math.floor(tonumber(pos) or MIN_POSITION)))
    local slot = MAX_POSITION + 1 - pos
    local commits = SYNTH_VERSION * POSITION_BASE + slot
    return string.format("c=%d d=0 t=0", commits)
end

local function parse_tail_commits(tail)
    if type(tail) ~= "string" then return nil end
    local c = tail:match("^c=([^%s\t]+) d=[^%s\t]+ t=[^%s\t]+$")
    return tonumber(c)
end

local function split_raw_key(raw_key)
    if type(raw_key) ~= "string" then return nil, nil end
    local code, item = raw_key:match("^(.-) " .. "\t" .. "(.*)$")
    if not code or code == "" or not item or item == "" then return nil, nil end
    return code, item
end

local function make_raw_key(code, item)
    return code .. RECORD_SEPARATOR .. item
end

------------------------------------------------------------
-- 文件读写
------------------------------------------------------------
local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local content = f:read("*a")
    f:close()
    return content
end

local function write_file_direct(path, content)
    local f = io.open(path, "wb")
    if not f then return false end
    local ok = f:write(content)
    f:close()
    return ok ~= nil
end

--- 先写临时文件再替换，尽量避免写一半留下坏文件（Windows 下 rename 不能覆盖已有文件）
local function write_file_atomic(path, content)
    local tmp = path .. ".tmp"
    if not write_file_direct(tmp, content) then
        return false
    end
    local renamed = os.rename(tmp, path)
    if not renamed then
        os.remove(path)
        renamed = os.rename(tmp, path)
    end
    if not renamed then
        -- 最后一次退路：直接覆盖写
        local ok = write_file_direct(path, content)
        os.remove(tmp)
        return ok
    end
    return true
end

local function split_lines(content)
    if content == nil or content == "" then return {} end
    local normalized = content:gsub("\r\n", "\n")
    local lines = {}
    for line in (normalized .. "\n"):gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line
    end
    if normalized:sub(-1) == "\n" and lines[#lines] == "" then
        table.remove(lines)
    end
    return lines
end

--- 解析整份文本：返回 records(raw_key -> position) 与文件头注释行
local function parse_content(content)
    local records = {}
    local header = {}
    local header_done = false
    local seen = {}

    for _, line in ipairs(split_lines(content)) do
        local trimmed = line:gsub("\r$", "")
        if not header_done and (trimmed:sub(1, 1) == "#" or trimmed:match("^%s*$")) then
            header[#header + 1] = trimmed
        elseif trimmed:match("^%s*$") then
            -- 中间空行忽略
        elseif trimmed:sub(1, 1) == "#" then
            -- 中间的注释行忽略（写回时只保留文件头）
        else
            header_done = true
            local code, item, pos = trimmed:match("^([^\t]*)\t([^\t]*)\t([^\t]*)$")
            if code and item and code ~= "" and item ~= "" then
                code = unescape_field(code)
                item = unescape_field(item)
                local p = tonumber(pos)
                if p and p == math.floor(p) and p >= MIN_POSITION and p <= MAX_POSITION then
                    local raw_key = make_raw_key(code, item)
                    if seen[raw_key] then
                        log_warn("sequence.tsv 中同一条记录重复，后出现的生效：" .. raw_key)
                    end
                    seen[raw_key] = true
                    records[raw_key] = p
                else
                    log_warn("sequence.tsv 忽略位置不合法的行（需 1~500）：" .. trimmed)
                end
            else
                log_warn("sequence.tsv 忽略无法解析的行：" .. trimmed)
            end
        end
    end

    -- 去掉文件头尾部的空行
    while #header > 0 and header[#header]:match("^%s*$") do
        header[#header] = nil
    end
    return records, header
end

local function serialize_content(records, header)
    local out = {}
    if header and #header > 0 then
        for _, line in ipairs(header) do out[#out + 1] = line end
    else
        for _, line in ipairs(DEFAULT_HEADER) do out[#out + 1] = line end
    end

    local rows = {}
    for raw_key, pos in pairs(records) do
        local code, item = split_raw_key(raw_key)
        if code and item then
            rows[#rows + 1] = { code = code, item = item, pos = pos }
        end
    end
    table.sort(rows, function(a, b)
        if a.code ~= b.code then return a.code < b.code end
        if a.item ~= b.item then return a.item < b.item end
        return a.pos < b.pos
    end)

    for _, r in ipairs(rows) do
        out[#out + 1] = string.format("%s\t%s\t%d", escape_field(r.code), escape_field(r.item), r.pos)
    end

    local result = table.concat(out, "\n")
    if result ~= "" then result = result .. "\n" end
    return result
end

------------------------------------------------------------
-- 从旧 sequence.userdb 一次性导入
------------------------------------------------------------
local function old_userdb_exists(dir, db_name)
    local old_dir = dir .. "/" .. encode_safe_name(db_name) .. ".userdb"
    return read_file(old_dir .. "/CURRENT") ~= nil
end

--- 返回 imported, ok；ok=false 表示旧库存在但读取失败（调用方不要写空文件覆盖迁移机会）
local function import_from_userdb(db_name)
    local imported = {}
    local ok, userdb = pcall(require, "wanxiang/userdb")
    if not ok or not userdb then return imported, false end

    local ok2, old_db = pcall(function() return userdb.LevelDb(db_name) end)
    if not ok2 or not old_db then return imported, false end

    local opened = false
    pcall(function()
        if old_db:loaded() or old_db:open() then opened = true end
    end)
    if not opened then return imported, false end

    local ok3, err = pcall(function()
        local accessor = old_db:query("")
        if not accessor then return end
        for raw_key, tail in accessor:iter() do
            local commits = parse_tail_commits(tail)
            local pos = decode_commits_to_position(commits)
            if pos then
                local code, item = split_raw_key(raw_key)
                if code and item then
                    imported[make_raw_key(code, item)] = pos
                end
            end
        end
    end)
    if not ok3 then
        log_warn("从旧 sequence.userdb 导入失败：" .. tostring(err))
        return imported, false
    end
    return imported, true
end

------------------------------------------------------------
-- Store 对象
------------------------------------------------------------
local STORES = {}

local Store = {}
Store.__index = Store

function Store:loaded()
    return self.loaded_flag == true
end

function Store:open()
    if self.loaded_flag then return true end
    local dir = get_user_dir()
    if not dir then return false end
    self.path = dir .. "/" .. self.file_name

    local content = read_file(self.path)
    if content ~= nil then
        self.records, self.header = parse_content(content)
        self.cached_content = content
    else
        -- 首次切换：若存在旧 sequence.userdb，先只读导入；旧库存在但读不到时不要落盘空文件，
        -- 否则会永久失去导入机会（返回 false，等下一次再试）。
        local imported = {}
        if old_userdb_exists(dir, self.db_name) then
            local ok
            imported, ok = import_from_userdb(self.db_name)
            if not ok then
                log_warn("旧 " .. self.db_name .. ".userdb 存在但暂时无法读取，本次不创建 sequence.tsv，稍后重试")
                return false
            end
        end
        self.records = imported
        self.header = nil
        local serialized = serialize_content(self.records, nil)
        if not write_file_atomic(self.path, serialized) then
            log_warn("无法创建 " .. tostring(self.path) .. "，本次排序状态仅保存在内存中")
        else
            self.cached_content = serialized
        end
    end
    self.loaded_flag = true
    return true
end

--- 若文件被外部改动（手改 / git 切分支），重新读入内存
function Store:refresh()
    if not self.path then return end
    local content = read_file(self.path)
    if content == nil then return end
    if content ~= self.cached_content then
        self.records, self.header = parse_content(content)
        self.cached_content = content
    end
end

function Store:save()
    local serialized = serialize_content(self.records, self.header)
    if not write_file_atomic(self.path, serialized) then
        log_warn("写入 " .. tostring(self.path) .. " 失败")
        return false
    end
    self.cached_content = serialized
    return true
end

--- 返回某编码前缀下的记录迭代器：key, tail
function Store:query(prefix)
    self:refresh()
    prefix = prefix or ""
    local rows = {}
    for raw_key, pos in pairs(self.records) do
        if raw_key:sub(1, #prefix) == prefix then
            rows[#rows + 1] = { raw_key = raw_key, tail = position_to_tail(pos) }
        end
    end
    table.sort(rows, function(a, b) return a.raw_key < b.raw_key end)
    return {
        iter = function()
            local i = 0
            return function()
                i = i + 1
                local row = rows[i]
                if row then return row.raw_key, row.tail end
            end
        end,
    }
end

function Store:fetch(raw_key)
    self:refresh()
    local pos = self.records[raw_key]
    if pos then return position_to_tail(pos) end
    return nil
end

--- super_sequence 写入：tail 里解析出位置则写入/更新，负数墓碑则删行
function Store:update(raw_key, tail)
    self:refresh()
    local commits = parse_tail_commits(tail)
    if not commits then return false end

    local code, item = split_raw_key(raw_key)
    if not code or not item then return false end

    local old_pos = self.records[raw_key]
    if commits < 0 then
        self.records[raw_key] = nil
    else
        local pos = decode_commits_to_position(commits)
        if not pos then
            -- 槽位不在 1~500：按原 super_sequence 的语义视为无效写入
            return false
        end
        self.records[raw_key] = pos
    end

    if not self:save() then
        self.records[raw_key] = old_pos
        return false
    end
    return true
end

function Store:erase(raw_key)
    self:refresh()
    local old_pos = self.records[raw_key]
    if old_pos == nil then return true end
    self.records[raw_key] = nil
    if not self:save() then
        self.records[raw_key] = old_pos
        return false
    end
    return true
end

------------------------------------------------------------
-- 对外接口
------------------------------------------------------------
--- 打开（或复用）名为 db_name 的文本存储；与 userdb.LevelDb(db_name) 接口兼容
function M.open(db_name)
    db_name = tostring(db_name or "sequence")
    if db_name == "" then db_name = "sequence" end
    if STORES[db_name] then return STORES[db_name] end

    local store = setmetatable({
        db_name = db_name,
        file_name = encode_safe_name(db_name) .. FILE_SUFFIX,
        loaded_flag = false,
        records = {},
        header = nil,
        path = nil,
        cached_content = nil,
    }, Store)
    STORES[db_name] = store
    return store
end

-- 供测试或需要强制重读时使用
function M._reset_cache()
    STORES = {}
end

-- 暴露纯函数方便单测
M._internal = {
    escape_field = escape_field,
    unescape_field = unescape_field,
    decode_commits_to_position = decode_commits_to_position,
    position_to_tail = position_to_tail,
    parse_tail_commits = parse_tail_commits,
    parse_content = parse_content,
    serialize_content = serialize_content,
    split_raw_key = split_raw_key,
    make_raw_key = make_raw_key,
}

return M