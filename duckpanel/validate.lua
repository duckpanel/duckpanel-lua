local json = require("duckpanel.json")
local M = {}
local sdk_event = " is the SDK's own event name, ignored"
local reserved = {
    ["$error"] = " is reserved for error capture",
    ["$timing"] = sdk_event,
    ["$app_start"] = sdk_event,
    ["$screen_load"] = sdk_event,
    ["$web_vitals"] = sdk_event,
    ["$hang"] = sdk_event,
    ["$frame_stats"] = sdk_event,
    ["$network_stats"] = sdk_event,
}

function M.name(name)
    local length = type(name) == "string" and json.length(name)
    if not length or length < 1 or length > 255 then
        return "event name must contain 1 to 255 characters"
    end
end

function M.event(name, props)
    local reason = M.name(name)
    if reason then
        return reason
    end
    if reserved[name] then
        return name .. reserved[name]
    end
    return M.properties(props)
end

function M.properties(props)
    if not json.is_object(props) then
        return "properties must be an object"
    end
    local count = 0
    for k, v in pairs(props) do
        count = count + 1
        if count > 255 then
            return "more than 255 properties"
        end
        if type(k) ~= "string" or not json.length(k) then
            return "invalid property key"
        end
        local ok, value = pcall(json.encode, v, 3)
        if not ok then
            return "properties cannot be encoded as JSON within depth 3"
        end
        if #value > 8192 then
            return "property value exceeds 8192 bytes"
        end
    end
end

return M
