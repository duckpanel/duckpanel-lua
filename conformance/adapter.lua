local sdk = require("duckpanel")

local hello = [[
{"hello":{"sdk":"%s","version":"%s","contract":"1.3",
"capabilities":["storage","exceptions","instances","await_flush","sync_storage",
"network","app_start","screen_load","hangs","frames","native_frames","previous_run","release_on_events",
"screen_on_events","session_start","groups"],
"skips":{
"C-PLAT-1":"Plain Lua has no device metadata API.",
"C-PLAT-5":"Plain Lua has no project version unless supplied by the host.",
"C-PLAT-8":"Lifecycle notifications belong to the host engine.",
"C-PLAT-9":"Plain Lua has no page lifecycle or beacon API.",
"C-PLAT-10":"Pure Lua provides no gzip compressor.",
"C-PLAT-11":"Uncaught error hooks belong to the host engine.",
"C-PLAT-12":"Plain Lua provides no console hook.",
"C-PLAT-13":"Plain Lua provides no browser or editor development signal."
}}}
]]
local line = string.format(hello, sdk.name, sdk.version)
print((line:gsub("\n", "")))

local json = require("duckpanel.json")
local ttl = require("duckpanel.ttl")
local socket = require("socket")
local parse = require("socket.url").parse
local poll = require("posix.poll").poll
io.stdout:setvbuf("line")
io.stdout:flush()

local function reply(message)
    io.write(json.encode(message), "\n")
end

-- The module also uses print for warnings before init.
_G.print = function(message)
    reply({ warning = message })
end

-- Stand in for Defold's crash API across adapter launches.
local crash = require("duckpanel_defold.crash")
local state_dir = os.getenv("DUCKPANEL_CONFORMANCE_STATE_DIR")
local crash_path = state_dir .. "/defold-crash.json"
local api, fields = {}, {}
local previous

function api.set_user_field(i, value)
    fields[tostring(i)] = value
end

function api.load_previous()
    local file = io.open(crash_path, "r")
    if file then
        local data = file:read("*a")
        file:close()
        previous = json.decode(data)
        return 1
    end
end

for _, key in ipairs({ "signum", "backtrace", "modules", "extra_data" }) do
    api["get_" .. key] = function()
        return previous[key]
    end
end

function api.get_user_field(_, i)
    return previous.fields[tostring(i)] or ""
end

function api.release()
    previous = nil
    assert(os.remove(crash_path))
end

local function write_crash()
    local data = json.encode({
        signum = 11,
        fields = fields,
        modules = {
            { name = "libgame.so", address = "0x7103000000" },
            { name = "libsystem.so", address = "0x7f00000000" },
        },
        backtrace = { "0x710300213c", "0x7103004010", "0x7f00001020" },
        extra_data = [[
0   libgame.so     0x000000710300213c Update + 12
1   libgame.so     0x0000007103004010 GameLoop + 16
2   libsystem.so   0x0000007f00001020 Run + 32
]],
    })
    local file = assert(io.open(crash_path, "w"))
    assert(file:write(data))
    assert(file:close())
end

local mono = 0
local client, pending
local function send(url, headers, body, done)
    -- A new send supersedes a timed-out or cancelled request.
    if pending then
        pending.conn:close()
        pending = nil
    end
    local u = parse(url)
    local conn = socket.connect(u.host, tonumber(u.port))
    if not conn then
        return done(nil)
    end
    local request = table.concat({
        "POST " .. u.path .. "?" .. u.query .. " HTTP/1.1",
        "Host: " .. u.authority,
        "Content-Type: " .. headers["Content-Type"],
        "Content-Length: " .. #body,
        "Connection: close",
        "",
        body,
    }, "\r\n")
    if not conn:send(request) then
        conn:close()
        return done(nil)
    end
    conn:settimeout(0)
    pending = { conn = conn, done = done, prefix = "" }
end

local function update()
    local p = pending
    if p then
        local status, err, partial = p.conn:receive("*l", p.prefix)
        if err == "timeout" then
            p.prefix = partial
        else
            pending = nil
            p.conn:close()
            local code = status and status:match("^HTTP/%S+ (%d+)")
            p.done(tonumber(code))
        end
    end
    if client then
        client:update()
    end
