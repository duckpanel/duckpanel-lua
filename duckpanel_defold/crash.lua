local json = require("duckpanel.json")
local M = {}

local function call(fn, ...)
    if type(fn) == "function" then
        local ok, value = pcall(fn, ...)
        if ok then
            return value
        end
    end
    return nil
end

local function address(s)
    if type(s) ~= "string" then
        return
    end
    s = s:gsub("^0[xX]", "")
    if #s <= 16 and s:match("^%x+$") then
        return "0x" .. s:lower():gsub("^0+(%x)", "%1"), string.rep("0", 16 - #s) .. s:lower()
    end
end

local function symbols(extra)
    local names = {}
    for line in (extra or ""):gmatch("[^\r\n]+") do
        local hex, name = line:match("^%s*%d+%s+%S+%s+0x(%x+)%s+(.-)%s+%+%s+%d+%s*$")
        if not hex then
            name, hex = line:match("%((.-)%+0x%x+%)%s*%[0x(%x+)%]")
        end
        local addr = address(hex)
        if addr and name ~= "" then
            names[addr] = name
        end
    end
    return names
end

local function array(t)
    if type(t) ~= "table" or #t == 0 then
        return false
    end
    local count = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k > #t or k % 1 ~= 0 then
            return false
        end
        count = count + 1
    end
    return count == #t
end

local handlers = { _sigtramp = true, __restore_rt = true, __kernel_rt_sigreturn = true }
local function native(stack, modules, extra)
    if not array(stack) or not array(modules) or (extra ~= nil and type(extra) ~= "string") then
        return
    end
    local images = {}
    for _, m in ipairs(modules) do
        if type(m) ~= "table" or type(m.name) ~= "string" then
            return
        end
        local name = m.name:match("[^/\\]+$")
        local base, key = address(m.address)
        if not name or not base then
            return
        end
        table.insert(images, { name = name, base = base, key = key })
    end
    local names = symbols(extra)
    local frames, used, indices = json.array(), json.array(), {}
    local trimmed, skipped = false, false
    for _, s in ipairs(stack) do
        local addr, key = address(s)
        if not addr then
            return
        end
        local upper = key:sub(1, 4)
        if upper ~= "0000" and upper ~= "ffff" then
            skipped = true
        else
            local best
            for _, image in ipairs(images) do
                if image.key <= key and (not best or image.key > best.key) then
                    best = image
                end
            end
            if not best then
                return
            end
            local name = names[addr]
            if not trimmed and handlers[name] then
                frames, used, indices = json.array(), json.array(), {}
                trimmed = true
            else
                if not indices[best] then
                    indices[best] = #used
                    table.insert(used, { name = best.name, base = best.base })
                end
                table.insert(frames, { kind = "native", addr = addr, module = indices[best], ["function"] = name })
            end
        end
    end
    if #frames > 0 then
        return frames, used, skipped
    end
    return nil, nil, skipped
end

function M.native(api, handle)
    if type(api) == "table" then
        return native(call(api.get_backtrace, handle), call(api.get_modules, handle), call(api.get_extra_data, handle))
    end
end

-- Defold keeps 32 user fields of at most 255 bytes; the SDK uses the last six.
-- A value that does not fit is saved as "" and left out of the report.
local ALIVE, ENVIRONMENT = 26, 27
local RELEASE, VERSION, SESSION, SCREEN = 28, 29, 30, 31
local function remember(api, index, value)
    if type(api) == "table" then
        call(api.set_user_field, index, type(value) == "string" and #value <= 255 and value or "")
    end
end

local function saved(api, handle, index)
    local value = call(api.get_user_field, handle, index)
    return type(value) == "string" and value ~= "" and value or nil
end

function M.remember_screen(api, name)
    remember(api, SCREEN, name)
end

function M.remember_run(api, client)
    local last = client.now()
    remember(api, ALIVE, string.format("%.0f", last))
    remember(api, ENVIRONMENT, client.error_options and client.error_options.environment or "production")
    client.on_alive = function(now)
        if now < last or now - last >= 500 then
            remember(api, ALIVE, string.format("%.0f", now))
            last = now
        end
    end
    remember(api, RELEASE, client.error_options and client.error_options.release)
    remember(api, VERSION, client.auto and client.auto["$app_version"])
    remember(api, SESSION, client.session)
    client.on_session = function(session)
        remember(api, SESSION, session)
    end
end

function M.app_trace(trace)
    local rows = {}
    for row in (trace or ""):gmatch("[^\r\n]+") do
        if not row:find("duckpanel_defold[/\\]") then
            table.insert(rows, row)
        end
    end
    return table.concat(rows, "\n")
end

local function report_crash(client, api, handle)
    local signal = call(api.get_signum, handle)
    local stack = call(api.get_backtrace, handle)
    local extra = call(api.get_extra_data, handle)
    local alive = saved(api, handle, ALIVE)
    local time = alive and alive:match("^%d+$") and tonumber(alive)
    local environment = saved(api, handle, ENVIRONMENT)
    local screen = saved(api, handle, SCREEN)
    local release = saved(api, handle, RELEASE)
    local frames, modules, skipped = native(stack, call(api.get_modules, handle), extra)
    if type(signal) ~= "number" then
        signal = nil
    end
    if type(extra) ~= "string" then
        extra = nil
    end
    local context = { signal = signal, backtrace = type(stack) == "table" and stack or nil, extra_data = extra }
    -- Mark only this synchronous report fatal, before the game's filter sees it.
    local options = client.error_options
    local previous = options.before_send
    options.before_send = function(report)
        report["$mechanism"] = "signal"
        report["$environment"] = environment
        report["$update_id"] = nil
        report["$fatal"] = true
        report["$error_type"] = "NativeCrash"
        report["$screen_name"], report["$release"], report["$trail"] = screen, release, json.array()
        if frames then
            if skipped then
                client.warn("previous crash has unreadable native addresses")
            end
            report["$frames"], report["$modules"] = frames, modules
        else
            client.warn("previous crash has no readable native stack")
        end
        if previous then
            return previous(report)
        end
        return report
    end
    local message = signal and ("Signal " .. tostring(signal)) or "Native crash"
    client.recovering = {
        time = time and time > 0 and time < math.huge and time or nil,
        app_version = saved(api, handle, VERSION),
        session_id = saved(api, handle, SESSION),
    }
    local ok, err = pcall(client.capture_error, client, message, context, M.app_trace(extra))
    options.before_send, client.recovering = previous, nil
    if not ok then
        error(err)
    end
end

function M.report_previous(client, api)
    if type(api) ~= "table" then
        return
    end
    local ok, handle = true, nil
    if type(api.load_previous) == "function" then
        ok, handle = pcall(api.load_previous)
    end
    if not ok or (handle ~= nil and type(handle) ~= "number") then
        client.warn("cannot read previous crash")
    elseif handle then
        if not client:has_opted_out() and not pcall(report_crash, client, api, handle) then
            client.warn("cannot read previous crash")
        end
        call(api.release, handle)
    end
    M.remember_screen(api, "")
    M.remember_run(api, client)
end
return M
