local hooks = require("duckpanel_defold.hooks")
local core = require("duckpanel.init")
local services = require("duckpanel_defold.services")
local storage = require("duckpanel.storage")
local M = { track = core.track, flush = core.flush, update = core.update, final = core.close }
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
    o.clock = services.clock
    o.transport = services.transport
    o.storage = services.storage(o.platform == "web")
    -- Core's default random source seeds math.random from the supplied clock.
    local client = core.init(key, o)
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
        hooks.install(client, o)
    end
    return client
end

return M
