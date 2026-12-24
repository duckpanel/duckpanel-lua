-- Only the loopback server used by this project. It sends Content-Length.
local id = 0

local function exchange(client, port, path, method, headers, body)
    assert(client:connect("127.0.0.1", tonumber(port)))
    local lines = {
        method .. " " .. path .. " HTTP/1.1",
        "Host: 127.0.0.1:" .. port,
        "Connection: close",
        "Content-Length: " .. #body,
    }
    for key, value in pairs(headers) do
        table.insert(lines, key .. ": " .. value)
    end
    assert(client:send(table.concat(lines, "\r\n") .. "\r\n\r\n" .. body))
    local status = assert(client:receive()):match("^HTTP/[%d.]+ (%d+)")
    local fields = {}
    while true do
        local line = assert(client:receive())
        if line == "" then
            break
        end
        local key, value = line:match("^([^:]+):%s*(.*)")
        fields[key:lower()] = value
    end
    local response = assert(client:receive(tonumber(fields["content-length"])))
    return { status = tonumber(status), response = response, headers = fields }
end

local function request(url, method, callback, headers, body, options)
    local port, path = url:match("^http://127%.0%.0%.1:(%d+)(/.*)$")
    assert(port, "expected local test URL")
    local client = assert(socket.tcp())
    client:settimeout(options and options.timeout or 10)
    local ok, result = pcall(exchange, client, port, path, method, headers or {}, body or "")
    client:close()
    id = id + 1
    if not ok then
        print("FAIL local HTTP: " .. tostring(result))
        sys.exit(1)
        result = { status = 0, response = "", headers = {} }
    end
    callback(nil, id, result)
end

return { request = request }
