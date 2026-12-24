local dp = require("duckpanel")
local wire = require("duckpanel.wire")
local json = require("duckpanel.json")

describe("custom timings", function()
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
        }, event.props)
        assert.matches('"%$duration_ms":1234[,}]', json.encode(event))
        assert.equals(0, #c.trail)
        assert.equals(0, #warnings)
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
