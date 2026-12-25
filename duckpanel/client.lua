local errors = require("duckpanel.errors")
local storage = require("duckpanel.storage")
local queue = require("duckpanel.queue")
local json = require("duckpanel.json")
local wire = require("duckpanel.wire")
local validate = require("duckpanel.validate")
local ttl = require("duckpanel.ttl")
local auto = require("duckpanel.auto")
local M = { DEFAULT_ENDPOINT = wire.DEFAULT_ENDPOINT, resolve_endpoint = wire.resolve_endpoint }
local methods = {}
local seeded = false
local function random_source(host, now)
    if host then
        return host.bytes
    end
    if not seeded then
        local address = tonumber(tostring({}):match("0x(%x+)") or "0", 16)
        math.randomseed((now + address) % 2147483647)
        seeded = true
    end
    return function(n)
        local bytes = {}
        for i = 1, n do
            bytes[i] = string.char(math.random(0, 255))
        end
        return table.concat(bytes)
    end
end
local function uuid(bytes)
    local b = { bytes(16):byte(1, 16) }
    b[7] = 64 + b[7] % 16
    b[9] = 128 + b[9] % 64
    for i = 1, 16 do
        local dash = i == 5 or i == 7 or i == 9 or i == 11
        b[i] = (dash and "-" or "") .. ("%02x"):format(b[i])
    end
    return table.concat(b)
end

local function finish(c, request, status)
    if c.flight ~= request then
        return
    end
    c.flight = nil
    local b = request.batch
    for i, entry in ipairs(c.state.outbox) do
        if entry == b then
            if type(status) ~= "number" or status == 429 or (status >= 500 and status < 600) then
                local delay = math.min(300000, 1000 * 2 ^ b.attempts)
                b.due = c.now() + delay * (0.8 + 0.4 * c.bytes(1):byte() / 255)
                b.attempts = b.attempts + 1
            else
                table.remove(c.state.outbox, i)
                c.count = c.count - b.count
            end
            storage.save(c)
            break
        end
    end
end

local function due(c, now)
    if c.out then
        return
    end
    for _, b in ipairs(c.state.outbox) do
        if b.due <= now then
            return b
        end
    end
end

local function pump(c)
    if c.flight then
        return
    end
    local now = c.now()
    local b = due(c, now)
    if b then
        local request = { batch = b, deadline = now + c.timeout }
        c.flight = request
        local function done(status)
            local ok = pcall(finish, c, request, status)
            if not ok then
                c.warn("delivery callback failed")
            end
        end
        local ok = pcall(c.send, c.url, { ["Content-Type"] = "application/json" }, b.body, done)
        if not ok then
            c.warn("transport failed")
            done(nil)
        end
    end
    if not c.flight and not due(c, now) then
        local callbacks = c.callbacks
        c.callbacks = {}
        for _, fn in ipairs(callbacks) do
            if not pcall(fn) then
                c.warn("flush callback failed")
            end
        end
    end
end

local function build(c, all)
    while queue.size(c) >= (all and 1 or c.flush_at) do
        queue.build(c)
        storage.save(c)
        c.last_build = c.now()
    end
end
local function add_crumb(c, crumb)
    table.insert(c.trail, crumb)
    if #c.trail > 100 then
        table.remove(c.trail, 1)
    end
end

function methods.screen(c, name)
    local length = type(name) == "string" and json.length(name)
    if not length or length == 0 then
        c.warn("invalid screen name")
        return
    end
    if length > 200 then
        c.warn("screen name truncated to 200 code points")
        name = wire.cut_codepoints(name, 200)
    end
    c.screen_name = name
    if not c.out then
        add_crumb(c, { t = c.now(), kind = "screen", message = name })
    end
end

local function set_session(c, session, now)
    if session ~= c.session and c.on_session then
        pcall(c.on_session, session)
    end
    c.session, c.last_event = session, now
end

local function event_session(c, now)
    if now - c.last_event > 1800000 then
        return c.uuid()
    end
    return c.session
end

local function submit(c, event)
    queue.push(c, event)
    storage.append(c, event)
    if queue.size(c) >= c.flush_at then
        build(c, false)
        pump(c)
    end
end

