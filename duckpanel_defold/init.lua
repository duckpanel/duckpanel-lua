-- luacheck: globals msg hash
local clock = require("duckpanel_defold.clock")
local hooks = require("duckpanel_defold.hooks")
local record = require("duckpanel_defold.crash")
local core = require("duckpanel.init")
local services = require("duckpanel_defold.services")
local storage = require("duckpanel.storage")
local M = setmetatable({ final = core.close }, { __index = core })
local active, frames, resumed
local cold, warm, pending
local platforms = {
    Darwin = "macos",
    MacOS = "macos",
    iPhone = "ios",
    iOS = "ios",
    Android = "android",
    Windows = "windows",
    Linux = "linux",
    HTML5 = "web",
}

function M.init(key, options)
    local o = {}
    for k, v in pairs(options or {}) do
        o[k] = v
    end
    local info = sys.get_sys_info()
    o._sdk_name = "defold"
    o.platform = platforms[info.system_name] or "defold"
    o.os = o.platform
    o.os_version = info.system_version
    o.locale = info.language
    if o.locale and info.territory and info.territory ~= "" then
        o.locale = o.locale .. "-" .. info.territory:upper()
    end
    o.app_version = o.app_version or sys.get_config_string("project.version")
    if o.app_version == "" then
        o.app_version = nil
    end
    local wall = socket and socket.gettime
    local client
    local timer = clock.new(sys.get_config_number("engine.max_time_step", 0.5), wall, function(message)
        client.warn(message)
    end)
    o.clock = { now_ms = services.clock.now_ms, monotonic_ms = timer.now }
    o.transport = services.transport
    o.storage = services.storage(o.platform == "web")
    -- Core's default random source seeds math.random from the supplied clock.
    client = core.init(key, o)
    if o.platform == "web" then
        o.storage.append = function()
            storage.save(client)
            return true
        end
    end
    if client.auto and window and window.get_size then
        local width, height = window.get_size()
        client.auto["$screen"] = ("%dx%d"):format(width, height)
    end
    if client.error_options == o then
        active, frames, resumed = client, timer, false
        cold, warm, pending = { start = timer.now(), steps = 2 }, nil, nil
        if not wall then
            client.warn("socket unavailable, using frame dt only")
        end
        hooks.install(client, o, function(iconified)
            resumed = true
            if iconified then
                warm = { start = timer.now(), steps = 2 }
            end
        end)
    end
    return client
end

function M.http_request(url, method, callback, headers, post_data, options)
    local client, timer = active, frames
    local start = client and not client.out and timer.now()
    local function wrapped(...)
        if start and not client.out then
            local response = select(3, ...)
            pcall(function()
                local status = response and response.status
                if type(status) ~= "number" or status == 0 then
                    status = nil
                end
                client:_measure_call(url, method, timer.now() - start, status)
            end)
        end
        if callback then
            return callback(...)
        end
    end
    return http.request(url, method, wrapped, headers, post_data, options)
end

function M.screen(name)
    local result = core.screen(name)
    if crash then
        record.remember_screen(crash, active and active.screen_name)
    end
    return result
end

local function load_proxy(url, name)
    msg.post(url, "async_load")
    if active then
        M.screen(name)
        pending = { proxy = url, start = frames.now() }
    end
end

function M.load_proxy(url, name)
    if not pcall(load_proxy, url, name) and active then
        active.warn("cannot load proxy")
    end
end

local function on_message(id, sender)
    if pending and not pending.steps and id == hash("proxy_loaded") then
        local proxy = pending.proxy
        if sender.socket == proxy.socket and sender.path == proxy.path and sender.fragment == proxy.fragment then
            pending.steps = 2
        end
    end
end

function M.on_message(id, _, sender)
    if not pcall(on_message, id, sender) and active then
        active.warn("invalid proxy message")
    end
end

local function finished(timing)
    if timing and timing.steps then
        timing.steps = timing.steps - 1
        return timing.steps == 0
    end
end

function M.update(dt)
    if active then
        local ok, ms = pcall(frames.step, dt, resumed)
        resumed = false
        if not ok then
            active.warn("frame clock failed")
        elseif ms then
            active:_record_frame(ms)
            active:_record_hang(ms)
        end
        if finished(cold) then
            active:_record_app_start(frames.now() - cold.start, "cold")
            cold = nil
        end
        if finished(warm) then
            active:_record_app_start(frames.now() - warm.start, "warm")
            warm = nil
        end
        if finished(pending) then
            active:_record_screen_load(frames.now() - pending.start)
            pending = nil
        end
    end
    return core.update()
end

return M
