local M = {}

local function app_trace(trace)
    local rows = {}
    for row in (trace or ""):gmatch("[^\r\n]+") do
        if not row:find("duckpanel_defold[/\\]") then
            table.insert(rows, row)
        end
    end
    return table.concat(rows, "\n")
end

local function read_field(getter, handle)
    if type(getter) == "function" then
        local ok, value = pcall(getter, handle)
        if ok then
            return value
        end
    end
end

local function report_crash(client, api, handle)
    local signal = read_field(api.get_signum, handle)
    local extra = read_field(api.get_extra_data, handle)
    local context = { signal = signal, backtrace = read_field(api.get_backtrace, handle), extra_data = extra }
    -- Mark only this synchronous report fatal, before the game's filter sees it.
    local options = client.error_options
    local previous = options.before_send
    options.before_send = function(report)
        report["$mechanism"] = "signal"
        report["$fatal"] = true
        report["$error_type"] = "NativeCrash"
        if previous then
            return previous(report)
        end
        return report
    end
    client:capture_error(signal and ("Signal " .. tostring(signal)) or "Native crash", context, app_trace(extra))
    options.before_send = previous
end

function M.install(client, options, resume)
    if window and window.set_listener then
        local iconified = false
        window.set_listener(function(self, event, data)
            if event == window.WINDOW_EVENT_ICONFIED or event == window.WINDOW_EVENT_ICONIFIED then
                iconified = true
                client:close()
            elseif event == window.WINDOW_EVENT_FOCUS_LOST then
                client:close()
            elseif event == window.WINDOW_EVENT_FOCUS_GAINED or event == window.WINDOW_EVENT_DEICONIFIED then
                resume(iconified)
                iconified = false
            end
            if options.window_listener then
                options.window_listener(self, event, data)
            end
        end)
    end
    if options.capture_errors and sys.set_error_handler then
        sys.set_error_handler(function(source, message, trace)
            client:capture_error(message, nil, app_trace(trace))
            if options.previous_error_handler then
                options.previous_error_handler(source, message, trace)
            end
        end)
    end
    if crash and crash.load_previous then
        local handle = crash.load_previous()
        if handle then
            if not client:has_opted_out() then
                local ok = pcall(report_crash, client, crash, handle)
                if not ok then
                    client.warn("cannot read previous crash")
                end
            end
            crash.release(handle)
        end
    end
end

return M