local function enqueue(c, name, caller, opts, report, group_set)
    local now = c.now()
    local session = event_session(c, now)
    local automatic = wire.merge(nil, c.auto)
    automatic["$screen_name"] = c.screen_name
    local recovering = report and c.recovering
    local groups = recovering and c.previous_groups or c.state.groups
    if next(groups) then
        automatic["$groups"] = wire.merge(nil, groups)
    end
    if not recovering and session ~= c.marked then
        automatic["$session_start"] = true
    end
    local props
    if report then
        props = errors.props(c, report, session, now, automatic)
        if not props then
            return
        end
    else
        props = wire.merge(c.state.super, automatic, session, caller)
        local reason = validate.event(name, props, group_set)
        if reason then
            c.warn(reason)
            return
        end
    end
    local event_time = recovering and recovering.time or now
    local days = ttl.for_event(c.ttl, name, opts and opts.ttl, event_time, c.warn)
    if c.out then
        return
    end
    local event = wire.event(name, event_time, c.state.distinct_id, json.decode(json.encode(props)), days)
    local crumb = { t = now, kind = "event", message = name, data = caller }
    local encoded = json.encode(crumb)
    if #encoded > 2048 then
        crumb.data = nil
    else
        crumb = json.decode(encoded)
    end
    if not recovering then
        set_session(c, session, now)
    end
    add_crumb(c, crumb)
    submit(c, event)
    if not recovering then
        c.marked = session
    end
    return true
end

local perf_keys =
    { "$platform", "$os", "$os_version", "$app_version", "$device_model", "$release", "$update_id", "$environment" }
local function perf(c, name, fields, caller, summary)
    if c.out then
        return
    end
    local props = json.object()
    for _, key in ipairs(perf_keys) do
        props[key] = c.auto[key]
    end
    local now = c.now()
    if not summary then
        props["$session_id"] = event_session(c, now)
        if props["$session_id"] ~= c.marked then
            props["$session_start"] = true
        end
    end
    if caller ~= nil then
        if not json.is_object(caller) then
            c.warn("properties must be an object")
            return
        end
        for key, value in pairs(caller) do
            if type(key) == "string" and key:sub(1, 1) == "$" then
                c.warn("timing properties cannot start with $")
                return
            end
            props[key] = value
        end
    end
    for key, value in pairs(fields) do
        props[key] = value
    end
    local reason = validate.properties(props)
    if reason then
        c.warn(reason)
        return
    end
    local days = ttl.for_event(c.ttl, name, nil, now, c.warn)
    local event = wire.event(name, now, c.state.distinct_id, json.decode(json.encode(props)), days)
    if not summary then
        set_session(c, props["$session_id"], now)
    end
    submit(c, event)
    if not summary then
        c.marked = props["$session_id"]
    end
end

local sampled = { screen_load = true, frames = true, network = true }
function methods._measures(c, kind)
    return not c.out
        and type(c.monotonic_ms) == "function"
        and c.performance[kind] ~= false
        and (not sampled[kind] or c.state.sample < c.performance_sample_rate)
end

local function checked_duration(c, kind, ms)
    if type(ms) == "number" and ms < math.huge and ms > -math.huge then
        ms = wire.round(ms)
        if ms >= 0 then
            return ms
        end
    end
    c.warn("invalid duration for " .. kind)
end

function methods._record_app_start(c, ms, kind)
    if not methods._measures(c, "app_start") then
        return
    end
    if kind ~= "cold" and kind ~= "warm" then
        c.warn("invalid app start kind")
        return
    end
    ms = checked_duration(c, "app_start", ms)
    if ms and ms <= 60000 then
        perf(c, "$app_start", { ["$duration_ms"] = ms, ["$start_kind"] = kind })
    end
end

