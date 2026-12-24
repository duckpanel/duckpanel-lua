local clock = require("duckpanel_defold.clock")

describe("Defold frame clock", function()
    it("uses bounded wall gaps only on first and capped frames", function()
        local wall = 0
        local c = clock.new(0.5, function()
            return wall
        end, error)
        assert.equals(0, c.now())
        local function step(at, dt, resumed, added, sample)
            wall = at
            local before = c.now()
            assert.equals(sample, c.step(dt, resumed))
            assert.equals(before + added, c.now())
            assert.is_true(c.now() >= before)
        end
        step(0.02, 0, false, 20, nil)
        step(864000.02, 0.016, false, 16, 16)
        step(0, 0.5, false, 500, 500)
        step(1.2, 0.5, false, 1200, 1200)
        step(61.2, 0.5, false, 60000, 60000)
        step(121.201, 0.5, false, 500, 500)
        step(151.201, 0.5, true, 500, nil)
        step(151.301, 0.5, false, 500, 500)
    end)

    it("uses dt alone without a wall source", function()
        local c = clock.new(0.5, nil, error)
        assert.is_nil(c.step(0.1))
        assert.equals(500, c.step(0.5))
        assert.equals(600, c.now())
    end)

    it("keeps the first wall gap after a missing dt", function()
        local wall = 0
        local c = clock.new(0.5, function()
            return wall
        end, function() end)
        wall = 0.02
        assert.is_nil(c.step(nil))
        assert.equals(0, c.now())
        wall = wall + 0.01
        assert.is_nil(c.step(0))
        assert.equals(30, c.now())
    end)

    it("ignores invalid dt between normal frames and between capped frames", function()
        local wall = 0
        local c = clock.new(0.5, function()
            return wall
        end, function() end)
        assert.is_nil(c.step(0))
        assert.equals(16, c.step(0.016))
        wall = 1
        assert.is_nil(c.step(-1))
        wall = 2
        assert.equals(20, c.step(0.02))
        assert.equals(36, c.now())
        wall = 3
        assert.equals(1000, c.step(0.5))
        wall = 4
        assert.is_nil(c.step(math.huge))
        wall = 5
        assert.equals(2000, c.step(0.5))
        assert.equals(3036, c.now())
    end)

    it("warns once and keeps the wall reference on invalid dt", function()
        local wall, warnings = 0, {}
        local c = clock.new(0.5, function()
            return wall
        end, function(message)
            table.insert(warnings, message)
        end)
        assert.is_nil(c.step(nil))
        wall = 10
        assert.is_nil(c.step(-1))
        assert.is_nil(c.step(math.huge))
        assert.is_nil(c.step(0 / 0))
        assert.equals(0, c.now())
        assert.same({ "duckpanel: pass dt to update for performance measuring" }, warnings)
        assert.is_nil(c.step(0.5))
        assert.equals(10000, c.now())
        assert.equals(500, c.step(0.5))
    end)
end)

describe("Defold without socket", function()
    it("warns once and keeps measuring with dt", function()
        local core = require("duckpanel.init")
        local init, update = core.init, core.update
        local sys, socket, window = _G.sys, _G.socket, _G.window
        finally(function()
            _G.sys, _G.socket, _G.window = sys, socket, window
            core.init, core.update = init, update
        end)
        local listener, warnings, samples = nil, {}, {}
        _G.socket = nil
        _G.window = {
            WINDOW_EVENT_FOCUS_GAINED = 1,
            WINDOW_EVENT_DEICONIFIED = 2,
            set_listener = function(fn)
                listener = fn
            end,
        }
        _G.sys = {
            get_sys_info = function()
                return { system_name = "HTML5" }
            end,
            get_config_number = function(_, default)
                return default
            end,
        }
        core.update = function() end
        core.init = function(_, options)
            return {
                error_options = options,
                warn = function(message)
                    table.insert(warnings, message)
                end,
                _record_frame = function(_, ms)
                    table.insert(samples, ms)
                end,
                _record_hang = function() end,
                _record_app_start = function() end,
            }
        end
        local sdk = dofile("duckpanel_defold/init.lua")
        local client = sdk.init("abc", { app_version = "1" })
        sdk.update(0)
        for event = 1, 2 do
            listener(nil, event)
            sdk.update(0.5)
            sdk.update(0.016)
        end
        assert.same({ "socket unavailable, using frame dt only" }, warnings)
        assert.same({ 16, 16 }, samples)
        assert.equals(1032, client.error_options.clock.monotonic_ms())
    end)
end)
