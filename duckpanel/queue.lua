local wire = require("duckpanel.wire")
local json = require("duckpanel.json")
local M = {}
function M.restore(c, s)
    c.state = s
    c.head = 1
    c.count = #s.queue
    for _, b in ipairs(s.outbox) do
        b.due = 0
        c.count = c.count + b.count
    end
end

local function pop(c)
    local q = c.state.queue
    local e = q[c.head]
    q[c.head] = false
    c.head = c.head + 1
    if c.head > #q then
        c.state.queue = json.array()
        c.head = 1
    end
    return e
end

function M.push(c, e)
    local s = c.state
    s.queue[#s.queue + 1] = e
    c.count = c.count + 1
    while c.count > c.max_queued_events do
        local b = table.remove(s.outbox, 1)
        if not b then
            pop(c)
        end
        local n = b and b.count or 1
        c.count = c.count - n
        s.dropped = s.dropped + n
    end
end

function M.size(c)
    return #c.state.queue - c.head + 1
end

function M.build(c)
    local s = c.state
    local events = {}
    for i = 1, math.min(c.flush_at, M.size(c)) do
        events[i] = s.queue[c.head + i - 1]
    end
    local body = wire.batch(c.uuid(), events, s.dropped, c.sdk_name)
    for _ = 1, #events do
        pop(c)
    end
    s.dropped = 0
    table.insert(s.outbox, { body = body, count = #events, attempts = 0, due = 0 })
end

function M.compact(c)
    if c.head == 1 then
        return
    end
    local q = json.array()
    for i = c.head, #c.state.queue do
        q[#q + 1] = c.state.queue[i]
    end
    c.state.queue = q
    c.head = 1
end
return M