end

local function execute(c)
    local cmd = c.cmd
    if cmd == "init" then
        local o = c.options or {}
        if o.network_name == "test" then
            o.network_name = function(url, _, name)
                if url:find("/drop/", 1, true) then
                    return nil
                elseif url:find("/rename/", 1, true) then
                    return "renamed"
                end
                return name
            end
        end
        o.storage = sdk.io_storage(state_dir)
        o.clock = {
            now_ms = function()
                return socket.gettime() * 1000
            end,
            monotonic_ms = function()
                return mono
            end,
        }
        o.transport = { send = send }
        client = sdk.init(c.key, o)
        if client and client.error_options then
            crash.report_previous(client, api)
        end
    elseif cmd == "crash" then
        write_crash()
    elseif cmd == "endpoint_name" then
        return sdk.endpoint_name(c.url)
    elseif cmd == "perf_start" then
        client:_record_app_start(c.duration_ms, c.kind)
    elseif cmd == "perf_screen" then
        client:_record_screen_load(c.duration_ms)
    elseif cmd == "perf_hang" then
        client:_record_hang(c.duration_ms)
    elseif cmd == "perf_frames" then
        for _, ms in ipairs(c.durations_ms) do
            client:_record_frame(ms)
        end
    elseif cmd == "perf_calls" then
        for _, call in ipairs(c.calls) do
            client:_measure_call(call.url, call.method, call.duration_ms, call.status)
        end
    elseif cmd == "endpoint" then
        return sdk.resolve_endpoint(c.endpoint)
    elseif cmd == "track" then
        sdk.track(c.event, c.props, c.options)
    elseif cmd == "group" then
        sdk.group(c.type, c.group_id, c.props)
    elseif cmd == "identify" then
        sdk.identify(c.user_id)
    elseif cmd == "set" then
        sdk.set_user_properties(c.props)
    elseif cmd == "set_once" or cmd == "register" then
        sdk[cmd](c.props)
    elseif cmd == "add" then
        for k, v in pairs(c.props) do
            sdk.increment(k, v)
        end
    elseif cmd == "reset" or cmd == "opt_out" or cmd == "opt_in" or cmd == "has_opted_out" then
        return sdk[cmd]()
    elseif cmd == "capture_error" then
        if c.unhandled == true then
            pcall(sdk.wrap(function()
                error(c.message, 0)
            end))
        else
            sdk.capture_error(c.message, c.context)
        end
    elseif cmd == "clock" then
        mono = mono + c.advance_ms
        update()
    elseif cmd == "screen" then
        sdk.screen(c.name)
        crash.remember_screen(api, client and client.screen_name)
    elseif cmd == "route" then
        sdk.screen(sdk.route_name(c.path))
        crash.remember_screen(api, client and client.screen_name)
    elseif cmd == "route_name" then
        return sdk.route_name(c.route)
    elseif cmd == "time" then
        sdk.time(c.name)
    elseif cmd == "time_end" then
        sdk.time_end(c.name, c.props)
    elseif cmd == "flush" or cmd == "background" or cmd == "close" then
        local finished = false
        sdk.flush(function()
            finished = true
        end)
        while client and not finished do
            socket.sleep(0.01)
            update()
        end
        if cmd == "close" then
            sdk.close()
        end
    elseif cmd == "ttl_days" then
        return ttl.days(c.ttl, c.time_ms)
    else
        error("unknown command: " .. cmd)
    end
end

local stdin = { [0] = { events = { IN = true } } }
while true do
    update()
    if poll(stdin, 10) > 0 then
        local input = io.read("*l")
        if not input then
            break
        end
        local c = json.decode(input)
        local ok, value = pcall(execute, c)
        if ok then
            if value == nil then
                value = json.null
            end
            reply({ id = c.id, ok = true, value = value })
        else
            reply({ id = c.id, ok = false, error = tostring(value) })
        end
        if ok and c.cmd == "crash" then
            os.exit(0)
        elseif c.cmd == "close" then
            break
        end
    end
end
