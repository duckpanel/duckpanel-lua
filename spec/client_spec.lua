local dp = require("duckpanel")
local decode = require("duckpanel.json").decode
local state = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad.json"
local journal = state .. ".journal"
describe("delivery", function()
    local now, requests, files, writes, appends, warnings, o
    local function new()
        return dp.new("abc", o)
    end
    before_each(function()
        now, requests, files, writes, appends, warnings = 0, {}, {}, 0, 0, {}
        o = {
            endpoint = "http://localhost/api/",
            clock = {
                now_ms = function()
                    return now
                end,
            },
            random = {
                bytes = function(n)
                    return string.rep("\128", n)
                end,
            },
            logger = function(s)
                table.insert(warnings, s)
            end,
            transport = {
                send = function(url, headers, body, done)
                    table.insert(requests, { url = url, headers = headers, body = body, done = done })
                end,
            },
            storage = {
                read = function(k)
                    return files[k]
                end,
                write = function(k, v)
                    writes = writes + 1
                    files[k] = v
                    return true
                end,
                append = function(k, v)
                    appends = appends + 1
                    files[k] = (files[k] or "") .. v
                    return true
                end,
                remove = function(k)
                    files[k] = nil
                end,
            },
        }
    end)
    local json = require("duckpanel.json")
    it("snapshots groups on account, track, identity and error events", function()
        local c = new()
        c:group("company", "acme", { plan = "pro" })
        c:group("team", "t1")
        local q = c.state.queue
        assert.equals(1, #q)
        assert.equals("$group_set", q[1].event)
        local p = q[1].props
        assert.equals("company", p["$group_type"])
        assert.equals("acme", p["$group_id"])
        assert.same({ plan = "pro" }, p["$set"])
        assert.same({ company = "acme" }, p["$groups"])
        c:track("play")
        c:identify("player")
        c:capture_error("oops")
        c:group("team", nil, 42)
        assert.same({ company = "acme" }, c.state.groups)
        c:group("team", "t1")
        c:group("team", json.null)
        assert.same({ company = "acme" }, c.state.groups)
        for i = 2, 4 do
            assert.same({ company = "acme", team = "t1" }, q[i].props["$groups"])
        end
    end)
    it("persists groups through opt-out and clears them on reset", function()
        local c = new()
        c:group("company", "acme")
        assert.same({ company = "acme" }, decode(files[state]).groups)
        c = new()
        c:opt_out()
        c:group("company", "other", { plan = "pro" })
        c:opt_in()
        c:track("play")
        assert.same({ company = "acme" }, c.state.queue[1].props["$groups"])
        c:reset()
        c:track("next")
        assert.is_nil(c.state.queue[2].props["$groups"])
    end)
    it("refuses invalid groups without saving or sending", function()
        local c = new()
        for _, args in ipairs({
            { "Company", "x" },
            { "", "x" },
            { string.rep("a", 41), "x" },
            { 1, "x" },
            { "a", "" },
            { "a", string.rep("é", 256) },
            { "a", 1 },
            { "a", "\255" },
            { "a", "x", json.array() },
            { "a", "x", { bad = function() end } },
            { "a", "x", { big = string.rep("x", 8192) } },
        }) do
            local before, count = writes, #warnings
            c:group(args[1], args[2], args[3])
            assert.equals(count + 1, #warnings)
            assert.equals(before, writes)
            assert.same({}, c.state.groups)
            assert.equals(0, #c.state.queue)
        end
    end)
    it("allows replacement at five groups but refuses a sixth", function()
        local c = new()
        for i = 1, 5 do
            c:group("type_" .. i, "x")
        end
        local count = #warnings
        c:group("six", "x", { plan = "pro" })
        assert.equals(count + 1, #warnings)
        assert.is_nil(c.state.groups.six)
        assert.equals(0, #c.state.queue)
        local id = string.rep("é", 255)
        c:group("type_1", id)
        assert.equals(id, c.state.groups.type_1)
    end)
    it("reserves group set for group()", function()
        local c = new()
        local count = #warnings
        c:track("$group_set", {})
        assert.equals(count + 1, #warnings)
        assert.equals(0, #c.state.queue)
    end)
    it("rejects corrupt saved groups", function()
        local c = new()
        c:identify("player")
        c:group("team", "t1")
        local s = decode(files[state])
        for _, bad in ipairs({ json.array(), { company = 1 } }) do
            s.groups = bad
            files[state] = json.encode(s)
            assert.is_not.equal("player", new():get_distinct_id())
            assert.matches("corrupt", warnings[#warnings])
        end
    end)
    local function properties(count)
        local props = {}
        for i = 1, count do
            props[tostring(i)] = i
        end
        return props
    end
    it("keeps groups and storage unchanged when the merged group update is refused", function()
        local c = new()
        c:register(properties(252))
        local saved, before = files[state], writes
        c:group("company", "acme", { plan = "pro" })
        assert.matches("more than 255 properties", warnings[#warnings])
        assert.same({}, c.state.groups)
        assert.equals(saved, files[state])
        assert.equals(before, writes)
        assert.equals(0, #c.state.queue)
    end)
    it("skips storage when forgetting an unknown group", function()
        local c = new()
        local before = writes
        c:group("company", nil)
        assert.equals(before, writes)
    end)
    it("counts automatic properties before marking the first track", function()
        local c = new()
        c:group("company", "acme")
        c:screen("Play")
        local before = #warnings
        c:track("too many", properties(255))
        assert.equals(before + 1, #warnings)
        assert.matches("255", warnings[#warnings])
        assert.equals(0, #c.state.queue)
        c:track("next")
        assert.is_true(c.state.queue[1].props["$session_start"])
    end)
    it("drops super properties when the merged error exceeds 255 properties", function()
        local c = new()
        c:group("company", "acme")
        c:register(properties(255))
        c:capture_error("oops")
        local event = c.state.queue[1]
        assert.equals("$error", event.event)
        local props = event.props
        local count = 0
        for _ in pairs(props) do
            count = count + 1
        end
        assert.is_true(count <= 255, tostring(count))
        assert.is_true(props["$session_start"])
        assert.same({ company = "acme" }, props["$groups"])
        assert.equals("Error", props["$error_type"])
        assert.equals("oops", props["$error_message"])
    end)
    it("marks a queued error and leaves the following track unmarked", function()
        local c = new()
        c:capture_error("oops")
        c:track("next")
        local q = c.state.queue
        assert.equals("$error", q[1].event)
        assert.is_true(q[1].props["$session_start"])
        assert.equals("next", q[2].event)
        assert.is_nil(q[2].props["$session_start"])
    end)
    it("marks the first track on each launch with shared storage", function()
        new():track("first")
        local c = new()
        c:track("second")
        local q = c.state.queue
        assert.equals("first", q[1].event)
        assert.is_true(q[1].props["$session_start"])
        assert.equals("second", q[2].event)
        assert.is_true(q[2].props["$session_start"])
    end)
    it("marks only the first queued event after refusals", function()
        o.before_send = function()
            return nil
        end
        local c = new()
        c:track("")
        c:opt_out()
        c:track("ignored")
        c:opt_in()
        c:capture_error("ignored")
        c:track("a")
        c:track("b")
        local q = c.state.queue
        assert.equals("a", q[1].event)
        assert.is_true(q[1].props["$session_start"])
        assert.is_nil(q[2].props["$session_start"])
    end)
    it("leaves the mark after a rate-limited error", function()
        o.random = nil
        local c = new()
        for i = 1, 6 do
            if i == 6 then
                c:reset()
            end
            c:capture_error("repeat")
        end
        assert.equals(5, c.count)
        c:track("next")
        assert.is_true(c.state.queue[6].props["$session_start"])
    end)
    it("ignores attempts to set or suppress the session mark", function()
        local c = new()
        c:register({ ["$session_start"] = "x" })
        assert.equals(1, #warnings)
        c:track("a", { ["$session_start"] = false })
        assert.equals(2, #warnings)
        c:track("b", { ["$session_start"] = true })
        assert.equals(3, #warnings)
        assert.is_true(c.state.queue[1].props["$session_start"])
        assert.is_nil(c.state.queue[2].props["$session_start"])
    end)
    it("warns for each reserved property and keeps the rest", function()
        local c = new()
        local names =
            { "$groups", "$referrer_host", "$utm_source", "$utm_medium", "$utm_campaign", "$utm_term", "$utm_content" }
        local props = { level = 1 }
        for _, key in ipairs(names) do
            props[key] = "x"
        end
        c:register(props)
        assert.equals(#names, #warnings)
        props.level, props.score = nil, 2
        c:track("a", props)
        assert.equals(2 * #names, #warnings)
        local sent = c.state.queue[1].props
        assert.equals(1, sent.level)
        assert.equals(2, sent.score)
        for _, key in ipairs(names) do
            assert.is_nil(sent[key])
        end
    end)
    it("silently removes saved reserved properties", function()
        new():register({ level = 1 })
        local saved = decode(files[state])
        saved.super["$groups"] = "old"
        files[state] = require("duckpanel.json").encode(saved)
        local c = new()
        assert.equals(1, c.state.super.level)
        assert.is_nil(c.state.super["$groups"])
        assert.equals(0, #warnings)
    end)
    it("sends the screen from when each ordinary event was queued", function()
        local c = new()
        c:track("start")
        c:screen("Shop")
        c:track("browse")
        c:identify("one")
        c:set_user_properties({ a = 1 })
        c:set_once({ b = 2 })
        c:increment("x")
        c:track("buy", { ["$screen_name"] = "Checkout" })
        c:screen("Cart")
        c:flush()
        local events = decode(requests[1].body).events
        assert.is_nil(events[1].props["$screen_name"])
        for i, name in ipairs({ "browse", "$identify", "$set", "$set_once", "$add" }) do
            assert.equals(name, events[i + 1].event)
            assert.equals("Shop", events[i + 1].props["$screen_name"])
        end
        assert.equals("Checkout", events[7].props["$screen_name"])
    end)
    it("adds no crumb or network measurement for a file URL ending in a slash", function()
        o.clock.monotonic_ms = o.clock.now_ms
        local c = new()
        assert.is_true(c:_measures("network"))
        assert.equals(0, #c.trail)
        c:_measure_call("file:///app/data/", "GET", 1)
        assert.equals(0, #c.trail)
        assert.is_nil(c.window)
    end)
    it("refuses SDK event names in track and still queues ordinary events and user updates", function()
        local c = new()
        local q = c.state.queue
        c:track("$error")
        assert.equals("duckpanel: $error is reserved for error capture", warnings[1])
        for i, name in ipairs({
            "$timing",
            "$app_start",
            "$screen_load",
            "$web_vitals",
            "$hang",
            "$frame_stats",
            "$network_stats",
        }) do
            c:track(name)
            assert.equals("duckpanel: " .. name .. " is the SDK's own event name, ignored", warnings[i + 1])
        end
        assert.equals(8, #warnings)
        assert.equals(0, #q)
        c:track("valid")
        c:identify("one")
        c:set_user_properties({ a = 1 })
        c:set_once({ b = 2 })
        c:increment("x")
        assert.equals(5, #q)
        for i, name in ipairs({ "valid", "$identify", "$set", "$set_once", "$add" }) do
            assert.equals(name, q[i].event)
        end
    end)
    it("resolves contract endpoints without sending", function()
        local resolve = dp.resolve_endpoint
        local hosted = "https://ingest.duckpanel.io"
        assert.equals(hosted, dp.DEFAULT_ENDPOINT)
        assert.equals(hosted, resolve())
        for _, value in ipairs({ require("duckpanel.json").null, "", "   ", "\t\n" }) do
            assert.equals(hosted, resolve(value))
        end
        local base = "https://ingest.acme.dev"
        assert.equals(base, resolve(base))
        assert.equals(base, resolve(base .. "///"))
        assert.equals("http://localhost:8090/duckpanel", resolve("http://localhost:8090/duckpanel/"))
        assert.equals("http://[::1]:80", resolve("http://[::1]:80/"))
        o.endpoint = nil
        assert.equals(hosted .. "/v1/batch?key=abc", new().url)
    end)
    it("refuses invalid endpoints and accepts a later corrected init", function()
        local sdk = assert(loadfile("duckpanel/init.lua"))()
        for _, value in ipairs({
            "ftp://x.example",
            "x.example",
            "https://x.example/?a=1",
            "https://x.example/#f",
            42,
            false,
            {},
            "http:///path",
            "http://bad host",
            "https://:80",
            "http://x:bad",
            "http://[bad]",
            "http://[1::2::3]",
            "http://[:::]",
            "http://[::ffff:256.1.2.3]",
        }) do
            o.endpoint = value
            warnings = {}
            local refused = sdk.init("abc", o)
            assert.equals(
                "duckpanel: invalid endpoint; expected an http(s) base URL without query or fragment",
                warnings[1]
            )
            assert.is_nil(dp.resolve_endpoint(value, o.logger))
            assert.equals(warnings[1], warnings[2])
            refused:track("ignored")
            refused:flush()
            assert.equals(0, #requests)
            assert.equals(0, writes)
        end
        sdk.track("ignored")
        sdk.flush()
        assert.equals(0, #requests)
        o.endpoint = "http://localhost:8090/duckpanel/"
        sdk.init("abc", o)
        sdk.track("accepted")
        sdk.flush()
        assert.equals("http://localhost:8090/duckpanel/v1/batch?key=abc", requests[1].url)
        assert.equals(1, #decode(requests[1].body).events)
    end)
    it("defaults to 50 events or ten seconds and drains one request at a time", function()
        local c = new()
        for _ = 1, 49 do
            c:track("e")
        end
        assert.equals(0, #requests)
        c:track("e")
        assert.equals(1, #requests)
        c:track("next")
        now = 9999
        requests[1].done(201)
        c:update()
        assert.equals(1, #requests)
        now = 10000
        c:update()
        assert.equals("next", decode(requests[2].body).events[1].event)
    end)
    it("keeps the journal when snapshot replacement fails", function()
        local c = new()
        c:track("first")
        local write = o.storage.write
        o.storage.write = function()
            return false
        end
        now = 100
        c:update()
        assert.is_string(files[journal])
        o.storage.write = write
        new():flush()
        assert.equals("first", decode(requests[1].body).events[1].event)
    end)
    it("journals every track and snapshots only on builds and deadline", function()
        o.flush_at = 500
        local c = new()
        for i = 1, 2000 do
            local before = writes
            c:track("play")
            if i % 500 ~= 0 then
                assert.equals(before, writes)
            end
        end
        assert.equals(2000, appends)
        assert.is_true(writes >= 4 and writes <= 8)
        assert.equals(1, #requests)
        assert.equals(500, #decode(requests[1].body).events)
        c:track("extra")
        local before = writes
        now = 99
        c:update()
        assert.equals(before, writes)
        now = 100
        c:update()
        assert.equals(before + 1, writes)
    end)
    it("recovers a track after SIGKILL", function()
        local pipe = assert(io.popen("mktemp -d ./kill.XXXXXXXX"))
        local dir = assert(pipe:read("*l"))
        pipe:close()
        -- exec preserves the shell PID so the kill targets LuaJIT itself.
        local ok = os.execute([[export victim=$$; exec luajit -e '
local dp=require("duckpanel")
dp.new("abc",{clock={now_ms=function()return 1 end},storage=dp.io_storage("]] .. dir .. [[")}):track("saved")
os.execute("kill -9 "..os.getenv("victim"))
']])
        o.storage = dp.io_storage(dir)
        local c = new()
        c:flush()
        os.remove(dir .. "/" .. state)
        os.remove(dir .. "/" .. journal)
        os.remove(dir)
        assert.is_false(ok == true or ok == 0)
        assert.equals("saved", decode(requests[1].body).events[1].event)
    end)
    it("restores a track after a torn tail and failed snapshot exactly once", function()
        new():track("before")
        files[journal] = files[journal] .. "{"
        local write = o.storage.write
        o.storage.write = function(k, v)
            return k ~= state and write(k, v)
        end
        new():track("after")
        o.storage.write = write
        new():flush()
        local events = decode(requests[1].body).events
        assert.equals(2, #events)
        assert.equals("before", events[1].event)
        assert.equals("after", events[2].event)
    end)
    it("cuts the torn tail before snapshot cleanup", function()
        new():track("before")
        local prefix = files[journal]
        files[journal] = prefix .. "{"
        local remove, remaining = o.storage.remove
        o.storage.remove = function(k)
            remaining = files[k]
            return remove(k)
        end
        new()
        assert.equals(prefix, remaining)
        assert.is_nil(files[journal])
    end)
    it("warns once and stays in memory when cutting the torn tail fails", function()
        files[journal] = "{"
        local write = o.storage.write
        o.storage.write = function(k, v)
            return k ~= journal and write(k, v)
        end
        local c = new()
        c:track("after")
        assert.equals(1, #warnings)
        assert.equals(0, appends)
        assert.equals("{", files[journal])
        c:flush()
        assert.equals("after", decode(requests[1].body).events[1].event)
    end)
    it("warns once and replays valid journal lines once", function()
        local c = new()
        c:track("one")
        local line = assert(files[journal])
        now = 100
        c:update()
        assert.is_string(files[state])
        c:track("two")
        files[journal] = line .. "bad\n" .. files[journal] .. "{"
        new():flush()
        assert.equals(2, #decode(requests[1].body).events)
        assert.equals(1, #warnings)
        files[state] = "{"
        new():flush()
        assert.equals(2, #warnings)
    end)
    it("clamps with warnings and flushes on time", function()
        o.flush_at = 501
        o.flush_interval_ms = 10
        o.max_queued_events = 1
        local c = new()
        assert.equals(3, #warnings)
        for i = 1, 102 do
            c:track(tostring(i))
        end
        now = 999
        c:update()
        assert.equals(0, #requests)
        now = 1000
        c:update()
        local r = requests[1]
        assert.equals("http://localhost/api/v1/batch?key=abc", r.url)
        local b = decode(r.body)
        assert.equals(36, #b.batch_id)
        assert.equals("lua", b.sdk.name)
        assert.equals(2, b.sdk.dropped)
        assert.equals("3", b.events[1].event)
        assert.equals(0, b.events[1].time)
        assert.equals(100, #b.events)
    end)
    it("evicts whole batches first and reports drops once", function()
        o.flush_at = 60
        o.max_queued_events = 100
        local c = new()
        for _ = 1, 121 do
            c:track("e")
        end
        c:close()
        assert.equals(1, #requests)
        requests[1].done(500)
        c:update()
        assert.equals(60, decode(requests[2].body).sdk.dropped)
        requests[2].done(204)
        c:update()
        assert.is_nil(decode(requests[3].body).sdk.dropped)
    end)
    it("times out, ignores stale callbacks and retries frozen bytes", function()
        local c = new()
        local done = false
        c:track("e")
        c:flush(function()
            done = true
        end)
        now = 29999
        c:update()
        assert.is_false(done)
        now = 30000
        c:update()
        assert.is_true(done)
        local r = requests[1]
        for i, status in ipairs({ 429, 503, false, 400 }) do
            local delay = 1000 * 2 ^ (i - 1)
            now = now + delay * 0.79
            c:update()
            assert.equals(i, #requests)
            now = now + delay * 0.42
            c:update()
            r.done(200)
            assert.equals(r.body, requests[i + 1].body)
            requests[i + 1].done(status or nil)
        end
        now = 999999
        c:update()
        assert.equals(5, #requests)
    end)
    it("survives a throwing send and makes saved batches due on restart", function()
        local send = o.transport.send
        local body
        o.transport.send = function(_, _, v)
            body = v
            error("offline")
        end
        local c = new()
        c:track("e")
        c:close()
        o.transport.send = send
        new():update()
        assert.equals(body, requests[1].body)
        requests[1].done(200)
        new():update()
        assert.equals(1, #requests)
    end)
    it("links identities across launches and resets without losing work", function()
        o.random = nil
        o.ttl = { days = 4 }
        local c = new()
        local anon = decode(files[state]).distinct_id
        c:register({ level = 1 })
        assert.equals(1, decode(files[state]).super.level)
        c:identify("")
        assert.matches("^duckpanel: ", warnings[1])
        c:identify("one")
        assert.equals("$identify", c.trail[1].message)
        assert.equals("one", decode(files[state]).distinct_id)
        c = new()
        c:identify("one")
        c:identify("two")
        local q = c.state.queue
        assert.equals(2, #q)
        assert.equals(anon, q[2].props["$anon_distinct_id"])
        assert.equals(1, q[2].props.level)
        assert.equals(4, q[1].ttl_days)
        assert.are_not.equal(q[1].props["$session_id"], q[2].props["$session_id"])
        assert.is_true(q[2].props["$session_start"])
        c:reset()
        assert.equals(0, #c.trail)
        c:track("next", nil, { ttl = { days = 2 } })
        assert.is_true(q[3].props["$session_start"])
        assert.equals(2, q[3].ttl_days)
        assert.is_nil(q[3].props.level)
        assert.are_not.equal(anon, q[3].distinct_id)
        assert.are_not.equal(q[3].props["$session_id"], q[2].props["$session_id"])
    end)
    it("rotates after strictly more than thirty idle minutes and nests user updates", function()
        o.random = nil
        local c = new()
        c:set_user_properties({ a = 1 })
        now = 1800000
        c:set_once({ b = 2 })
        now = 3600001
        c:increment("x")
        c:increment("x", 3)
        local q = c.state.queue
        for i, k in ipairs({ "$set", "$set_once", "$add", "$add" }) do
            assert.equals(k, q[i].event)
        end
        assert.is_nil(q[2].props["$session_start"])
        assert.is_true(q[3].props["$session_start"])
        assert.equals(1, q[1].props["$set"].a)
        assert.equals(2, q[2].props["$set_once"].b)
        assert.equals(1, q[3].props["$add"].x)
        assert.equals(3, q[4].props["$add"].x)
        assert.equals(q[1].props["$session_id"], q[2].props["$session_id"])
        assert.are_not.equal(q[2].props["$session_id"], q[3].props["$session_id"])
    end)
    it("merges before validating and only reports known app versions", function()
        o.platform = "android"
        o.os = "android"
        o.os_version = "15"
        o.locale = "en_US.UTF-8"
        local c = new()
        c:register({ ["$platform"] = "bad", level = 1 })
        c:track("go", { level = 2 })
        local p = c.state.queue[1].props
        assert.equals("android", p["$platform"])
        assert.equals("android", p["$os"])
        assert.equals("15", p["$os_version"])
        assert.equals("en-US", p["$locale"])
        assert.equals(2, p.level)
        assert.is_nil(p["$app_version"])
        c:track("bad", properties(255))
        assert.equals(1, c.count)
        assert.equals(1, #c.trail)
        o.app_version = "7"
        c = new()
        c:track("again")
        assert.equals("7", c.state.queue[2].props["$app_version"])
    end)
    it("honours defaults until explicit consent and wipes work even across rapid changes", function()
        o.random = nil
        local c = new()
        c:track("old")
        o.opt_out_by_default = true
        c = new()
        assert.is_true(c:has_opted_out())
        c:flush()
        assert.equals(0, #requests)
        c:opt_in()
        c = new()
        assert.is_false(c:has_opted_out())
        c:track("sent")
        c:flush()
        c:track("queued")
        c:opt_out()
        assert.equals(0, #c.trail)
        o.opt_out_by_default = false
        local other = new()
        assert.is_true(other:has_opted_out())
        assert.equals(0, other.count)
        local id = c.state.distinct_id
        c:identify("")
        c:register({ ignored = true })
        c:track("ignored")
        c:increment("x")
        assert.equals(0, #warnings)
        assert.equals(0, c.count)
        c:reset()
        assert.are_not.equal(id, c.state.distinct_id)
        id = c.state.distinct_id
        c:opt_in()
        requests[1].done(500)
        now = 60000
        c:update()
        assert.equals(1, #requests)
        c:track("fresh")
        assert.equals(id, c.state.queue[1].distinct_id)
        assert.is_nil(c.state.queue[1].props.ignored)
        c:opt_in()
        assert.equals(0, #c.trail)
    end)
    it("keeps the first module initialization and safely ignores earlier calls", function()
        local sdk = assert(loadfile("duckpanel/init.lua"))()
        sdk.track("early")
        local first = sdk.init("abc", o)
        assert.equals(first, sdk.init("other", {}))
        assert.matches("^duckpanel: ", warnings[1])
        sdk.track("test")
        assert.equals(1, first.count)
    end)
    it("recomputes calendar lifetimes and preserves shorter queued lifetimes on restart", function()
        o.ttl = { months = 1 }
        local c = new()
        c:track("$internal", nil, { ttl = { days = 1 } })
        c:track("short", nil, { ttl = { days = 2 } })
        now = 31 * 86400000
        c:track("feb", nil, { ttl = { days = 40 } })
        o.ttl = nil
        local q = new().state.queue
        assert.equals(31, q[1].ttl_days)
        assert.equals(2, q[2].ttl_days)
        assert.equals(28, q[3].ttl_days)
    end)
end)

it("warns before module screen initialization", function()
    local sdk = assert(loadfile("duckpanel/init.lua"))()
    local original, warning = print
    _G.print = function(s)
        warning = s
    end
    local ok = pcall(sdk.screen, "Home")
    _G.print = original
    assert.is_true(ok)
    assert.equal("duckpanel: initialize before screen", warning)
end)
