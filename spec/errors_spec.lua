local dp = require("duckpanel")
local json = require("duckpanel.json")
describe("manual errors", function()
    local o, now, warnings
    before_each(function()
        now, warnings = 0, {}
        o = {
            clock = {
                now_ms = function()
                    return now
                end,
            },
            logger = function(s)
                table.insert(warnings, s)
            end,
            flush_at = 500,
        }
    end)
    local function last(c)
        local q = c.state.queue
        assert.equal("$error", q[#q].event)
        return q[#q].props
    end
    it("keeps the report screen set by before_send", function()
        o.before_send = function(p)
            p["$screen_name"] = "Checkout"
            return p
        end
        local c = dp.new("abc", o)
        c:screen("Shop")
        c:capture_error("oops")
        assert.equal("Checkout", last(c)["$screen_name"])
    end)
    it("omits the screen when before_send removes it", function()
        o.before_send = function(p)
            p["$screen_name"] = nil
            return p
        end
        local c = dp.new("abc", o)
        c:screen("Shop")
        c:capture_error("oops")
        assert.is_nil(last(c)["$screen_name"])
    end)
    it("keeps release fields removed by before_send out of errors", function()
        o.release, o.update_id = "r1", "u1"
        o.before_send = function(p)
            p["$release"], p["$update_id"] = nil, nil
            return p
        end
        local c = dp.new("abc", o)
        c:capture_error("oops")
        local p = last(c)
        assert.is_nil(p["$release"])
        assert.is_nil(p["$update_id"])
    end)
    it("includes the current screen in reports and before_send", function()
        local seen
        o.before_send = function(p)
            seen = p["$screen_name"]
            return p
        end
        local c = dp.new("abc", o)
        c:capture_error("first")
        assert.is_nil(last(c)["$screen_name"])
        now = 123
        c:screen("Order 8841")
        c:capture_error("second")
        assert.equal("Order 8841", seen)
        assert.equal(seen, last(c)["$screen_name"])
        assert.same({ t = 123, kind = "screen", message = seen }, last(c)["$trail"][2])
    end)

    it("limits screens by code point and ignores invalid names", function()
        local c = dp.new("abc", o)
        local ducks = string.rep("🦆", 200)
        local function check(name, expected, count)
            c:screen(name)
            c:capture_error("test")
            assert.equal(expected, last(c)["$screen_name"])
            assert.equal(count, #warnings)
        end
        check(string.rep("x", 300), string.rep("x", 200), 1)
        check(ducks, ducks, 1)
        check(ducks .. "🦆", ducks, 2)
        check("", ducks, 3)
        check(42, ducks, 4)
        check("\255", ducks, 5)
    end)

    it("retains screens across reset and consent changes without recording opted-out crumbs", function()
        local c = dp.new("abc", o)
        c:screen("Home")
        c:reset()
        c:capture_error("reset")
        assert.equal("Home", last(c)["$screen_name"])
        c:opt_out()
        c:opt_in()
        c:capture_error("back")
        assert.equal("Home", last(c)["$screen_name"])
        c:opt_out()
        c:screen("Menu")
        assert.equal(0, #c.trail)
        c:opt_in()
        c:capture_error("menu")
        assert.equal("Menu", last(c)["$screen_name"])
        assert.equal(0, #last(c)["$trail"])
    end)
    it("journals handled reports and every queued event crumb", function()
        local files = {}
        o.storage = {
            read = function(k)
                return files[k]
            end,
            write = function(k, v)
                files[k] = v
                return true
            end,
            append = function(k, v)
                files[k] = (files[k] or "") .. v
                return true
            end,
            remove = function(k)
                files[k] = nil
            end,
        }
        o.environment, o.release, o.app_version = "development", "2+3", "2"
        o.capture_errors = false
        local c = dp.new("abc", o)
        c:track("step", { index = 2 })
        c:identify("id")
        c:capture_error("failure", { code = 7 })
        local p = last(dp.new("abc", o))
        assert.same({ "failure", true, false, "development", "2+3", "2", 7 }, {
            p["$error_message"],
            p["$handled"],
            p["$fatal"],
            p["$environment"],
            p["$release"],
            p["$app_version"],
            p["$context"].code,
        })
        assert.same({ index = 2 }, p["$trail"][1].data)
        assert.equal("$identify", p["$trail"][2].message)
        c:capture_error("again")
        assert.equal("$error", last(c)["$trail"][3].message)
    end)
    it("clears both ways and isolates hooks", function()
        local calls = 0
        o.before_send = function()
            calls = calls + 1
            error("oops")
        end
        local c = dp.new("abc", o)
        c:track("x")
        c:opt_in()
        assert.equal(0, #c.trail)
        c:track("x")
        c:opt_out()
        assert.equal(0, #c.trail)
        c:capture_error("ignored")
        assert.equal(0, calls)
        c:opt_in()
        c:capture_error("bad")
        assert.matches("^duckpanel: ", warnings[1])
    end)
    it("discards a pending report across a consent change in the hook", function()
        local c
        o.before_send = function(p)
            c:opt_out()
            c:opt_in()
            return p
        end
        c = dp.new("abc", o)
        c:capture_error("private")
        assert.equal(0, c.count)
        assert.equal(0, c.limiter.count)
    end)
    it("keeps newest crumbs and app frames within the serialized budget", function()
        local c = dp.new("abc", o)
        for i = 1, 101 do
            c:track("step", { i = i, text = string.rep("a", 1800) })
        end
        c:capture_error("big")
        local p = last(c)
        local trail = p["$trail"]
        assert.is_true(#json.encode(p) <= 65536)
        assert.is_true(#trail < 100)
        assert.equal(101, trail[#trail].data.i)
        assert.is_true(p["$frames"][1].in_app)
    end)
    it("limits after edits and discards in a sliding window", function()
        local i = 0
        o.before_send = function(p)
            i = i + 1
            if i > 2 then
                p["$error_message"] = "same"
                return p
            end
        end
        local c = dp.new("abc", o)
        local function capture()
            c:capture_error(i)
        end
        for _ = 1, 3 do
            capture()
        end
        now = 100
        for _ = 1, 6 do
            capture()
        end
        assert.equal(5, c.count)
        now = 60000
        capture()
        capture()
        assert.equal(6, c.count)
        assert.equal(2, last(c)["$repeats"])
        assert.is_nil(last(c)["$app_version"])
    end)
    it("admits a new key at capacity and evicts the least recently seen", function()
        local c = dp.new("abc", o)
        for i = 1, 1001 do
            c:capture_error("message" .. i, { traceback = "game.lua:1: in main chunk" })
        end
        assert.equal(1001, c.count)
        local n = 0
        for k in pairs(c.limiter.keys) do
            assert.is_nil(k:find('"message1"', 1, true))
            n = n + 1
        end
        assert.equal(1000, n)
    end)
    it("bounds UTF-8 fields, context, frames and merged bytes", function()
        local c = dp.new("abc", o)
        local big = string.rep("界", 3000)
        local props = {}
        for i = 1, 9 do
            props["large" .. i] = string.rep("x", 8000)
        end
        c:register(props)
        c:capture_error(big, {
            traceback = "duckpanel/init.lua:1: in main chunk\n" .. big .. ":2: in function 'play'\n" .. string.rep(
                "game.lua:3: in main chunk\n",
                105
            ),
        })
        local p = last(c)
        assert.is_nil(p.large1)
        assert.equal(8190, #p["$error_message"])
        assert.equal(100, #p["$frames"])
        assert.equal(1023, #p["$frames"][1].file)
        assert.equal("play", p["$frames"][1]["function"])
        c:capture_error("big", { data = string.rep("x", 70000) })
        assert.is_true(#json.encode(last(c)) <= 65536)
        assert.is_nil(last(c)["$context"])
    end)
    it("shortens disk paths after deciding in_app", function()
        local c = dp.new("abc", o)
        local function frame(file)
            c:capture_error(file, file .. ":1: in main chunk\n/app/duckpanel/init.lua:2: in main chunk")
            return last(c)["$frames"][1]
        end
        assert.equal("/main.lua", frame("/app/main.lua").file)
        assert.equal("/main.lua", frame(".../x/y/main.lua").file)
        local sdk = last(c)["$frames"][2]
        assert.is_false(sdk.in_app)
        assert.equal("/init.lua", sdk.file)
        assert.equal("/main", frame([[C:\app\main]]).file)
        assert.equal("/main", frame("C:/app/main").file)
        assert.equal("/main", frame([[\\server\share\main]]).file)
        assert.equal("/main", frame("file:///app/main?q=/x#y").file)
        assert.equal("/main", frame("../app/main").file)
        assert.equal("/main", frame([[game\..\main]]).file)
        assert.is_nil(frame("/app/").file)
        assert.is_nil(frame([[C:\app\]]).file)
    end)

    it("preserves relative files, script URLs and chunk names", function()
        local c = dp.new("abc", o)
        for _, file in ipairs({
            "main.lua",
            "game/main.lua",
            "http://example.test/main?q",
            "https://example.test/main#x",
            '[string "..."]',
            "[C]",
        }) do
            c:capture_error(file, file .. ":1: in main chunk")
            assert.equal(file, last(c)["$frames"][1].file)
        end
    end)

    it("shortens a real runtime position before the hook and keeps the hook edit", function()
        local seen
        o.before_send = function(p)
            seen = p["$error_message"]
            p["$error_message"] = "/custom/script.lua:2: edited"
            return p
        end
        local c = dp.new("abc", o)
        local chunk = assert((loadstring or load)('error("boom /app/data")', "@/app/main.lua"))
        local ok, err = pcall(chunk)
        assert.is_false(ok)
        c:capture_error(err)
        assert.equal("/main.lua:1: boom /app/data", seen)
        assert.equal("/custom/script.lua:2: edited", last(c)["$error_message"])
    end)

    it("shortens anonymous function locations", function()
        local c = dp.new("abc", o)
        local function name(file)
            c:capture_error("boom", "main.lua:3: in function <" .. file .. ":12>")
            return last(c)["$frames"][1]["function"]
        end
        assert.equal("function </main.lua:12>", name("...tail/app/main.lua"))
        assert.equal("function </main.lua:12>", name("/app/main.lua"))
        assert.equal("function <?:12>", name("/app/"))
    end)

    it("only shortens a leading string position", function()
        local c = dp.new("abc", o)
        local function message(err)
            c:capture_error(err)
            return last(c)["$error_message"]
        end
        assert.equal("/main.lua:3: boom", message([[C:\app\main.lua:3: boom]]))
        assert.equal("/main.lua:3: boom", message("...tail/app/main.lua:3: boom"))
        for _, value in ipairs({
            "boom",
            "failed at /app/main.lua:3: boom",
            "app/main.lua:3: boom",
            '[string "..."]:1: boom',
            setmetatable({}, {
                __tostring = function()
                    return "/app/main.lua:3: boom"
                end,
            }),
        }) do
            assert.equal(tostring(value), message(value))
        end
    end)

    it("keeps frames with unknown lines", function()
        local c = dp.new("abc", o)
        c:capture_error("bad", "app.lua:0: in function 'f'")
        assert.same({ file = "app.lua", ["function"] = "f", in_app = true }, last(c)["$frames"][1])
    end)
    it("leaves no error on wrapped exit", function()
        local pipe = assert(io.popen("mktemp -d"))
        local dir = assert(pipe:read("*l"))
        pipe:close()
        local interpreter = rawget(_G, "jit") and "luajit" or "lua"
        local child = assert(io.popen(interpreter .. " -", "w"))
        child:write(string.format(
            [[
package.path = %q
local dp = require("duckpanel")
local c = dp.init("abc", { storage = dp.io_storage(%q), clock = { now_ms = function() return 1 end } })
c:track("saved")
dp.wrap(function() os.exit(0) end)()
error("exit returned")
]],
            package.path,
            dir
        ))
        local ok = child:close()
        local storage = dp.io_storage(dir)
        local c = dp.new("abc", o)
        local saved = (storage.read(c.file) or "") .. (storage.read(c.journal) or "")
        storage.remove(c.file)
        storage.remove(c.journal)
        assert(os.remove(dir))
        assert(ok)
        assert.matches("saved", saved)
        assert.is_nil(saved:find("$error", 1, true))
    end)
    it("keeps distinct app sites and rethrows wrapped values", function()
        local seen = {}
        o.before_send = function(p)
            seen[#seen + 1] = p["$mechanism"]
            return p
        end
        local c = dp.init("abc", o)
        c:capture_error("a")
        dp.capture_error("a")
        local a, b = c.state.queue[1].props["$frames"][1], last(c)["$frames"][1]
        assert.matches("errors_spec.lua", a.file)
        assert.equal(a.file, b.file)
        assert.are_not.equal(a.line, b.line)
        local token = {}
        local line
        local f = dp.wrap(function(x)
            if x then
                line = debug.getinfo(1, "l").currentline + 1
                error(x, 0)
            end
            return 1, nil, 3
        end)
        assert.same({ 1, nil, 3 }, { f() })
        local ok, err = pcall(f, token)
        assert.is_false(ok)
        assert.equal(token, err)
        local p = last(c)
        assert.is_false(p["$handled"])
        assert.is_false(p["$fatal"])
        assert.matches("errors_spec.lua", p["$frames"][1].file)
        assert.is_true(p["$frames"][1].in_app)
        assert.equal(line, p["$frames"][1].line)
        for _, frame in ipairs(p["$frames"]) do
            assert.is_nil(frame.column)
        end
        assert.equal("exception", c.state.queue[1].props["$mechanism"])
        assert.equal("exception", p["$mechanism"])
        assert.same({ "exception", "exception", "exception" }, seen)
    end)
    it("rethrows interrupts without reporting them", function()
        local sdk = dofile("duckpanel/init.lua")
        local c = sdk.init("abc", o)
        local count = c.count
        local fail = sdk.wrap(function(message)
            error(message, 0)
        end)
        for _, message in ipairs({ "interrupted!", "x.lua:3: interrupted!" }) do
            assert.same({ false, message }, { pcall(fail, message) })
            assert.equal(count, c.count)
        end
        assert.same({ false, "game interrupted!" }, { pcall(fail, "game interrupted!") })
        assert.equal(count + 1, c.count)
    end)

    describe("native frames", function()
        local function native(index, addr)
            return { kind = "native", module = index, addr = addr or "0xffffffffffffffff" }
        end
        local function capture(stack, modules)
            o.before_send = function(p)
                p["$frames"], p["$modules"] = stack, modules
                return p
            end
            local c = dp.new("abc", o)
            c:capture_error("crash")
            local encoded = json.encode(last(c))
            assert.is_true(#encoded <= 65536)
            local p = json.decode(encoded)
            local frames, list = p["$frames"], p["$modules"]
            assert.matches("^%[", json.encode(frames))
            assert.is_true(#frames <= 100)
            if list then
                assert.matches("^%[", json.encode(list))
                assert.is_true(#list <= 50 and #json.encode(list) <= 16384)
                for _, m in ipairs(list) do
                    assert.is_true(#json.encode(m) <= 512)
                    assert.matches("^0x[0-9a-f]+$", m.base)
                    assert.is_true(#m.base <= 18)
                end
            end
            local used = 0
            for _, f in ipairs(frames) do
                if f.kind == "native" then
                    assert.matches("^0x[0-9a-f]+$", f.addr)
                    assert.is_true(#f.addr <= 18)
                    assert.is_true(f.module % 1 == 0 and f.module >= 0 and f.module < #list and f.module <= used)
                    if f.module == used then
                        used = used + 1
                    end
                end
            end
            assert.equal(used, list and #list or 0)
            return frames, list
        end
        local game = { name = "game", base = "0x1" }
        local text = { kind = "text", file = "game.lua" }
        it("remaps by first use and strips extra module fields", function()
            local frames, list = capture({ native(2), text, native(0), native(2) }, {
                game,
                { name = "unused", base = "0x2" },
                { name = "lib", base = "0x3", debug_id = "id", path = "private" },
            })
            assert.same({ native(0), text, native(1), native(0) }, frames)
            assert.same({ { name = "lib", base = "0x3" }, game }, list)
        end)
        it("drops dotnet and unknown kinds while preserving native and text frames", function()
            local plain = { file = "main.lua" }
            local dotnet = { kind = "dotnet", module = 1, token = 1, il = 0 }
            local unknown = { kind = "unknown", module = 0, addr = "0x1" }
            local frames = capture({ plain, dotnet, native(0), unknown, text }, { game, { name = "unused" } })
            assert.same({ plain, native(0), text }, frames)
        end)
        it("drops invalid addresses and indices", function()
            local frames, list = capture({
                native(0, "0X1"),
                native(0, "0x"),
                native(0, "0x123456789abcdef01"),
                native(0, 1),
                native(),
                native(1),
                native(-1),
                native(0.5),
                native("0"),
            }, { game })
            assert.equal(0, #frames)
            assert.is_nil(list)
        end)
        it("drops frames with malformed modules", function()
            local frames, list = capture(
                { native(0), native(1), native(2), native(3) },
                { { name = 1, base = "0x1" }, { name = "lib" }, { name = "lib", base = "0xA" }, 42 }
            )
            assert.equal(0, #frames)
            assert.is_nil(list)
        end)
        it("preserves text without a usable module array or native frames", function()
            local plain = { line = 1 }
            local frames, list = capture({ plain, native(0), text }, game)
            assert.same({ plain, text }, frames)
            assert.is_nil(list)
            frames, list = capture({ plain, text }, { game })
            assert.same({ plain, text }, frames)
            assert.is_nil(list)
        end)
        local function many(prefix)
            local stack, modules = {}, {}
            for i = 1, 60 do
                stack[i] = native(i - 1)
                modules[i] = { name = prefix .. i, base = string.format("0x%x", i) }
            end
            return stack, modules
        end
        it("limits distinct modules but keeps later references", function()
            local stack, modules = many("lib")
            stack[61] = native(0)
            local frames, list = capture(stack, modules)
            assert.equal(50, #list)
            assert.equal(51, #frames)
            assert.equal(0, frames[51].module)
        end)
        it("cuts UTF-8 names and bounds encoded entries and the list", function()
            local name = string.rep("a", 399)
            local stack, modules = many(name .. "é")
            modules[1].name = string.rep('"', 400)
            modules[2].name = name .. "bc"
            local frames, list = capture(stack, modules)
            assert.equal(name .. "b", list[1].name)
            assert.equal(name, list[2].name)
            assert.is_true(#list < 50 and #list == #frames)
        end)
        it("removes modules orphaned when deep frames are trimmed", function()
            local stack, modules = many("lib")
            for _, f in ipairs(stack) do
                f["function"] = string.rep("x", 1024)
                f.file = string.rep("y", 1024)
            end
            local frames, list = capture(stack, modules)
            assert.is_true(#frames > 0 and #frames < 50)
            assert.equal(#frames, #list)
        end)
    end)
end)
