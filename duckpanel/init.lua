local client = require("duckpanel.client")
local M = { name = "lua", version = "0.1.0", new = client.new, io_storage = require("duckpanel.storage").io_storage }
M.DEFAULT_ENDPOINT = client.DEFAULT_ENDPOINT
M.resolve_endpoint = client.resolve_endpoint
local route_name = require("duckpanel.wire").route_name
function M.route_name(path)
    local ok, name = pcall(route_name, path)
    if ok then
        return name
    end
    pcall(print, "duckpanel: route_name failed")
end
local endpoint_name = require("duckpanel.wire").endpoint_name
function M.endpoint_name(url)
    local ok, name = pcall(endpoint_name, url)
    if ok then
        return name
    end
    pcall(print, "duckpanel: endpoint_name failed")
end
local default
function M.init(key, options)
    if default then
        default.warn("already initialized")
    else
        local instance = M.new(key, options)
        if instance.invalid_endpoint then
            return instance
        end
        default = instance
    end
    return default
end
for name in pairs(client.api) do
    M[name] = function(...)
        if default then
            return default[name](default, ...)
        end
        pcall(print, "duckpanel: initialize before " .. name)
    end
end
local function checked(ok, ...)
    if not ok then
        error((...), 0)
    end
    return ...
end
function M.wrap(fn)
    return function(...)
        local function report(err)
            if type(err) == "string" and (err == "interrupted!" or err:match(":%d+: interrupted!$")) then
                return err
            end
            M.capture_error(err, nil, debug.traceback("", 2))
            return err
        end
        return checked(xpcall(fn, report, ...))
    end
end
return M
