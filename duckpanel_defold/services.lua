local gzip = require("duckpanel_defold.gzip")
local storage = require("duckpanel.storage")
local warned = false

local function send(url, headers, body, done)
    if zlib and zlib.deflate then
        body = gzip.encode(body)
        headers["Content-Encoding"] = "gzip"
    elseif not warned then
        warned = true
        print("duckpanel: zlib unavailable, sending plain JSON")
    end
    http.request(url, "POST", function(_, _, response)
        done(response.status ~= 0 and response.status or nil)
    end, headers, body, { timeout = 30 })
end

local function path(name)
    return sys.get_save_file("duckpanel", name)
end

local function save_folder(web)
    if not web then
        return storage.io_storage(assert(path("state"):match("^(.*)[/\\]state$")))
    end
    -- HTML5 io is transient. Persist a full sys.save snapshot per event instead.
    return {
        read = function(name)
            return sys.load(path(name)).data
        end,
        write = function(name, data)
            return sys.save(path(name), { data = data })
        end,
        remove = function() end,
    }
end

return {
    transport = { send = send },
    clock = {
        now_ms = function()
            return (socket and socket.gettime and socket.gettime() or os.time()) * 1000
        end,
    },
    storage = save_folder,
}
