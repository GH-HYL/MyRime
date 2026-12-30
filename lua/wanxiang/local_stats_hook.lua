-- 本地扩展统计采集钩子：
--   P：按键层（数字/英文直出、退格、翻页、反筛、选词位次、上屏耗时）
--   F：候选层（记录最终候选顺序，供鼠标选词等无按键场景兜底计算位次）
-- 数据统一写入 stats.userdb 的 statistics/day/<day>/ext 键（每设备每天一个打包计数）。
local store = require("wanxiang/local_stats_store")

local PAGE_DEFAULT = 5
local NUMERIC_IDLE_MS = 5000
local GROUP_MAX_MS = 15000
local MIN_DIRECT_GROUP_MS = 200
local MAX_DIRECT_SPEED_PER_SEC = 15
local MIN_NUMBER_GROUP_DIGITS = 4
local MIN_ENGLISH_GROUP_CHARS = 4
local COMMIT_TIME_MAX_MS = 15000
local COMMIT_TIME_MAX_PER_CHAR_MS = 8000
local FLUSH_EVERY = 64
local PROCESS_NOOP = 2

local EXT_ORDER = {
    "han", "eng", "dig", "pct", "mix",
    "r1", "r2", "r3", "r4", "r5", "r6",
    "paged", "fan", "bsc", "bsk",
    "cts", "ctm", "ctc",
    "ng", "nd", "nms",
    "eg", "ec", "ems",
}
local EXT_VALID = {}
for _, key in ipairs(EXT_ORDER) do EXT_VALID[key] = true end

local function parse_ext(tail)
    local result = {}
    if type(tail) ~= "string" or tail:sub(1, 3) ~= "v1|" then return result end
    for key, value in tail:gmatch("|([%w_]+)=(%d+)") do
        if EXT_VALID[key] then result[key] = tonumber(value) end
    end
    return result
end

