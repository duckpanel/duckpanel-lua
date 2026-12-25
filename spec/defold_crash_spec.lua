local dp = require("duckpanel")
local json = require("duckpanel.json")
local record = require("duckpanel_defold.crash")

describe("Defold previous crash", function()
    local api, stack, modules, extra, field, saved, warnings, released, client, now
    local function new_client(options)
        options = options or {}
        options.clock = {
            now_ms = function()
                return now
            end,
        }
        options.flush_at = 500
        options.logger = function(s)
            table.insert(warnings, s)
        end
        client = dp.new("abc", options)
    end
    before_each(function()
        stack = { "0x101", "0x202", "0X02AB", "0x100" }
        modules = { { name = "game", address = "0x100" }, { name = "lib", address = "0x200" } }
        extra = [[0 game 0x101 OnCrash + 3
1 lib 0x202 _sigtramp + 1
2 lib 0x0002ab Run + 4
game(Start+0x1) [0x100]
play.script:42: update]]
        field, saved, warnings, released, now = "Play", {}, {}, nil, 0
        api = {
            load_previous = function()
                return 1
            end,
            get_signum = function()
                return 11
            end,
            get_backtrace = function()
                return stack
            end,
            get_modules = function()
                return modules
            end,
            get_extra_data = function()
                return extra
            end,
            get_user_field = function(h, i)
                if h == 1 and i == 31 then
                    return field
                elseif h == 1 then
                    return saved[i]
                end
            end,
            set_user_field = function(i, s)
                if i == 31 then
                    field = s
                else
                    saved[i] = s
                end
            end,
            release = function(h)
                released = h
            end,
        }
        new_client()
    end)
    local function report()
        record.report_previous(client, api)
        assert.equal(1, released)
        assert.equal("", field)
        local q = client.state.queue
        return json.decode(json.encode(q[#q].props))
    end
    it("uses accounts loaded before new calls and recovery hooks", function()
        local files = {}
        local storage = {
            read = function(k)
                return files[k]
            end,
            write = function(k, v)
                files[k] = v
                return true
            end,
        }
        new_client({ storage = storage })
        client:group("company", "acme")
        saved = { [30] = client.session }
        new_client({
            storage = storage,
            before_send = function(r)
                client:group("company", "other")
                return r
            end,
        })
        client:group("company", "current")
        assert.same({ company = "acme" }, report()["$groups"])
        client:track("next")
        assert.same({ company = "other" }, client.state.queue[2].props["$groups"])
    end)
    it("drops the recovered report when before_send resets the client", function()
        new_client({
            before_send = function(r)
                client:reset()
                return r
            end,
        })
        record.report_previous(client, api)
        assert.equals(0, #client.state.queue)
    end)
    it("still cancels recovery when the hook opts out and back in", function()
        new_client({
            before_send = function(r)
                client:opt_out()
                client:opt_in()
                return r
            end,
        })
        record.report_previous(client, api)
        assert.equals(0, #client.state.queue)
    end)
    it("omits new accounts when saved state is missing or unreadable", function()
        for _, raw in ipairs({ false, "{" }) do
            new_client({
                storage = {
                    read = function()
                        return raw
                    end,
                    write = function()
                        return true
                    end,
                },
            })
            client:group("company", "other")
            assert.is_nil(report()["$groups"])
        end
    end)
    it("sends the previous run's release, version and session with an empty trail", function()
        saved = { [28] = "r1", [29] = "1.0.0", [30] = "old-session" }
        new_client({ release = "r2", app_version = "2.0.0" })
        client:track("after")
        local session = client.session
        local p = report()
        assert.equal("r1", p["$release"])
        assert.equal("1.0.0", p["$app_version"])
        assert.equal("old-session", p["$session_id"])
        assert.same({}, p["$trail"])
        assert.equal(session, client.session)
        assert.same({ [26] = "0", [27] = "production", [28] = "r2", [29] = "2.0.0", [30] = session }, saved)
    end)
    it("uses the crashed run's time for the report and its monthly TTL", function()
        saved = { [26] = "1000", [27] = "staging" }
        now = 31 * 86400000 -- February 1
        new_client({ environment = "production", ttl = { months = 1 } })
        local p = report()
        local q = client.state.queue
        assert.equal(1000, q[#q].time)
        assert.equal(31, q[#q].ttl_days)
        assert.is_nil(p["$session_start"])
        client:track("play")
        assert.is_true(q[#q].props["$session_start"])
        assert.equal("staging", p["$environment"])
    end)
    it("uses the current time and omits missing environment on older records", function()
        now = 5000
        for _, value in ipairs({ "", "abc", "0", "-1", "1.5" }) do
            saved = { [26] = value, [27] = "", [28] = "r1", [29] = "1", [30] = "old" }
            field = "Play"
            new_client()
            local p = report()
            local q = client.state.queue
            assert.equal(now, q[#q].time)
            assert.is_nil(p["$environment"])
            assert.equal("r1", p["$release"])
        end
    end)
    it("refreshes the saved time at most once every 500 ms", function()
        now = 1000
        new_client({ environment = "staging" })
        record.remember_run(api, client)
        assert.equal("1000", saved[26])
        assert.equal("staging", saved[27])
        now = 1200
        client:update()
        assert.equal("1000", saved[26])
        now = 1600
        client:update()
        assert.equal("1600", saved[26])
    end)
    it("refreshes the saved time when the clock goes back an hour", function()
        now = 3601000
        record.remember_run(api, client)
        now = now - 3600000
        client:update()
        assert.equal("1000", saved[26])
    end)
    it("leaves out what the previous run did not save", function()
        saved = { [28] = "", [29] = "" }
        new_client({ release = "r2", update_id = "u2", environment = "staging", app_version = "2.0.0" })
        local p = report()
        assert.is_nil(p["$release"])
        assert.is_nil(p["$update_id"])
        assert.is_nil(p["$environment"])
        assert.is_nil(p["$app_version"])
        assert.is_nil(p["$session_id"])
        client:track("next")
        local q = client.state.queue
        assert.equal("2.0.0", q[#q].props["$app_version"])
        assert.equal(client.session, q[#q].props["$session_id"])
    end)
    it("lets an event sent from before_send keep the new run's session", function()
        saved = { [30] = "old-session" }
        new_client({
            before_send = function(r)
                client:track("hook")
                return r
            end,
        })
        local first = client.session
        now = 1800001
        local p = report()
        assert.equal("old-session", p["$session_id"])
        assert.is_not.equal(first, client.session)
        local q = client.state.queue
        assert.equal(client.session, q[#q - 1].props["$session_id"])
        assert.equal(client.session, saved[30])
    end)
    it("saves only values that fit a field and follows the session", function()
        new_client({ release = string.rep("r", 256), app_version = string.rep("v", 255) })
        record.report_previous(client, api)
        assert.same(
            { [26] = "0", [27] = "production", [28] = "", [29] = string.rep("v", 255), [30] = client.session },
            saved
        )
        local first = client.session
        now = 1800001
        client:track("later")
        assert.is_not.equal(first, client.session)
        assert.equal(client.session, saved[30])
        client:reset()
        assert.equal(client.session, saved[30])
    end)
    it("removes handler frames and indexes modules in first-use order", function()
        client:screen("Menu")
        local p = report()
        assert.equal("Play", p["$screen_name"])
        assert.same({ { name = "lib", base = "0x200" }, { name = "game", base = "0x100" } }, p["$modules"])
        assert.same({
            { kind = "native", addr = "0x2ab", module = 0, ["function"] = "Run" },
            { kind = "native", addr = "0x100", module = 1, ["function"] = "Start" },
        }, p["$frames"])
        for _, f in ipairs(p["$frames"]) do
            assert.matches("^0x[0-9a-f]+$", f.addr)
            assert.is_true(#f.addr <= 18 and f.module >= 0 and f.module < #p["$modules"])
        end
        assert.same({}, warnings)
    end)
    it("strips Windows paths and omits unknown names and empty screens", function()
        stack = { "00007FF6ABCD1234" }
        modules = { { name = [[C:\Users\x\game\game.exe]], address = "00007FF6ABCD0000" } }
        extra, field = "unrecognized", ""
        client:screen("Menu")
        local p = report()
        assert.is_nil(p["$screen_name"])
        assert.same({ { name = "game.exe", base = "0x7ff6abcd0000" } }, p["$modules"])
        assert.same({ { kind = "native", addr = "0x7ff6abcd1234", module = 0 } }, p["$frames"])
    end)
    it("chooses the closest lower base independent of ordering at high addresses", function()
        stack = { "0xffffff8000001234" }
        modules = {
            { name = "high", address = "0xffffff8000000000" },
            { name = "low", address = "0x1" },
            { name = "above", address = "0xffffff8000001235" },
        }
        for _ = 1, 2 do
            local frames, used = record.native(api, 1)
            assert.equal(stack[1], frames[1].addr)
            assert.same({ { name = "high", base = "0xffffff8000000000" } }, used)
            modules[1], modules[3] = modules[3], modules[1]
        end
    end)
    it("indexes only modules used by readable frames", function()
        stack = { "0x2ab", "0x002a000100696b24", "0x100" }
        modules[3] = { name = "unused", address = "0x300" }
        local p = report()
        assert.same({ { name = "lib", base = "0x200" }, { name = "game", base = "0x100" } }, p["$modules"])
        assert.same({
            { kind = "native", addr = "0x2ab", module = 0, ["function"] = "Run" },
            { kind = "native", addr = "0x100", module = 1, ["function"] = "Start" },
        }, p["$frames"])
        assert.same({ "duckpanel: previous crash has unreadable native addresses" }, warnings)
    end)
    it("skips unreadable handlers and warns only once for multiple skipped frames", function()
        stack = { "0x101", "0x002a000100696b24", "0xabcd000100696b25" }
        extra = "1 lib 0x002a000100696b24 _sigtramp + 1"
        local p = report()
        assert.same({ "duckpanel: previous crash has unreadable native addresses" }, warnings)
        assert.same({ { kind = "native", addr = "0x101", module = 0 } }, p["$frames"])
        local _, _, skipped = record.native(api, 1)
        assert.is_true(skipped)
    end)
    it("keeps bit 47 when the upper 16 bits are zero", function()
        stack = { "0x0000ffff12345678" }
        local frames, _, skipped = record.native(api, 1)
        assert.equal("0xffff12345678", frames[1].addr)
        assert.is_false(skipped)
    end)
    local cases = {
        unreadable = function()
            stack = { "0x002a000100696b24", "0xabcd000100696b25" }
        end,
        missing = function()
            api.get_modules = nil
        end,
        throwing = function()
            api.get_modules = function()
                error("failed")
            end
        end,
        empty = function()
            modules = {}
        end,
        number = function()
            stack[3] = 123
        end,
        base = function()
            modules[1].address = 123
        end,
        null = function()
            stack[3] = "(nil)"
        end,
        invalid = function()
            stack[3] = "0xZZ"
        end,
        long = function()
            stack[3] = string.rep("1", 17)
        end,
        short = function()
            stack = {}
        end,
        below = function()
            stack[4] = "0xff"
        end,
    }
    for label, change in pairs(cases) do
        it("falls back to text once for " .. label, function()
            change()
            local p = report()
            assert.is_nil(p["$modules"])
            assert.equal("play.script", p["$frames"][1].file)
            assert.same({ "duckpanel: previous crash has no readable native stack" }, warnings)
        end)
    end
    it("releases without sending when opted out", function()
        client:opt_out()
        record.report_previous(client, api)
        assert.equal(1, released)
        assert.equal("", field)
        assert.equal(0, #client.state.queue)
    end)
    it("limits field bytes and tolerates setter errors", function()
        record.remember_screen(api, "Menu")
        assert.equal("Menu", field)
        record.remember_screen(api, string.rep("x", 256))
        assert.equal("", field)
        api.set_user_field = function()
            error("failed")
        end
        record.remember_screen(api, "Play")
    end)
    it("remembers the accepted screen after clearing a missing record", function()
        local old, sys, services, core =
            _G.crash, _G.sys, package.loaded["duckpanel_defold.services"], package.loaded["duckpanel.init"]
        finally(function()
            _G.crash, _G.sys = old, sys
            package.loaded["duckpanel_defold.services"], package.loaded["duckpanel.init"] = services, core
        end)
        api.load_previous = function() end
        _G.crash = api
        _G.sys = {
            get_sys_info = function()
                return {}
            end,
            get_config_string = function() end,
            get_config_number = function()
                return 0.5
            end,
        }
        package.loaded["duckpanel_defold.services"] = {
            clock = {
                now_ms = function()
                    return 0
                end,
            },
            storage = function() end,
        }
        package.loaded["duckpanel.init"] = dofile("duckpanel/init.lua")
        local sdk = dofile("duckpanel_defold/init.lua")
        sdk.init("abc", { logger = function() end })
        assert.equal("", field)
        sdk.screen("Menu")
        sdk.screen("")
        assert.equal("Menu", field)
    end)
end)
