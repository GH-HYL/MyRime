-- 本地扩展统计公共存储：与万象 input_statistics.lua 共用 stats.userdb 与设备键口径。
local userdb = require("wanxiang/userdb")

local M = {}

M.RECORD_SEPARATOR = " \t"
M.STATS_C_MAX = 2147483000
M.DAY_PREFIX = "statistics/day/"

local function stable_device_hash(value)
    value = tostring(value or "")
    local hash = 5381
    for i = 1, #value do
        hash = (hash * 33 + value:byte(i)) % 4294967296
    end
    return string.format("%08x", hash)
end

local function canonical_device_id(value)
    value = tostring(value or ""):match("^%s*(.-)%s*$") or ""
    if value == "" then return nil end

    local lower = value:lower()
    if lower:match("^%x%x%x%x%x%x%x%x$") then return lower end

    local compact = lower:gsub("[{}%-]", "")
    if #compact >= 8 and compact:match("^%x+$") then
        return compact:sub(1, 8)
    end

    return stable_device_hash(value)
end

function M.is_device_id(value)
    return type(value) == "string" and value:match("^%x%x%x%x%x%x%x%x$") ~= nil
end

function M.get_device_id(config)
    local software_name = rime_api.get_distribution_code_name()
    local configured = config:get_string("input_stats/device_id")
    local id = canonical_device_id(configured)
    if id then return id end

    local user_dir = rime_api.get_user_data_dir()
    if not user_dir or user_dir == "" then
        return stable_device_hash(software_name or "rime")
    end

    local file = io.open(user_dir:gsub("[/\\]+$", "") .. "/installation.yaml", "r")
    if file then
        for line in file:lines() do
            local value = line:match("^%s*installation_id%s*:%s*(.-)%s*$")
            if value then
                value = value:gsub("%s+#.*$", ""):gsub('^"(.*)"$', "%1")
                    :gsub("^'(.*)'$", "%1")
                file:close()
                return canonical_device_id(value)
                    or stable_device_hash((software_name or "rime") .. "|" .. user_dir)
            end
        end
        file:close()
    end

    return stable_device_hash((software_name or "rime") .. "|" .. user_dir)
end

function M.to_integer(value)
    value = tonumber(value) or 0
    if value ~= value or value == math.huge or value == -math.huge then value = 0 end
    value = value < 0 and math.ceil(value) or math.floor(value)
    return math.max(0, math.min(M.STATS_C_MAX, value))
end

function M.parse_tail(tail)
    if type(tail) ~= "string" then return 0 end
    local c, d, t = tail:match("^c=([^%s\t]+) d=([^%s\t]+) t=([^%s\t]+)$")
    c, d, t = tonumber(c), tonumber(d), tonumber(t)
    if not c or c < 0 or c ~= math.floor(c) or d ~= 0
        or not t or t < 0 or t ~= math.floor(t)
    then
        return 0
    end
    return M.to_integer(c)
end

function M.make_raw_key(key, device_id)
    if not key or key == "" or not M.is_device_id(device_id) then return nil end
    return key .. M.RECORD_SEPARATOR .. device_id
end

function M.monotonic_ms()
    if rime_api and rime_api.get_time_ms then
        return math.floor(rime_api.get_time_ms())
    end
    return os.time() * 1000
end

function M.day_id(timestamp)
    local date = os.date("*t", timestamp or os.time())
    return string.format("%04d%02d%02d", date.year, date.month, date.day)
end

-- 每个组件各自缓存 LevelDb 包装器；底层 UserDb 由 wanxiang/userdb.lua 弱池复用。
function M.open_db(env)
    if env.stats_db then return env.stats_db end
    local name = env.stats_db_name or "stats"
    local db = userdb.LevelDb(name)
    if not db or (not db:loaded() and not db:open()) then
        env.stats_db_error = true
        return nil
    end
    env.stats_db = db
    env.stats_db_error = nil
    return db
end

function M.get_db(env)
    return env.stats_db or M.open_db(env)
end

function M.add(env, key, amount)
    local db = M.get_db(env)
    if env.stats_db_error or not db then return false end
    local raw_key = M.make_raw_key(key, env.device_id)
    if not raw_key then return false end
    local value = M.parse_tail(db:fetch(raw_key))
    value = M.to_integer(value + amount)
    if not db:update(raw_key, string.format("c=%d d=0 t=0", value)) then
        env.stats_db_error = true
        return false
    end
    return true
end

return M