local function serialize_ext(values)
    local parts = { "v1" }
    for _, key in ipairs(EXT_ORDER) do
        local value = values[key]
        if value and value > 0 then
            parts[#parts + 1] = key .. "=" .. string.format("%d", value)
        end
    end
    if #parts == 1 then return nil end
    return table.concat(parts, "|")
end

local function new_comp()
    return {
        active = false,
        start_ms = nil,
        paged = false,
        backspace = false,
        fanshai = false,
        fanshai_aux = 0,
        pending_rank = nil,
        pending_paged = false,
        menu_seen = false,
        last_bucket = nil,
        last_sel = nil,
    }
end

local function reset_comp(comp)
    comp.active = false
    comp.start_ms = nil
    comp.paged = false
    comp.backspace = false
    comp.fanshai = false
    comp.fanshai_aux = 0
    comp.pending_rank = nil
    comp.pending_paged = false
    comp.menu_seen = false
    comp.last_bucket = nil
    comp.last_sel = nil
end

local function new_shared()
    return {
        page_size = PAGE_DEFAULT,
        pending = {},
        pending_count = 0,
        last_input = "",
        candidates = { input = nil, items = {}, seen = {} },
        comp = new_comp(),
        num = { active = false },
        eng = { active = false },
        env = nil,
    }
end

local function ensure_shared()
    local shared = rawget(_G, "WanxiangLocalStatsShared")
    if not shared then
        shared = new_shared()
        rawset(_G, "WanxiangLocalStatsShared", shared)
    end
    return shared
end

local function queue_add(shared, field, amount, timestamp_ms)
    amount = tonumber(amount) or 0
    if amount == 0 then return end
    -- day_id 是真实自然日（os.time），不能拿单调时钟毫秒当时间戳传进去。
    local day = store.day_id()
    local days = shared.pending
    local bucket = days[day]
    if not bucket then
        bucket = {}
        days[day] = bucket
    end
    bucket[field] = (bucket[field] or 0) + amount
    shared.pending_count = (shared.pending_count or 0) + 1
end

local function flush_pending(shared, env)
    env = env or shared.env
    if not env or not shared.pending then return end
    local pending = shared.pending
    for day, deltas in pairs(pending) do
        local has_value = false
        for _, value in pairs(deltas) do
            if value ~= 0 then has_value = true; break end
        end
        if not has_value then
            pending[day] = nil
        else
            local db = store.get_db(env)
            if db and not env.stats_db_error then
                local raw_key = store.make_raw_key(
                    store.DAY_PREFIX .. day .. "/ext", env.device_id)
                if raw_key then
                    local merged = parse_ext(db:fetch(raw_key))
                    for field, value in pairs(deltas) do
                        if value ~= 0 and EXT_VALID[field] then
                            merged[field] = math.min(store.STATS_C_MAX,
                                (merged[field] or 0) + value)
                        end
                    end
                    local serialized = serialize_ext(merged)
                    if serialized and db:update(raw_key, serialized) then
                        pending[day] = nil
                    end
                end
            end
        end
    end
    shared.pending_count = 0
end

local function is_han(code)
    return (code >= 0x4E00 and code <= 0x9FFF)
        or (code >= 0x3400 and code <= 0x4DBF)
        or (code >= 0x20000 and code <= 0x2A6DF)
        or (code >= 0x2A700 and code <= 0x2B73F)
        or (code >= 0x2B740 and code <= 0x2B81F)
        or (code >= 0x2B820 and code <= 0x2CEAF)
        or (code >= 0x2CEB0 and code <= 0x2EBEF)
        or (code >= 0x30000 and code <= 0x3134F)
        or (code >= 0x31350 and code <= 0x323AF)
        or (code >= 0x2EBF0 and code <= 0x2EE5F)
        or (code >= 0xF900 and code <= 0xFAFF)
        or (code >= 0x2F800 and code <= 0x2FA1F)
        or (code >= 0x2E80 and code <= 0x2EFF)
        or (code >= 0x2F00 and code <= 0x2FDF)
end

local function classify_text(text)
    local han, eng, dig, punct = 0, 0, 0, 0
    if type(text) ~= "string" or text == "" then return han, eng, dig, punct end
    for _, code in utf8.codes(text) do
        if is_han(code) then
            han = han + 1
        elseif code == 32 or code == 9 or code == 10 or code == 13
            or code == 0x3000
        then
            -- 空白不计入内容字符
        elseif (code >= 65 and code <= 90) or (code >= 97 and code <= 122) then
            eng = eng + 1
        elseif code >= 48 and code <= 57 then
            dig = dig + 1
        else
            punct = punct + 1
        end
    end
    return han, eng, dig, punct
end

local function is_modifier_key(kc, repr)
    return kc == 0xffe1 or kc == 0xffe2 or kc == 0xffe3 or kc == 0xffe4
        or kc == 0xffe5 or kc == 0xffe6 or kc == 0xffe7 or kc == 0xffe8
        or kc == 0xffe9 or kc == 0xffea or kc == 0xffeb or kc == 0xffec
        or kc == 0xffed or kc == 0xffee or kc == 0xff7f or kc == 0xfe03
end

local function parse_digit(kc, repr)
    if type(repr) == "string" then
        local one = repr:match("^([0-9])$")
        if one then return tonumber(one) end
        local kp = repr:match("^KP_([0-9])$")
        if kp then return tonumber(kp) end
    end
    if kc >= 48 and kc <= 57 then return kc - 48 end
    if kc >= 0xffb0 and kc <= 0xffb9 then return kc - 0xffb0 end
    return nil
end

local function is_dot_key(kc, repr)
    return kc == 46 or kc == 0xffae or repr == "period" or repr == "."
        or repr == "KP_Decimal"
end

local function is_letter_key(kc, repr)
    if type(repr) == "string" and #repr == 1
        and repr:match("^[A-Za-z]$")
    then
        return true
    end
    return (kc >= 97 and kc <= 122) or (kc >= 65 and kc <= 90)
end

local PUNCT_NAMES = {
    minus = true, equal = true, comma = true, period = true,
    slash = true, semicolon = true, apostrophe = true, grave = true,
    bracketleft = true, bracketright = true, backslash = true,
    quoteleft = true, quotedbl = true, numbersign = true, dollar = true,
    percent = true, ampersand = true, asterisk = true, parenleft = true,
    parenright = true, underscore = true, plus = true, colon = true,
    less = true, greater = true, question = true, at = true,
    asciicircum = true, asciitilde = true, bar = true, braceleft = true,
    braceright = true, exclam = true, quotedblleft = true,
}

local function is_digit_separator_input(input)
    return type(input) == "string" and input ~= ""
        and input:match("^[%.,:]+$") ~= nil
end

local function is_punct_key(kc, repr)
    if PUNCT_NAMES[repr] then return true end
    if type(repr) == "string" and #repr == 1 then
        local byte = repr:byte(1)
        if byte and byte >= 33 and byte <= 126 then
            if not (byte >= 48 and byte <= 57)
                and not (byte >= 65 and byte <= 90)
                and not (byte >= 97 and byte <= 122)
            then
                return true
            end
        end
    end
    if kc >= 33 and kc <= 126 then
        if not (kc >= 48 and kc <= 57)
            and not (kc >= 65 and kc <= 90)
            and not (kc >= 97 and kc <= 122)
        then
            return true
        end
    end
    return false
end

local function finalize_number(shared, env, now)
    local num = shared.num
    if not num.active then return false end
    num.active = false
    local digits = num.digits or 0
    local duration = (num.last_ms or 0) - (num.start_ms or 0)
    local valid = false
    if digits >= MIN_NUMBER_GROUP_DIGITS then
        if duration <= 0 then duration = 1 end
        local speed = digits * 1000 / duration
        if duration >= MIN_DIRECT_GROUP_MS and duration <= GROUP_MAX_MS
            and speed <= MAX_DIRECT_SPEED_PER_SEC
        then
            local end_ms = num.last_ms or now
            queue_add(shared, "ng", 1, end_ms)
            queue_add(shared, "nd", digits, end_ms)
            queue_add(shared, "nms", duration, end_ms)
            valid = true
        end
    end
    num.digits = 0
    num.start_ms = nil
    num.last_ms = nil
    return valid
end

local function feed_number(shared, env, digit, now)
    local num = shared.num
    if num.active then
        local gap = now - (num.last_ms or now)
        if gap > NUMERIC_IDLE_MS then
            finalize_number(shared, env, now)
        end
    end
    if not num.active then
        num.active = true
        num.start_ms = now
        num.last_ms = now
        num.digits = 1
    else
        num.digits = (num.digits or 1) + 1
        num.last_ms = now
    end
end

local function feed_dot(shared, env, now)
    local num = shared.num
    if not num.active then return end
    local gap = now - (num.last_ms or now)
    if gap > NUMERIC_IDLE_MS then
        finalize_number(shared, env, now)
    else
        num.last_ms = now
    end
end

local function finalize_english(shared, env, now)
    local eng = shared.eng
    if not eng.active then return false end
    eng.active = false
    local chars = eng.chars or 0
    local duration = (eng.last_ms or 0) - (eng.start_ms or 0)
    local valid = false
    if chars >= MIN_ENGLISH_GROUP_CHARS then
        if duration <= 0 then duration = 1 end
        local speed = chars * 1000 / duration
        if duration >= MIN_DIRECT_GROUP_MS and duration <= GROUP_MAX_MS
            and speed <= MAX_DIRECT_SPEED_PER_SEC
        then
            local end_ms = eng.last_ms or now
            queue_add(shared, "eg", 1, end_ms)
            queue_add(shared, "ec", chars, end_ms)
            queue_add(shared, "ems", duration, end_ms)
            valid = true
        end
    end
    eng.chars = 0
    eng.start_ms = nil
    eng.last_ms = nil
    return valid
end

local function feed_english(shared, env, now)
    local eng = shared.eng
    if eng.active then
        local gap = now - (eng.last_ms or now)
        if gap > NUMERIC_IDLE_MS then
            finalize_english(shared, env, now)
        end
    end
    if not eng.active then
        eng.active = true
        eng.start_ms = now
        eng.last_ms = now
        eng.chars = 1
    else
        eng.chars = (eng.chars or 1) + 1
        eng.last_ms = now
    end
end

-- 清理当天旧版本遗留的无效直出速度聚合（短组/超速样本），避免污染新报表。
local function sanitize_direct_speeds(env)
    local db = store.get_db(env)
    if not db then return end
    local raw_key = store.make_raw_key(
        store.DAY_PREFIX .. store.day_id() .. "/ext", env.device_id)
    if not raw_key then return end
    local values = parse_ext(db:fetch(raw_key))
    local changed = false
    local ng, nd, nms = values.ng or 0, values.nd or 0, values.nms or 0
    if ng > 0 then
        local avg_len = nd / ng
        local speed = nms > 0 and nd * 1000 / nms or 0
        if avg_len < MIN_NUMBER_GROUP_DIGITS or speed <= 0
            or speed > MAX_DIRECT_SPEED_PER_SEC
        then
            values.ng, values.nd, values.nms = nil, nil, nil
            changed = true
        end
    end
    local eg, ec, ems = values.eg or 0, values.ec or 0, values.ems or 0
    if eg > 0 then
        local avg_len = ec / eg
        local speed = ems > 0 and ec * 1000 / ems or 0
        if avg_len < MIN_ENGLISH_GROUP_CHARS or speed <= 0
            or speed > MAX_DIRECT_SPEED_PER_SEC
        then
            values.eg, values.ec, values.ems = nil, nil, nil
            changed = true
        end
    end
    if changed then
        local serialized = serialize_ext(values) or "v1"
        db:update(raw_key, serialized)
    end
end

local function on_commit(context, env)
    local shared = ensure_shared()
    local text = context:get_commit_text()
    if not text or text == "" or text:sub(1, 1) == "/"
        or text:find("^[※◉🏆📊⚡📈]")
    then
        return
    end

    local now = store.monotonic_ms()
    local han, eng, dig, punct = classify_text(text)
    local comp = shared.comp

    if han > 0 then
        if finalize_number(shared, env, now) then end
        if finalize_english(shared, env, now) then end

        queue_add(shared, "han", han, now)
        if eng > 0 then queue_add(shared, "eng", eng, now) end
        if dig > 0 then queue_add(shared, "dig", dig, now) end
        if punct > 0 then queue_add(shared, "pct", punct, now) end
        if eng > 0 or dig > 0 then queue_add(shared, "mix", 1, now) end

        local code = context.input or ""
        if code == "" then code = shared.last_input or "" end

        local rank = comp.pending_rank
        if not rank then
            local cand = context:get_selected_candidate()
            local selected = cand and cand.text
            local cached = shared.candidates
            if selected and cached and cached.input
                and (cached.input == (shared.last_input or "")
                    or cached.input == code)
            then
                for index, item in ipairs(cached.items or {}) do
                    if item == selected then
                        rank = index
                        break
                    end
                end
            end
            if not rank and comp.pending_rank then rank = comp.pending_rank end
        end
        if rank and rank > 0 then
            local bucket = rank >= 6 and 6 or rank
            queue_add(shared, "r" .. tostring(bucket), 1, now)
        end

        if comp.pending_paged then queue_add(shared, "paged", 1, now) end
        if comp.backspace then queue_add(shared, "bsc", 1, now) end
        if comp.fanshai and (comp.fanshai_aux or 0) > 0 then
            queue_add(shared, "fan", 1, now)
        end

        if comp.start_ms and comp.start_ms > 0 then
            local elapsed = now - comp.start_ms
            if elapsed > 0 and elapsed <= COMMIT_TIME_MAX_MS
                and elapsed / han <= COMMIT_TIME_MAX_PER_CHAR_MS
            then
                queue_add(shared, "cts", 1, now)
                queue_add(shared, "ctm", elapsed, now)
                queue_add(shared, "ctc", han, now)
            end
        end
    else
        if eng > 0 then queue_add(shared, "eng", eng, now) end
        if dig > 0 then queue_add(shared, "dig", dig, now) end
        if punct > 0 then queue_add(shared, "pct", punct, now) end
    end

    flush_pending(shared, env)

    local still_composing = context:is_composing()
    comp.active = still_composing
    comp.start_ms = still_composing and now or nil
    comp.paged = false
    comp.backspace = false
    comp.fanshai = false
    comp.fanshai_aux = 0
    comp.pending_rank = nil
    comp.pending_paged = false
    comp.menu_seen = false
    comp.last_bucket = nil
    comp.last_sel = nil
    shared.candidates = { input = nil, items = {}, seen = {} }
    shared.last_input = ""
end

local P = {}

function P.init(env)
    local config = env.engine.schema.config
    local shared = ensure_shared()
    if shared.env and shared.env ~= env and shared.pending_count and shared.pending_count > 0 then
        flush_pending(shared, shared.env)
    end
    shared.env = env
    shared.page_size = math.max(1, config:get_int("menu/page_size") or PAGE_DEFAULT)
    shared.last_input = ""
    shared.candidates = { input = nil, items = {}, seen = {} }
    shared.comp = new_comp()
    shared.num = { active = false }
    shared.eng = { active = false }
    if shared.pending == nil then shared.pending = {} end
    if shared.pending_count == nil then shared.pending_count = 0 end

    env.stats_db_name = config:get_string("input_stats/db_name") or "stats"
    if env.stats_db_name == "" then env.stats_db_name = "stats" end
    env.device_id = store.get_device_id(config)
    env.stats_db_error = nil
    env.stats_db = nil
    store.open_db(env)
    sanitize_direct_speeds(env)

    if env.commit_conn then
        env.commit_conn:disconnect()
        env.commit_conn = nil
    end
    env.commit_conn = env.engine.context.commit_notifier:connect(function(context)
        on_commit(context, env)
    end)
end

function P.func(key_event, env)
    if key_event:release() then return PROCESS_NOOP end
    local ctx = env.engine.context
    local shared = ensure_shared()
    local now = store.monotonic_ms()
    local repr = key_event:repr() or ""
    local kc = key_event.keycode or 0
    if is_modifier_key(kc, repr) then return PROCESS_NOOP end

    local ctrl = key_event:ctrl()
    local alt = key_event:alt()
    local super = key_event:super()
    local input = ctx.input or ""
    local composing = ctx:is_composing()
    local has_menu = ctx:has_menu()
    local ascii_mode = ctx:get_option("ascii_mode")
    local page_size = shared.page_size or PAGE_DEFAULT
    if input ~= "" then shared.last_input = input end

    local digit = parse_digit(kc, repr)
    local dot = is_dot_key(kc, repr)
    local letter = is_letter_key(kc, repr)
    local backspace = (kc == 0xff08 or repr == "BackSpace")
    local space = (kc == 32 or repr == "space")
    local ret = (kc == 0xff0d or kc == 0xff8d
        or repr == "Return" or repr == "KP_Enter")
    local backtick = (kc == 96 or kc == 0x60 or repr == "`"
        or repr == "grave" or repr == "quoteleft")

    local comp = shared.comp
    local need_flush = false

    -- 组合输入生命周期、翻页、选词位次、退格、反筛
    if not composing or input == "" then
        if comp.active or comp.start_ms or comp.pending_rank
            or comp.backspace or comp.paged
        then
            reset_comp(comp)
        end
        if not ascii_mode and not ctrl and not alt and not super
            and kc >= 33 and kc <= 126
        then
            comp.start_ms = now
        end
    else
        if not comp.active then
            comp.active = true
            comp.start_ms = comp.start_ms or now
            comp.paged = false
            comp.backspace = false
            comp.fanshai = false
            comp.fanshai_aux = 0
            comp.menu_seen = false
            comp.last_bucket = nil
            comp.last_sel = nil
        end
        comp.pending_rank = nil
        comp.pending_paged = false

        local sel = 0
        if has_menu then
            local seg = ctx.composition and ctx.composition:back()
            sel = seg and seg.selected_index or 0
            local bucket = math.floor(sel / page_size)
            if comp.menu_seen and bucket ~= comp.last_bucket then
                comp.paged = true
            end
            comp.menu_seen = true
            comp.last_bucket = bucket
            comp.last_sel = sel

            local rank = nil
            local select_digit = parse_digit(kc, repr)
            if space or ret then
                rank = sel + 1
            elseif select_digit and not ctrl and not alt and not super then
                local d = select_digit == 0 and 10 or select_digit
                if d >= 1 and d <= page_size then
                    local page_start = sel - (sel % page_size)
                    rank = page_start + d
                end
            end
            if rank then
                comp.pending_rank = rank
                comp.pending_paged = comp.paged
            end
        end

        if backspace then
            queue_add(shared, "bsk", 1, now)
            comp.backspace = true
        end

        if backtick then
            comp.fanshai = true
            comp.fanshai_aux = 0
        elseif comp.fanshai and not ctrl and not alt and not super and letter then
            comp.fanshai_aux = (comp.fanshai_aux or 0) + 1
        end
    end

    -- 数字速度 / 英文直出速度 / 非中文直出字符
    -- 中文模式下 punctuator 的 digit_separators 会把数字后的 . , : 留成
    -- “只有分隔符的 composing 状态”（无候选菜单），下一个数字要按直出数字继续统计。
    local separator_comp = composing and not has_menu
        and is_digit_separator_input(input)
    local direct_digit = digit ~= nil and not ctrl and not alt and not super
        and not has_menu and (not composing or separator_comp)
    local direct_dot = dot and not ctrl and not alt and not super
        and not has_menu and (not composing or separator_comp)
    local direct_letter = letter and ascii_mode and not composing and not has_menu
        and not ctrl and not alt and not super

    if direct_digit then
        if separator_comp then
            -- 该数字随后会以 ".1" 形式触发 commit_notifier 记字符数，
            -- 这里只补上速度分组的连续性，避免 dig 重复计数。
            feed_number(shared, env, digit, now)
        else
            queue_add(shared, "dig", 1, now)
            feed_number(shared, env, digit, now)
        end
        if finalize_english(shared, env, now) then need_flush = true end
    elseif direct_dot then
        if shared.num.active then
            feed_dot(shared, env, now)
        else
            if finalize_number(shared, env, now) then need_flush = true end
            if ascii_mode then queue_add(shared, "pct", 1, now) end
        end
        if finalize_english(shared, env, now) then need_flush = true end
    elseif direct_letter then
        if finalize_number(shared, env, now) then need_flush = true end
        queue_add(shared, "eng", 1, now)
        feed_english(shared, env, now)
    else
        if finalize_number(shared, env, now) then need_flush = true end
        if finalize_english(shared, env, now) then need_flush = true end
    end

    if ascii_mode and not composing and not has_menu
        and not ctrl and not alt and not super
        and not direct_digit and not direct_letter and not dot
        and not space and not backspace and not ret
        and is_punct_key(kc, repr)
    then
        queue_add(shared, "pct", 1, now)
    end

    if need_flush or (shared.pending_count or 0) >= FLUSH_EVERY then
        flush_pending(shared, env)
    end
    return PROCESS_NOOP
end

function P.fini(env)
    local shared = rawget(_G, "WanxiangLocalStatsShared")
    if shared then flush_pending(shared, env) end
    if env.commit_conn then
        env.commit_conn:disconnect()
        env.commit_conn = nil
    end
    env.stats_db = nil
end

local F = {}

function F.init(env)
    local shared = ensure_shared()
    local config = env.engine.schema.config
    if not shared.page_size then
        shared.page_size = math.max(1, config:get_int("menu/page_size") or PAGE_DEFAULT)
    end
end

function F.func(input, env)
    local shared = ensure_shared()
    local ctx = env.engine.context
    local code = ctx.input or ""
    local cached = shared.candidates
    if not cached or cached.input ~= code then
        cached = { input = code, items = {}, seen = {} }
        shared.candidates = cached
    end
    for cand in input:iter() do
        local text = cand.text
        if text and #cached.items < 200 and not cached.seen[text] then
            cached.seen[text] = true
            cached.items[#cached.items + 1] = text
        end
        yield(cand)
    end
end

function F.fini(env)
end

return { P = P, F = F }