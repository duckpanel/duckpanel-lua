local json = require("duckpanel.json")
local M = { DEFAULT_ENDPOINT = "https://ingest.duckpanel.io" }

function M.round(x)
    local r = math.floor(x)
    if x - r >= 0.5 then
        r = r + 1
    end
    return r
end

M.frames = { 4, 8, 12, 17, 25, 33, 50, 75, 100, 150, 250, 400, 700, 1000, 2000 }
M.network = { 10, 25, 50, 100, 150, 250, 400, 600, 1000, 1500, 2500, 4000, 6000, 10000, 30000 }

function M.bucket(bounds, ms)
    if type(ms) ~= "number" then
        return
    end
    ms = M.round(ms)
    if not (ms >= 0 and ms < math.huge) then
        return
    end
    for i, bound in ipairs(bounds) do
        if ms <= bound then
            return i
        end
    end
    return 16
end

local hex = "[0-9A-Fa-f]"
local four = hex:rep(4)
local uuid = "^" .. four:rep(2) .. "-" .. (four .. "-"):rep(3) .. four:rep(3) .. "$"

function M.id_like(s)
    if s:match(uuid) then
        return true
    end
    return s:find("[0-9]") ~= nil
        and (
            not s:find("[^0-9]")
            or (#s >= 12 and not s:find("[^0-9A-Fa-f]"))
            or (#s >= 16 and not s:find("[^A-Za-z0-9_-]"))
        )
end

function M.route_name(path)
    if type(path) ~= "string" then
        return nil
    end
    path = path:match("^[^?#]*")
    if path == "" then
        return "/"
    end
    return (
        path:gsub("[^/]+", function(segment)
            if M.id_like(segment) then
                return "*"
            end
            return segment
        end)
    )
end

-- Input has already passed UTF-8 validation.
function M.cut_codepoints(s, limit)
    for i in s:gmatch("()[^\128-\191]") do
        if limit == 0 then
            return s:sub(1, i - 1)
        end
        limit = limit - 1
    end
    return s
end

local function valid_ipv6(address)
    -- A final dotted IPv4 address occupies two of the eight groups.
    local tail = address:match(":(%d+%.%d+%.%d+%.%d+)$")
    if tail then
        for octet in tail:gmatch("%d+") do
            if octet:match("^0%d") or tonumber(octet) > 255 then
                return false
            end
        end
        address = address:sub(1, -#tail - 1) .. "0:0"
    end
    local expanded, gaps = address:gsub("::", ":z:")
    if gaps > 1 or expanded:find("::") or address:match("^:[^:]") or address:match("[^:]:$") then
        return false
    end
    local groups = 0
    for group in expanded:gmatch("[^:]+") do
        if group ~= "z" then
            if #group > 4 or group:find("[^%x]") then
                return false
            end
            groups = groups + 1
        end
    end
    return (gaps == 1 and groups < 8) or (gaps == 0 and groups == 8)
end

local function valid_base(value)
    if type(value) ~= "string" or value:find('[%s%c?#\\<>"{}|^`]') then
        return false
    end
    local authority = value:lower():match("^https?://([^/]+)")
    if not authority or value:gsub("%%%x%x", ""):find("%%") then
        return false
    end
    local host = authority:gsub("^[^@]*@", "")
    local port = host:match(":(%d+)$")
    if port then
        if tonumber(port) > 65535 then
            return false
        end
        host = host:sub(1, -#port - 2)
    end
    local literal = host:match("^%[([%x:.]+)%]$")
    if literal then
        return valid_ipv6(literal)
    end
    return host:match("^[%w._~%%!$&'()*+,;=%-]+$")
end

function M.endpoint_name(url)
    if type(url) ~= "string" then
        return nil
    end
    local scheme, authority, rest = url:match("^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]+)(.*)$")
    if not scheme then
        return nil
    end
    local host = authority:lower():gsub("^.*@", "")
    if not valid_base("http://" .. host) then
        return nil
    end
    scheme = scheme:lower()
    if scheme == "http" then
        host = host:gsub(":80$", "")
    elseif scheme == "https" then
        host = host:gsub(":443$", "")
    end
    return host .. M.route_name(rest)
end

function M.resolve_endpoint(value, warn)
    if value == nil or value == json.null or (type(value) == "string" and value:match("^%s*$")) then
        return M.DEFAULT_ENDPOINT
    end
    if valid_base(value) then
        return (value:gsub("/+$", ""))
    end
    pcall(warn or print, "duckpanel: invalid endpoint; expected an http(s) base URL without query or fragment")
    return nil
end

function M.url(endpoint, key)
    local escaped = key:gsub("[^a-zA-Z0-9_.!~*'()%-]", function(c)
        return ("%%%02X"):format(c:byte())
    end)
    return endpoint:gsub("/+$", "") .. "/v1/batch?key=" .. escaped
end

function M.merge(super, auto, session, caller)
    local props = json.object()
    for _, source in ipairs({ super or {}, auto or {}, { ["$session_id"] = session }, caller or {} }) do
        assert(json.is_object(source))
        for k, v in pairs(source) do
            props[k] = v
        end
    end
    return props
end

function M.event(name, time, id, props, days)
    assert(json.is_object(props))
    return { event = name, time = time, distinct_id = id, props = props, ttl_days = days }
end

function M.batch(id, events, dropped, name, version)
    local sdk = require("duckpanel")
    local info = { name = name or sdk.name, version = version or sdk.version }
    if dropped and dropped > 0 then
        info.dropped = dropped
    end
    return json.encode({ batch_id = id, sdk = info, events = events })
end

return M
