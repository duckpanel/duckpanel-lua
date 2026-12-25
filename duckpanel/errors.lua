local json = require("duckpanel.json")
local wire = require("duckpanel.wire")
local M = {}

local function cut(s, n)
    while #s > n and s:byte(n + 1) >= 128 and s:byte(n + 1) < 192 do
        n = n - 1
    end
    return s:sub(1, n)
end

local function frame_file(file)
    local scheme = file:match("^(%a+):")
    scheme = scheme and scheme:lower()
    if scheme == "http" or scheme == "https" then
        return file
    end
    local path = file:match("^[^?#]*"):gsub("\\", "/")
    local last = path:match("([^/]+)$")
    if not last or last == ".." then
        return nil
    end
    if
        scheme == "file"
        or path:sub(1, 3) == "..."
        or path:match("^/")
        or path:match("^%a:/")
        or ("/" .. path):find("/../", 1, true)
    then
        return "/" .. last
    end
    return file
end

local function message(err)
    if type(err) ~= "string" then
        return tostring(err)
    end
    return (
        err:gsub("^([^\r\n]-)(:%d+: )", function(file, position)
            return (frame_file(file) or "?") .. position
        end)
    )
end

local function frames(trace)
    local result = json.array()
    for row in trace:gmatch("[^\r\n]+") do
        local file, line, desc = row:match("^%s*(.-):(%d+):%s*(.*)$")
        if file then
            local path = "/" .. file:gsub("\\", "/")
            local app = not path:find("/duckpanel/", 1, true)
            if app or #result > 0 then
                local name = desc:match("'([^']+)'") or desc:gsub("^in ", "")
                local source, position = desc:match("^in function <(.+)(:%d+>)$")
                if source then
                    name = "function <" .. (frame_file(source) or "?") .. position
                end
                local number = tonumber(line)
                file = frame_file(file)
                table.insert(result, {
                    file = file and cut(file, 1024),
                    line = number >= 1 and number or nil,
                    ["function"] = cut(name, 1024),
                    in_app = app,
                })
                if #result == 100 then
                    break
                end
            end
        end
    end
    return result
end