function methods._record_screen_load(c, ms)
    if not c.screen_name or not methods._measures(c, "screen_load") then
        return
    end
    ms = checked_duration(c, "screen_load", ms)
    if not ms or ms > 60000 then
        return
    end
    local times, now = c.screen_load_times, c.monotonic_ms()
    while times[1] and now - times[1] >= 60000 do
        table.remove(times, 1)
    end
    if #times < 60 then
        times[#times + 1] = now
        perf(c, "$screen_load", { ["$duration_ms"] = ms, ["$screen_name"] = c.screen_name })
    end
end

function methods._record_hang(c, ms)
    if not methods._measures(c, "hangs") then
        return
    end
    ms = checked_duration(c, "hangs", ms)
    if not ms or ms < c.hang_threshold_ms then
        return
    end
    local now = c.monotonic_ms()
    if not c.last_hang or now - c.last_hang >= 10000 then
        c.last_hang = now
        perf(c, "$hang", { ["$duration_ms"] = ms, ["$screen_name"] = c.screen_name })
    end
end

local function pair_key(endpoint, method)
    return #endpoint .. ":" .. endpoint .. method
end

local function record(c, kind, ms, name, method, status)
    if not methods._measures(c, kind) then
        return
    end
    local index = wire.bucket(wire[kind], ms)
    if not index then
        c.warn("invalid duration for " .. kind)
        return
    end
    local call = kind == "network"
    if call then
        if status ~= nil and type(status) ~= "number" then
            c.warn("invalid network status")
            return
        end
        method = method:upper()
    end
    local w = c.window
    if not w then
        w = { start = c.monotonic_ms(), frames = { count = 0, groups = {} }, network = { count = 0, groups = {} } }
        c.window = w
    end
    local data = w[kind]
    local key = call and pair_key(name, method) or name
    if not data.groups[key] and data.count >= (call and 50 or 10) then
        name, method = "other", "OTHER"
        key = call and pair_key(name, method) or name
    end
    local fields = data.groups[key]
    if not fields then
        fields = { ["$buckets"] = json.array() }
        for i = 1, 16 do
            fields["$buckets"][i] = 0
        end
        if call then
            fields["$endpoint"], fields["$method"], fields["$failed"] = name, method, 0
        else
            fields["$scene"] = name
        end
        data.groups[key] = fields
        data.count = data.count + 1
    end
    local buckets = fields["$buckets"]
    buckets[index] = buckets[index] + 1
    if call and (status == nil or status >= 500) then
        fields["$failed"] = fields["$failed"] + 1
    end
end

function methods._record_frame(c, ms)
    record(c, "frames", ms, c.screen_name or "unknown")
end

function methods._measure_call(c, url, method, ms, status)
    if not methods._measures(c, "network") then
        return
    end
    local name = wire.endpoint_name(url)
    if not name then
        c.warn("invalid network URL")
        return
    end
    if name:sub(1, #c.network_prefix) == c.network_prefix then
        return
    end
    if type(method) ~= "string" or method == "" then
        c.warn("invalid network method")
        return
    end
    if c.network_name then
        local ok, result = pcall(c.network_name, url, method, name)
        if ok and result == nil then
            return
        elseif ok and type(result) == "string" then
            name = result
        else
            c.warn("network_name failed or returned an invalid name")
        end
    end
    methods._record_call(c, name, method, ms, status)
end

function methods._record_call(c, endpoint, method, ms, status)
    record(c, "network", ms, endpoint, method, status)
end

local function end_window(c)
    local w = c.window
    if not w then
        return
    end
    c.window = nil
    for _, fields in pairs(w.frames.groups) do
        perf(c, "$frame_stats", fields, nil, true)
    end
    for _, fields in pairs(w.network.groups) do
        perf(c, "$network_stats", fields, nil, true)
    end
end

function methods.time(c, name)
    if c.out then
        return
    end
    if not c.monotonic_ms then
        if not c.warned_clock then
            c.warned_clock = true
            c.warn("custom timings need clock.monotonic_ms")
        end
        return
    end
    local reason = validate.name(name)
    if reason then
        c.warn(reason)
        return
    end
    local start = c.monotonic_ms()
    if c.timers[name] then
        c.warn("timer already running, restarting")
    elseif c.timer_count >= 100 then
        c.warn("too many running timers")
        return
    else
        c.timer_count = c.timer_count + 1
    end
    c.timers[name] = start
end

function methods.time_end(c, name, props)
    if c.out or not c.monotonic_ms then
        return
    end
    local start = c.timers[name]
    if not start then
        c.warn("timer not running")
        return
    end
    c.timers[name], c.timer_count = nil, c.timer_count - 1
    local duration = wire.round(c.monotonic_ms() - start)
    if duration < 0 then
        c.warn("negative timing duration")
        return
    end
    if duration > 86400000 then
        c.warn("timing exceeds one day")
        return
    end
    perf(c, "$timing", { ["$name"] = name, ["$duration_ms"] = duration }, props)
end

function methods.track(c, name, props, opts)
    if c.out then
        return
    end
    if props == nil then
        props = json.object()
    elseif not json.is_object(props) then
        c.warn("properties must be an object")
        return
    end
    enqueue(c, name, validate.filter_props(props, c.warn), opts)
end
function methods.capture_error(c, err, context, trace)
    if c.out or c.capturing then
        return
    end
    c.capturing = true
    local ok, p = pcall(errors.report, c, err, context, trace)
    c.capturing = false
    if not ok then
        c.warn("invalid error report or before_send failure")
    elseif p and not c.out then
        enqueue(c, "$error", nil, nil, p)
    end
end
function methods.flush(c, done)
    if done then
        table.insert(c.callbacks, done)
    end
    build(c, true)
    pump(c)
end
function methods.close(c)
    end_window(c)
    methods.flush(c)
    if c.save_at then
        storage.save(c)
    end
end
function methods.update(c)
    if c.window and wire.round(c.monotonic_ms() - c.window.start) >= 60000 then
        end_window(c)
    end
    local now = c.now()
    if c.on_alive then
        pcall(c.on_alive, now)
    end
    if c.flight and now >= c.flight.deadline then
        finish(c, c.flight, nil)
    end
    build(c, now - c.last_build >= c.interval)
    if c.save_at and now >= c.save_at then
        storage.save(c)
    end
    pump(c)
end
function methods.has_opted_out(c)
    return c.out == true
end
function methods.get_distinct_id(c)
    return c.state.distinct_id
end
function methods.identify(c, id)
    if c.out then
        return
    end
    if type(id) ~= "string" or id == "" or not json.length(id) then
        c.warn("identify needs a user id")
        return
    end
    local s = c.state
    if id == s.distinct_id then
        return
    end
    s.distinct_id = id
    storage.save(c)
    methods.track(c, "$identify", { ["$anon_distinct_id"] = s.anon })
end
function methods.group(c, kind, id, props)
    if c.out then
        return
    end
    if type(kind) ~= "string" or #kind > 40 or not kind:match("^[a-z0-9_]+$") then
        c.warn("invalid group type")
        return
    end
    local groups = c.state.groups
    local old = groups[kind]
    if id == nil or id == json.null then
        if old then
            groups[kind] = nil
            storage.save(c)
        end
        return
    end
    local length = type(id) == "string" and json.length(id)
    if not length or length < 1 or length > 255 then
        c.warn("invalid group id")
        return
    end
    if not old then
        local count = 0
        for _ in pairs(groups) do
            count = count + 1
        end
        if count >= 5 then
            c.warn("at most five group types are allowed")
            return
        end
    end
    local fields
    if props ~= nil then
        if not json.is_object(props) then
            c.warn("group properties must be an object")
            return
        end
        fields = { ["$group_type"] = kind, ["$group_id"] = id, ["$set"] = props }
        local reason = validate.properties(fields)
        if reason then
            c.warn(reason)
            return
        end
    end
    groups[kind] = id
    if fields and not enqueue(c, "$group_set", fields, nil, nil, true) then
        groups[kind] = old
        return
    end
    storage.save(c)
end
local function user_update(c, name, props)
    if c.out then
        return
    end
    if not json.is_object(props) then
        c.warn("properties must be an object")
        return
    end
    methods.track(c, name, { [name] = props })
end
function methods.set_user_properties(c, props)
    user_update(c, "$set", props)
end
function methods.set_once(c, props)
    user_update(c, "$set_once", props)
end
function methods.increment(c, name, by)
    if c.out then
        return
    end
    if by == nil then
        by = 1
    end
    if type(name) ~= "string" or type(by) ~= "number" then
        c.warn("invalid increment")
        return
    end
    user_update(c, "$add", { [name] = by })
end
function methods.register(c, props)
    if c.out then
        return
    end
    props = props or {}
    assert(json.is_object(props))
    local merged = wire.merge(c.state.super, nil, nil, validate.filter_props(props, c.warn))
    local reason = validate.event("register", merged)
    if reason then
        c.warn(reason)
        return
    end
    c.state.super = json.decode(json.encode(merged))
    storage.save(c)
end
function methods.reset(c)
    local id, session, now = c.uuid(), c.uuid(), c.now()
    local s = c.state
    s.groups = json.object()
    s.distinct_id, s.anon, s.super = id, id, json.object()
    set_session(c, session, now)
    c.trail = json.array()
    storage.save(c)
end
local function wipe(c)
    local s = c.state
    s.queue, s.outbox, s.dropped = json.array(), json.array(), 0
    queue.restore(c, s)
end
function methods.opt_out(c)
    c.window = nil
    c.timers, c.timer_count = {}, 0
    c.out, c.state.opted_out, c.trail = true, true, json.array()
    wipe(c)
    storage.save(c)
end
function methods.opt_in(c)
    c.out, c.state.opted_out, c.trail = false, false, json.array()
    storage.save(c)
end

M.api = {}
for name, fn in pairs(methods) do
    M.api[name] = function(c, ...)
        if c.invalid_endpoint then
            return
        end
        local ok, value = pcall(fn, c, ...)
        if ok then
            return value
        end
        c.warn(name .. " failed")
    end
end

local function configure(c, key, o, endpoint)
    c.network_prefix = wire.endpoint_name(endpoint .. "/v1/")
    if type(o.network_name) == "function" then
        c.network_name = o.network_name
    elseif o.network_name ~= nil then
        c.warn("network_name must be a function")
    end
    c.url = wire.url(endpoint, key)
    local function setting(name, default, low, high, fractional)
        local n = o[name]
        if n == nil then
            return default
        end
        if type(n) ~= "number" or n ~= n then
            c.warn("invalid " .. name)
            return default
        end
        local result = math.max(low, math.min(high, fractional and n or math.floor(n)))
        if result ~= n then
            c.warn("clamped " .. name)
        end
        return result
    end
    c.performance = o.performance
    if c.performance ~= nil and type(c.performance) ~= "table" then
        c.warn("invalid performance")
        c.performance = nil
    end
    c.performance = c.performance or {}
    c.performance_sample_rate = setting("performance_sample_rate", 1, 0, 1, true)
    c.hang_threshold_ms = setting("hang_threshold_ms", 500, 250, 86400000)
    c.screen_load_times = {}
    c.flush_at = setting("flush_at", 50, 1, 500)
    c.interval = setting("flush_interval_ms", 10000, 1000, 600000)
    c.max_queued_events = setting("max_queued_events", 10000, 100, 100000)
    c.timeout = o._request_timeout_ms or 30000
    c.sdk_name = o._sdk_name
    c.now = function()
        return math.floor(o.clock.now_ms())
    end
    c.monotonic_ms = o.clock.monotonic_ms
    c.timers, c.timer_count = {}, 0
    c.last_build = c.now()
    c.bytes = random_source(o.random, c.last_build)
    c.send = o.transport and o.transport.send
    c.storage = o.storage
    c.uuid = function()
        return uuid(c.bytes)
    end
    c.ttl = ttl.valid(o.ttl, c.last_build, c.warn)
    storage.load(c, key)
    local s = c.state
    s.groups = s.groups or json.object()
    c.previous_groups = wire.merge(nil, s.groups)
    local fresh = not s.distinct_id
    c.out = s.opted_out
    if c.out == nil then
        c.out = o.opt_out_by_default == true
    end
    if c.out then
        wipe(c)
    end
    s.distinct_id = s.distinct_id or (s.queue[1] and s.queue[1].distinct_id) or c.uuid()
    s.anon = s.anon or s.distinct_id
    s.super = validate.filter_props(s.super or {})
    local valid_sample = type(s.sample) == "number" and s.sample >= 0 and s.sample < 1
    if not valid_sample then
        local b1, b2, b3, b4 = c.bytes(4):byte(1, 4)
        s.sample = (((b1 * 256 + b2) * 256 + b3) * 256 + b4) / 2 ^ 32
    end
    if fresh or c.out or not valid_sample then
        storage.save(c)
    end
    c.session, c.last_event, c.trail = c.uuid(), c.last_build, json.array()
    c.auto = auto(o)
    c.error_options = o
    c.limiter = { keys = {}, count = 0, sequence = 0 }
end
function M.new(key, options)
    local o = type(options) == "table" and options or {}
    local c = setmetatable({ callbacks = {} }, { __index = M.api })
    c.warn = function(message)
        local line = message:match("^duckpanel: ") and message or "duckpanel: " .. message
        pcall(o.logger or print, line)
    end
    local endpoint = wire.resolve_endpoint(o.endpoint, c.warn)
    if not endpoint then
        c.invalid_endpoint = true
        return c
    end
    if not pcall(configure, c, key, o, endpoint) then
        c.warn("initialization failed")
    end
    return c
end
return M
