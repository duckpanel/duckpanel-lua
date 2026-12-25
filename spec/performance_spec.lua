local dp = require("duckpanel")
local wire = require("duckpanel.wire")
local json = require("duckpanel.json")

describe("performance events", function()
    local now, mono, warnings, options
    before_each(function()
        now, mono, warnings = 0, 0, {}
        options = {
            clock = {
                now_ms = function()
                    return now
                end,
                monotonic_ms = function()
                    return mono
                end,
            },
            logger = function(message)
                table.insert(warnings, message)
            end,
            platform = "lua",
            os = "linux",
            os_version = "1",
            app_version = "2",
            locale = "en_US",
            transport = { send = function() end },
        }
    end)

    it("omits accounts from timings and app starts", function()
        local c = dp.new("abc", options)
        c:group("company", "acme")
        c:time("load")
        mono = 10
        c:time_end("load")
        c:_record_app_start(10, "cold")
        assert.is_nil(c.state.queue[1].props["$groups"])
        assert.is_nil(c.state.queue[2].props["$groups"])
    end)
    it("marks app start when queued first", function()
        local c = dp.new("abc", options)
        c:_record_app_start(10, "cold")
        c:track("play")
        assert.is_true(c.state.queue[1].props["$session_start"])
        assert.is_nil(c.state.queue[2].props["$session_start"])
    end)
    it("leaves the mark for the event after a summary", function()
        local c = dp.new("abc", options)
        c:_record_frame(16)
        mono = 60000
        c:update()
        c:track("play")
        assert.equals("$frame_stats", c.state.queue[1].event)
        assert.is_nil(c.state.queue[1].props["$session_start"])
        assert.is_true(c.state.queue[2].props["$session_start"])
    end)
    it("includes release fields on ordinary and performance events", function()
        options.release, options.update_id, options.environment = "r1", "u1", "staging"
        local c = dp.new("abc", options)
        c:track("play")
        c:identify("player")
        c:screen("Shop")
        c:time("load")
        c:time_end("load")
        c:_record_app_start(10, "cold")
        c:screen("Home")
        c:_record_screen_load(20)
        c:_record_hang(600)
        c:_record_frame(16)
        c:_record_call("/play", "GET", 10, 200)
        mono = 60000
        c:update()
        local events = {}
        for _, e in ipairs(c.state.queue) do
            events[e.event] = e
        end
        local names =
            { "play", "$identify", "$timing", "$app_start", "$screen_load", "$hang", "$frame_stats", "$network_stats" }
        for _, name in ipairs(names) do
            local e = assert(events[name], name)
            if name == "$screen_load" or name == "$hang" then
                assert.equals("Home", e.props["$screen_name"])
            else
                assert.is_nil(e.props["$screen_name"])
            end
            assert.equals("r1", e.props["$release"])
            assert.equals("u1", e.props["$update_id"])
            assert.equals("staging", e.props["$environment"])
        end
    end)

    it("only sends production on errors", function()
        for i = 1, 2 do
            options.environment = i == 1 and "production" or nil
            local c = dp.new("abc", options)
            c:track("play")
            c:_record_app_start(10, "cold")
            c:capture_error("oops")
            local q = c.state.queue
            assert.is_nil(q[1].props["$environment"])
            assert.is_nil(q[2].props["$environment"])
            assert.equals("production", q[3].props["$environment"])
        end
    end)

    it("ignores invalid release fields", function()
        for _, value in ipairs({ 42, "" }) do
            options.release, options.update_id, options.environment = value, value, value
            local c = dp.new("abc", options)
            c:track("play")
            c:_record_app_start(10, "cold")
            local q = c.state.queue
            for j = 1, 2 do
                assert.is_nil(q[j].props["$environment"])
                assert.is_nil(q[j].props["$release"])
                assert.is_nil(q[j].props["$update_id"])
            end
        end
    end)

    it("lets a tracked release override the configured release", function()
        options.release = "r1"
        local c = dp.new("abc", options)
        c:track("play", { ["$release"] = "r2" })
        assert.equals("r2", c.state.queue[1].props["$release"])
    end)

    it("records valid starts even at sample rate zero", function()
        options.performance_sample_rate = 0
        local c = dp.new("abc", options)
        c:_record_app_start(812, "cold")
        c:_record_app_start(60001, "warm")
        assert.equals(0, #warnings)
        for _, ms in ipairs({ -1, "x", 0 / 0, math.huge }) do
            c:_record_app_start(ms, "cold")
        end
        c:_record_app_start(10, "hot")
        assert.equals(5, #warnings)
        assert.equals(1, c.count)
        local e = c.state.queue[1]
        assert.equals("$app_start", e.event)
        assert.same({
            ["$duration_ms"] = 812,
            ["$start_kind"] = "cold",
            ["$session_id"] = c.session,
            ["$session_start"] = true,
            ["$platform"] = "lua",
            ["$os"] = "linux",
            ["$os_version"] = "1",
            ["$app_version"] = "2",
        }, e.props)
        c:screen("Home")
        c:_record_screen_load(240)
        assert.equals(1, c.count)
    end)

    it("limits named screen loads to 60 per rolling minute", function()
        local c = dp.new("abc", options)
        c:_record_screen_load(100)
        c:screen("Home")
        c:_record_screen_load(60001)
        c:_record_screen_load(240)
        local e = c.state.queue[1]
        assert.equals("$screen_load", e.event)
        assert.equals("Home", e.props["$screen_name"])
        assert.equals(240, e.props["$duration_ms"])
        now, mono = 90000, 59999
        for _ = 1, 60 do
            c:_record_screen_load(10)
        end
        assert.equals(60, c.count)
        mono = 60000
        c:_record_screen_load(10)
        c:_record_screen_load(10)
        assert.equals(61, c.count)
        assert.equals(0, #warnings)
    end)

    it("records hangs even at sample rate zero", function()
        options.performance_sample_rate = 0
        local c = dp.new("abc", options)
        c:_record_hang(600)
        assert.equals("$hang", c.state.queue[1].event)
    end)

    it("spaces hangs by ten monotonic seconds", function()
        local c = dp.new("abc", options)
        c:screen("Feed")
        c:_record_hang(499)
        c:_record_hang(600)
        c:_record_hang(600)
        now, mono = 20000, 9999
        c:_record_hang(650)
        assert.equals(1, c.count)
        local e = c.state.queue[1]
        assert.equals("$hang", e.event)
        assert.equals(600, e.props["$duration_ms"])
        assert.equals("Feed", e.props["$screen_name"])
        mono = 10000
        c:_record_hang(700)
        assert.equals(700, c.state.queue[2].props["$duration_ms"])
    end)

    it("clamps or defaults invalid hang thresholds", function()
        for _, case in ipairs({ { 100, 240, 260 }, { "x", 499, 500 }, { 0 / 0, 499, 500 } }) do
            options.hang_threshold_ms = case[1]
            local c = dp.new("abc", options)
            c:_record_hang(case[2])
            c:_record_hang(case[3])
            assert.equals(case[3], c.state.queue[1].props["$duration_ms"])
            assert.is_nil(c.state.queue[1].props["$screen_name"])
        end
        assert.equals(3, #warnings)
    end)

    it("respects switches, opt out and missing monotonic time", function()
        local function check(c)
            c:screen("Home")
            c:_record_app_start(100, "warm")
            c:_record_screen_load(100)
            c:_record_hang(600)
            assert.equals(0, c.count)
        end
        options.performance = { app_start = false, screen_load = false, hangs = false }
        check(dp.new("abc", options))
        options.performance = nil
        local c = dp.new("abc", options)
        c:opt_out()
        check(c)
        options.clock.monotonic_ms = nil
        check(dp.new("abc", options))
    end)

    it("uses monotonic elapsed time, the current session and only allowed properties", function()
        options.ttl = { days = 7 }
        local c = dp.new("abc", options)
        c:register({ plan = "pro", ["$platform"] = "super" })
        c.auto["$screen"], c.auto["$device_model"] = "home", "tablet"
        local old = c.session
        c:time("checkout")
        now, mono = 864000000, 1234
        c:time_end("checkout", { cart = 3 }, { ttl = { days = 1 } })
        assert.equals(1, #c.state.queue)
        local event = c.state.queue[1]
        assert.equals("$timing", event.event)
        assert.equals(now, event.time)
        assert.equals(now, c.last_event)
        assert.are_not.equal(old, c.session)
        assert.equals(7, event.ttl_days)
        assert.same({
            ["$name"] = "checkout",
            ["$duration_ms"] = 1234,
            cart = 3,
            ["$platform"] = "lua",
            ["$os"] = "linux",
            ["$os_version"] = "1",
            ["$app_version"] = "2",
            ["$device_model"] = "tablet",
            ["$session_id"] = c.session,
            ["$session_start"] = true,
        }, event.props)
        assert.matches('"%$duration_ms":1234[,}]', json.encode(event))
        assert.equals(0, #c.trail)
        assert.equals(0, #warnings)
    end)

    it("drops timings when the monotonic clock moves backwards", function()
        local c = dp.new("abc", options)
        c:time("a")
        mono = mono - 5
        c:time_end("a")
        assert.equals(1, #warnings)
        assert.equals(0, c.count)
    end)

    it("filters SDK calls before naming and honors renames and drops", function()
        options.endpoint = "https://api.example.com/"
        local seen = {}
        options.network_name = function(url, method, name)
            table.insert(seen, { url, method, name })
            if method == "POST" then
                return "renamed"
            end
        end
        local c = dp.new("abc", options)
        local url = "https://api.example.com/items/42"
        c:_measure_call(options.endpoint .. "v1/batch?key=abc", "POST", 1)
        c:_measure_call(url, "GET", 1)
        c:_measure_call(url, "POST", 1, 500)
        mono = 60000
        c:update()
        assert.same({ { url, "GET", "api.example.com/items/*" }, { url, "POST", "api.example.com/items/*" } }, seen)
        assert.equals(1, #c.state.queue)
        local props = c.state.queue[1].props
        assert.equals("renamed", props["$endpoint"])
        assert.equals(1, props["$failed"])
        assert.equals(0, #warnings)
    end)

    it("warns and keeps the default on invalid naming options, results or errors", function()
        for _, hook in ipairs({
            true,
            function()
                return 42
            end,
            function()
                error("failed")
            end,
        }) do
            options.network_name = hook
            local count = #warnings
            local c = dp.new("abc", options)
            assert.equals(count + (hook == true and 1 or 0), #warnings)
            c:_measure_call("https://example.com", "GET", 1)
            mono = mono + 60000
            c:update()
            assert.equals(count + 1, #warnings)
            assert.equals("example.com/", c.state.queue[1].props["$endpoint"])
        end
    end)

    it("warns and drops invalid URLs and methods", function()
        local c = dp.new("abc", options)
        c:_measure_call("bad", "GET", 1)
        c:_measure_call("https://example.com", "", 1)
        c:_measure_call("https://example.com", 42, 1)
        mono = 60000
        c:update()
        assert.equals(3, #warnings)
        assert.equals(0, #c.state.queue)
    end)

    it("excludes calls with non-number statuses from network stats", function()
        local c = dp.new("abc", options)
        c:_record_call("e", "GET", 10, "200")
        assert.equals(1, #warnings)
        c:_record_call("e", "GET", 10, 200)
        mono = 60000
        c:update()
        assert.equals(1, #c.state.queue)
        local event = c.state.queue[1]
        assert.equals("$network_stats", event.event)
        assert.equals(1, event.props["$buckets"][1])
        assert.equals(0, event.props["$failed"])
    end)

    it("warns on missing timers and restarts duplicates", function()
        local c = dp.new("abc", options)
        c:time_end("missing")
        assert.equals(1, #warnings)
        c:time("a")
        mono = 100
        c:time("a")
        assert.equals(2, #warnings)
        mono = 150
        c:time_end("a")
        assert.equals(1, #c.state.queue)
        assert.equals(50, c.state.queue[1].props["$duration_ms"])
    end)

    it("allows 100 concurrent timers and reuses freed slots", function()
        local c = dp.new("abc", options)
        for i = 0, 99 do
            c:time("t" .. i)
        end
        assert.equals(0, #warnings)
        c:time("t100")
        assert.equals(1, #warnings)
        c:time_end("t100")
        assert.equals(2, #warnings)
        assert.equals(0, #c.state.queue)
        c:time_end("t0")
        c:time("new")
        c:time_end("new")
        assert.equals(2, #warnings)
        assert.equals(2, #c.state.queue)
    end)

    it("rounds half up before enforcing the one-day limit", function()
        local c = dp.new("abc", options)
        for i, pair in ipairs({
            { 0.5, 1 },
            { 1.4, 1 },
            { 2.5, 3 },
            { 0.49999999999999994, 0 },
            { 86400000, 86400000 },
            { 86400000.4, 86400000 },
        }) do
            assert.equals(pair[2], wire.round(pair[1]))
            mono = 0
            c:time("a")
            mono = pair[1]
            c:time_end("a")
            assert.equals(pair[2], c.state.queue[i].props["$duration_ms"])
        end
        mono = 0
        c:time("a")
        mono = 86400001
        c:time_end("a")
        assert.equals(1, #warnings)
        assert.equals(6, #c.state.queue)
    end)

    it("rejects invalid names and caller properties", function()
        local c = dp.new("abc", options)
        for i, name in ipairs({ "", string.rep("é", 256), 42 }) do
            c:time(name)
            assert.equals(i * 2 - 1, #warnings)
            c:time_end(name)
            assert.matches("not running", warnings[i * 2])
        end
        for i, props in ipairs({ { ["$x"] = 1 }, false, { value = string.rep("x", 8193) } }) do
            c:time("a")
            c:time_end("a", props)
            assert.equals(6 + i, #warnings)
        end
        assert.equals(0, #c.state.queue)
    end)

    it("warns once without a monotonic clock", function()
        options.clock.monotonic_ms = nil
        local c = dp.new("abc", options)
        c:time("a")
        c:time("b")
        c:time_end("a")
        assert.same({ "duckpanel: custom timings need clock.monotonic_ms" }, warnings)
        assert.equals(0, #c.state.queue)
    end)

    it("discards timers on opt-out and keeps them across reset", function()
        local c = dp.new("abc", options)
        c:time("a")
        c:opt_out()
        c:time("")
        c:time_end("a")
        assert.equals(0, #warnings)
        assert.equals(0, #c.state.queue)
        c:opt_in()
        c:time_end("a")
        assert.matches("not running", warnings[1])
        c:time("a")
        c:reset()
        c:time_end("a")
        assert.equals(1, #c.state.queue)
    end)

    it("uses inclusive histogram bounds after rounding", function()
        assert.same({ 4, 8, 12, 17, 25, 33, 50, 75, 100, 150, 250, 400, 700, 1000, 2000 }, wire.frames)
        assert.same({ 10, 25, 50, 100, 150, 250, 400, 600, 1000, 1500, 2500, 4000, 6000, 10000, 30000 }, wire.network)
        assert.equals(4, wire.bucket(wire.frames, 16.5))
        assert.equals(5, wire.bucket(wire.frames, 17.5))
    end)

    it("queues one minute from the first value without touching the session", function()
        local c = dp.new("abc", options)
        c:register({ plan = "pro" })
        local session = c.session
        mono = 90000
        for _, ms in ipairs({ 3, 4, 5, 16, 17, 18, 700, 701, 2001 }) do
            c:_record_frame(ms)
        end
        c:screen("play")
        c:_record_frame(16.5)
        c:_record_call("/a", "get", 10, 404)
        c:_record_call("/a", "GET", 11, 500)
        c:_record_call("/a", "get", 30001)
        c:_record_call("/a", "post", 10, 200)
        mono = 149999
        c:update()
        assert.equals(0, c.count)
        mono = 150000
        c:update()
        assert.equals(4, #c.state.queue)
        local groups = {}
        for _, event in ipairs(c.state.queue) do
            local p = event.props
            assert.is_nil(p.plan)
            assert.is_nil(p["$session_id"])
            assert.equals(p["$scene"] and "$frame_stats" or "$network_stats", event.event)
            groups[p["$scene"] or p["$endpoint"] .. p["$method"]] = p
        end
        assert.equals("[2,1,0,2,1,0,0,0,0,0,0,0,1,1,0,1]", json.encode(groups.unknown["$buckets"]))
        assert.equals(1, groups.play["$buckets"][4])
        assert.equals("[1,1,0,0,0,0,0,0,0,0,0,0,0,0,0,1]", json.encode(groups["/aGET"]["$buckets"]))
        assert.equals(2, groups["/aGET"]["$failed"])
        assert.equals(0, groups["/aPOST"]["$failed"])
        now = 1800001
        c:_record_frame(1)
        c:close()
        assert.equals(5, c.count)
        assert.equals(session, c.session)
        assert.equals(0, c.last_event)
    end)

    it("keeps the first ten scenes and fifty pairs and folds overflow", function()
        options.flush_at = 100
        local c = dp.new("abc", options)
        for i = 1, 51 do
            if i <= 11 then
                c:screen("s" .. i)
                c:_record_frame(1)
            end
            c:_record_call("/" .. i, "get", 1)
        end
        c:screen("s1")
        c:_record_frame(1)
        c:_record_call("/1", "get", 1)
        mono = 60000
        c:update()
        assert.equals(62, #c.state.queue)
        local counts = {}
        for _, e in ipairs(c.state.queue) do
            local p = e.props
            counts[p["$scene"] or p["$endpoint"] .. p["$method"]] = p["$buckets"][1]
        end
        for i = 1, 50 do
            local n = i == 1 and 2 or 1
            if i <= 10 then
                assert.equals(n, counts["s" .. i])
            end
            assert.equals(n, counts["/" .. i .. "GET"])
        end
        assert.equals(1, counts.other)
        assert.equals(1, counts.otherOTHER)
    end)

    it("drops only invalid values and sends the retained window on close after reset", function()
        local sent
        options.transport.send = function(_, _, body)
            sent = json.decode(body).events
        end
        local c = dp.new("abc", options)
        c:_record_call("/a", "get", 1)
        for _, ms in ipairs({ -1, 0 / 0, math.huge, "1" }) do
            c:_record_frame(ms)
            c:_record_call("/a", "get", ms)
        end
        assert.equals(8, #warnings)
        for _, line in ipairs(warnings) do
            assert.matches("^duckpanel: ", line)
        end
        c:reset()
        c:_record_call("/a", "get", 2)
        c:close()
        assert.equals(1, #sent)
        assert.equals(2, sent[1].props["$buckets"][1])
        assert.equals(2, sent[1].props["$failed"])
    end)

    it("skips disabled measurements and discards the window on opt-out", function()
        local sends = 0
        options.transport.send = function()
            sends = sends + 1
        end
        local function record(c)
            c:_record_frame(1)
            c:_record_call("/a", "get", 1)
        end
        local c = dp.new("abc", options)
        record(c)
        c:opt_out()
        record(c)
        c:opt_in()
        c:close()
        options.performance = { frames = false, network = false }
        local disabled = dp.new("abc", options)
        options.performance, options.performance_sample_rate = nil, 0
        local excluded = dp.new("abc", options)
        options.performance_sample_rate, options.clock.monotonic_ms = 1, nil
        for _, client in ipairs({ disabled, excluded, dp.new("abc", options) }) do
            record(client)
            assert.is_nil(client.window)
            client:close()
        end
        assert.equals(0, sends)
        assert.same({}, warnings)
    end)

    it("warns before module initialization", function()
        local sdk = dofile("duckpanel/init.lua")
        local output = spy.on(_G, "print")
        sdk.time("a")
        sdk.time_end("a")
        output:revert()
        assert.spy(output).was.called_with("duckpanel: initialize before time")
        assert.spy(output).was.called_with("duckpanel: initialize before time_end")
    end)
end)

describe("performance sampling", function()
    local options, warnings, files, draw
    local kinds = { "app_start", "screen_load", "web_vitals", "hangs", "frames", "network" }
    local function clock()
        return 0
    end
    local function new()
        return dp.new("abc", options)
    end
    before_each(function()
        warnings, files, draw = {}, {}, "\128\0\0\0"
        options = {
            clock = { now_ms = clock, monotonic_ms = clock },
            random = {
                bytes = function(n)
                    return n == 4 and draw or string.rep("\0", n)
                end,
            },
            transport = { send = function() end },
            logger = function(line)
                table.insert(warnings, line)
            end,
            storage = {
                read = function(key)
                    return files[key]
                end,
                write = function(key, value)
                    files[key] = value
                    return true
                end,
                remove = function() end,
            },
        }
    end)

    it("defaults on and disables only explicit false switches", function()
        local default = new()
        options.performance = { frames = false, network = 0, web_vitals = true, unknown = false }
        local switched = new()
        assert.same({}, warnings)
        options.performance = 5
        local invalid = new()
        assert.equals(1, #warnings)
        assert.matches("^duckpanel: .*performance", warnings[1])
        for _, kind in ipairs(kinds) do
            assert.is_true(default:_measures(kind))
            assert.equals(kind ~= "frames", switched:_measures(kind))
            assert.is_true(invalid:_measures(kind))
        end
    end)

    it("warns and clamps or defaults invalid rates", function()
        for i, rate in ipairs({ 1.5, -1, "x", 0 / 0 }) do
            options.performance_sample_rate = rate
            local c = new()
            assert.equals(i, #warnings)
            assert.matches("^duckpanel: .*performance_sample_rate", warnings[i])
            assert.equals(rate ~= -1, c:_measures("frames"))
        end
    end)

    it("samples only screen loads, frames and network below the rate", function()
        for _, rate in ipairs({ 0, 0.5, 0.51, 1 }) do
            options.performance_sample_rate = rate
            local c = new()
            for _, kind in ipairs({ "screen_load", "frames", "network" }) do
                assert.equals(rate > 0.5, c:_measures(kind))
            end
            assert.is_true(c:_measures("app_start"))
            assert.is_true(c:_measures("hangs"))
        end
        options.performance = { app_start = false, hangs = false }
        local c = new()
        assert.is_false(c:_measures("app_start"))
        assert.is_false(c:_measures("hangs"))
        assert.same({}, warnings)
    end)

    it("keeps the saved draw through restart, reset and opt-out", function()
        local c = new()
        local function saved()
            assert.equals(0.5, json.decode(files[c.file]).sample)
        end
        saved()
        draw = "\0\0\0\0"
        c = new()
        assert.equals(0.5, c.state.sample)
        c:reset()
        saved()
        c:opt_out()
        saved()
        local out = new()
        saved()
        options.clock.monotonic_ms = nil
        out:opt_in()
        local unclocked = new()
        for _, kind in ipairs(kinds) do
            assert.is_false(c:_measures(kind))
            assert.is_false(unclocked:_measures(kind))
        end
    end)

    it("repairs missing or invalid draws without losing saved identity", function()
        local c = new()
        c.state.distinct_id = "saved"
        draw = "\0\0\0\1"
        for _, value in ipairs({ false, -1, 1, "bad" }) do
            c.state.sample = value or nil
            files[c.file] = json.encode(c.state)
            local restored = new()
            assert.equals("saved", restored:get_distinct_id())
            assert.equals(1 / 2 ^ 32, json.decode(files[c.file]).sample)
        end
        assert.same({}, warnings)
    end)
end)
