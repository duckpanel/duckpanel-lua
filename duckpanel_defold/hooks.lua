local record = require("duckpanel_defold.crash")
local M = {}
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
            client:capture_error(message, nil, record.app_trace(trace))
            if options.previous_error_handler then
                options.previous_error_handler(source, message, trace)
            end
        end)
    end
    if crash then
        record.report_previous(client, crash)
    end
end
return M