local function evict(limiter, now)
    local oldest
    for key, state in pairs(limiter.keys) do
        if now - state[#state] >= 60000 then
            limiter.keys[key] = nil
            limiter.count = limiter.count - 1
        elseif not oldest or state.seen < limiter.keys[oldest].seen then
            oldest = key
        end
    end
    if limiter.count >= 1000 then
        limiter.keys[oldest] = nil
        limiter.count = limiter.count - 1
    end
end

local function admit(limiter, p, now)
    local top = p["$frames"][1] or {}
    local key =
        json.encode({ p["$error_type"], p["$error_message"], top.file or "", top.line or 0, top["function"] or "" })
    local state = limiter.keys[key]
    if not state then
        if limiter.count >= 1000 then
            evict(limiter, now)
        end
        state = { suppressed = 0 }
        limiter.keys[key] = state
        limiter.count = limiter.count + 1
    end
    limiter.sequence = limiter.sequence + 1
    state.seen = limiter.sequence
    while state[1] and now - state[1] >= 60000 do
        table.remove(state, 1)
    end
    if #state >= 5 then
        state.suppressed = state.suppressed + 1
        return false
    end
    table.insert(state, now)
    p["$repeats"], state.suppressed = state.suppressed, 0
    return true
end

local function natives(p)
    local function address(value)
        return type(value) == "string" and #value <= 18 and value:match("^0x[0-9a-f]+$")
    end

    local old = p["$modules"]
    if type(old) ~= "table" or json.is_object(old) then
        old = {}
    end
    local stack, modules, indices = json.array(), json.array(), {}
    local size = 2
    for _, f in ipairs(p["$frames"]) do
        if f.kind == nil or f.kind == "text" then
            table.insert(stack, f)
        elseif f.kind == "native" and address(f.addr) then
            local i = f.module
            if type(i) == "number" and i >= 0 and i < #old and i % 1 == 0 then
                local m = old[i + 1]
                if
                    not indices[i]
                    and #modules < 50
                    and json.is_object(m)
                    and type(m.name) == "string"
                    and address(m.base)
                then
                    local entry = { name = cut(m.name, 400), base = m.base }
                    local bytes = #json.encode(entry)
                    local total = size + bytes + (#modules > 0 and 1 or 0)
                    if bytes <= 512 and total <= 16384 then
                        indices[i], size = #modules, total
                        table.insert(modules, entry)
                    end
                end
                if indices[i] then
                    f.module = indices[i]
                    table.insert(stack, f)
                end
            end
        end
    end
    p["$frames"], p["$modules"] = stack, #modules > 0 and modules or nil
end

local function normalize(p, edited)
    for _, key in ipairs({ "$error_type", "$release", "$debug_id", "$update_id", "$environment" }) do
        if p[key] then
            p[key] = cut(p[key], 1024)
        end
    end
    p["$error_message"] = cut(p["$error_message"], 8192)
    if not edited then
        return natives(p)
    end
    local stack, trail = json.array(), json.array()
    for _, f in ipairs(p["$frames"] or {}) do
        if f.in_app ~= false or #stack > 0 then
            for _, k in ipairs({ "file", "function" }) do
                if f[k] then
                    f[k] = cut(f[k], 1024)
                end
            end
            table.insert(stack, f)
            if #stack == 100 then
                break
            end
        end
    end
    local crumbs = p["$trail"] or {}
    for i = math.max(1, #crumbs - 99), #crumbs do
        local crumb = crumbs[i]
        if #json.encode(crumb) > 2048 then
            crumb.data = nil
        end
        if #json.encode(crumb) <= 2048 then
            table.insert(trail, crumb)
        end
    end
    p["$frames"], p["$trail"] = stack, trail
    if not json.is_object(p["$context"]) then
        p["$context"] = nil
    end
    natives(p)
end

-- Remove oldest crumbs, then deepest frames. Account for the comma when an element remains.
local function fit(p)
    local size = #json.encode(p)
    for _, k in ipairs({ "$trail", "$frames" }) do
        local list = p[k]
        while size > 65536 and #list > 0 do
            local item = table.remove(list, k == "$trail" and 1 or #list)
            size = size - #json.encode(item) - (#list > 0 and 1 or 0)
        end
    end
    if size > 65536 then
        p["$context"] = nil
    end
    natives(p)
    assert(#json.encode(p) <= 65536)
    return p
end

function M.report(c, err, context, trace)
    local handled = trace == nil
    local o = c.error_options
    local data = json.object()
    if type(context) == "string" then
        trace = context
    elseif context ~= nil then
        assert(json.is_object(context))
        for k, v in pairs(context) do
            if k ~= "traceback" then
                data[k] = v
            end
        end
        trace = context.traceback or trace
    end
    local p = {
        ["$error_type"] = "Error",
        ["$error_message"] = message(err),
        ["$screen_name"] = c.screen_name,
        ["$mechanism"] = "exception",
        ["$handled"] = handled,
        ["$fatal"] = false,
        ["$repeats"] = 0,
        ["$environment"] = o.environment or "production",
        ["$release"] = o.release,
        ["$debug_id"] = o.debug_id,
        ["$update_id"] = o.update_id,
        ["$frames"] = frames(trace or debug.traceback("", 2)),
        ["$trail"] = json.decode(json.encode(c.trail)),
    }
    if next(data) then
        local ok, encoded = pcall(json.encode, data)
        if ok then
            p["$context"] = json.decode(encoded)
        else
            c.warn("invalid error context ignored")
        end
    end
    normalize(p)
    if o.before_send then
        local trail = c.trail
        p = o.before_send(fit(p))
        -- A reset changes the current trail, not the previous crash's empty trail.
        local cancelled = c.recovering and c.recovering.cancelled
        if not p or c.out or cancelled or (not c.recovering and trail ~= c.trail) then
            return
        end
        p = json.decode(json.encode(p))
        normalize(p, true)
    end
    return p
end

function M.props(c, p, session, now, auto)
    if not admit(c.limiter, p, now) then
        return
    end
    -- Only the report carries release fields and the screen so before_send can remove them.
    local previous = c.recovering
    auto["$release"], auto["$update_id"], auto["$environment"] = nil, nil, nil
    auto["$screen_name"] = nil
    if previous then
        auto["$app_version"], session = previous.app_version, previous.session_id
    end
    local merged = wire.merge(c.state.super, auto, session, p)
    if #json.encode(merged) <= 65536 then
        return merged
    end
    return fit(wire.merge(nil, auto, session, p))
end
return M
