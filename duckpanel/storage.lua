local json = require("duckpanel.json")
local queue = require("duckpanel.queue")
local sha = require("duckpanel.sha256")
local M = {}

function M.io_storage(dir)
    local function put(path, mode, data)
        local f = io.open(path, mode)
        if not f then
            return false
        end
        local ok = f:write(data) and f:flush()
        return f:close() and ok and true or false
    end
    return {
        read = function(name)
            local f = io.open(dir .. "/" .. name, "rb")
            if not f then
                return
            end
            local data = f:read("*a")
            f:close()
            return data
        end,
        write = function(name, data)
            local path = dir .. "/" .. name
            return put(path .. ".tmp", "wb", data) and os.rename(path .. ".tmp", path) or false
        end,
        append = function(name, data)
            return put(dir .. "/" .. name, "ab", data)
        end,
        remove = function(name)
            return os.remove(dir .. "/" .. name)
        end,
    }
end

local function call(c, op, ...)
    local ok, result, err, code = pcall(c.storage[op], ...)
    -- A missing journal is normal. Custom removers may return nothing on success.
    if ok and op == "remove" and (result == false or (not result and err and code ~= 2)) then
        c.warn("storage remove failed")
        return nil
    end
    if not ok or ((op == "write" or op == "append") and not result) then
        c.warn("storage " .. op .. " failed")
        return nil
    end
    return result
end

function M.save(c)
    c.save_at = nil
    if not c.storage then
        return
    end
    queue.compact(c)
    if call(c, "write", c.file, json.encode(c.state)) then
        call(c, "remove", c.journal)
    else
        c.save_at = c.now() + 100
    end
end

function M.append(c, event)
    if not c.storage then
        return
    end
    local s = c.state
    s.journal_seq = s.journal_seq + 1
    local line = json.encode({ seq = s.journal_seq, event = event })
    if not call(c, "append", c.journal, line .. "\n") then
        M.save(c)
    else
        c.save_at = c.save_at or c.now() + 100
    end
end

local function integer(n)
    return type(n) == "number" and n >= 0 and n % 1 == 0
end
local function check_event(e)
    assert(type(e.event) == "string" and type(e.distinct_id) == "string" and #e.distinct_id > 0)
    assert(type(e.time) == "number" and e.time % 1 == 0 and json.is_object(e.props))
end
local function snapshot(raw)
    local s = json.decode(raw)
    assert(integer(s.journal_seq) and integer(s.dropped))
    for _, list in ipairs({ s.queue, s.outbox }) do
        assert(type(list) == "table" and list ~= json.null and not json.is_object(list))
    end
    assert(s.distinct_id == nil or (type(s.distinct_id) == "string" and #s.distinct_id > 0))
    assert(s.anon == nil or (type(s.anon) == "string" and #s.anon > 0))
    if s.groups ~= nil then
        assert(json.is_object(s.groups))
        for kind, id in pairs(s.groups) do
            assert(type(kind) == "string" and type(id) == "string")
        end
    end
    assert(s.super == nil or json.is_object(s.super))
    assert(s.opted_out == nil or type(s.opted_out) == "boolean")
    for _, e in ipairs(s.queue) do
        check_event(e)
    end
    for _, b in ipairs(s.outbox) do
        assert(integer(b.attempts) and integer(b.count) and b.count >= 1 and b.count <= 500)
        local body = json.decode(b.body)
        assert(type(body.batch_id) == "string" and #body.events == b.count and json.is_object(body.sdk))
        for _, e in ipairs(body.events) do
            check_event(e)
        end
    end
    return s
end
local function entry(line)
    local item = json.decode(line)
    assert(integer(item.seq))
    check_event(item.event)
    return item
end
function M.load(c, key)
    local s = { queue = json.array(), outbox = json.array(), journal_seq = 0, dropped = 0 }
    local corrupt = false
    c.file = sha(key) .. ".json"
    c.journal = c.file .. ".journal"
    local raw = c.storage and call(c, "read", c.file)
    if raw then
        local ok, data = pcall(snapshot, raw)
        if ok then
            s = data
        else
            corrupt = true
        end
    end
    queue.restore(c, s)
    local lines = c.storage and call(c, "read", c.journal)
    if lines and #lines > 0 then
        local start = 1
        for stop in lines:gmatch("()\n") do
            local line = lines:sub(start, stop - 1)
            start = stop + 1
            local ok, item = pcall(entry, line)
            if not ok then
                corrupt = true
            elseif item.seq > s.journal_seq then
                s.journal_seq = item.seq
                queue.push(c, item.event)
            end
        end
        if start <= #lines then
            if not call(c, "write", c.journal, lines:sub(1, start - 1)) then
                c.storage = nil
                return
            end
            corrupt = true
        end
        M.save(c)
    end
    if corrupt then
        c.warn("ignored corrupt saved data")
    end
end
return M
