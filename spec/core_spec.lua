local oracle = require("dkjson")
local json = require("duckpanel.json")
local wire = require("duckpanel.wire")
local validate = require("duckpanel.validate")
local ttl = require("duckpanel.ttl")
local sha = require("duckpanel.sha256")
local function fixture(path)
    local dir = os.getenv("DUCKPANEL_CONTRACT") or ".cache/sdk-contract-v1.2.0"
    local f = assert(io.open(dir .. "/fixtures/" .. path .. ".json"))
    local data = f:read("*a")
    f:close()
    return data
end

it("round trips JSON and rejects malformed inputs", function()
    assert.equal("[3,3,{},[],null]", json.encode(json.decode("[3,3.0,{},[],null]")))
    assert.equal("😀", json.decode('"\\ud83d\\ude00"'))
    for _, bad in ipairs({ "[1,]", "01", "1.", "true false", '"\\ud800"', '"\n"', '{"a":', "1e999" }) do
        assert.has_error(function()
            json.decode(bad)
        end)
    end
    for _, bad in ipairs({ "\192\128", "\237\160\128", "\244\144\128\128", "\226" }) do
        assert.has_error(function()
            json.encode(bad)
        end)
    end
end)

it("round trips 2000 generated values through independent decoders", function()
    local seed = 123
    local function random(n)
        seed = seed * 16807 % 2147483647
        return seed % n + 1
    end
    local function generate(depth)
        local kind = random(depth > 0 and 5 or 3)
        if kind == 1 then
            return random(100000) / 8
        end
        if kind == 2 then
            return random(2) == 1
        end
        if kind == 3 then
            return '"\\雪😀' .. string.char(random(128) - 1, random(32) - 1)
        end
        local t = {}
        for i = 1, random(4) do
            t[kind == 4 and i or "key" .. i] = generate(depth - 1)
        end
        return t
    end
    for _ = 1, 2000 do
        local value = generate(3)
        local s = json.encode(value)
        assert.same(value, (oracle.decode(s)))
        assert.same(value, json.decode(s))
    end
end)

it("hashes storage keys", function()
    assert.equal("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", sha(""))
    assert.equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", sha("abc"))
    assert.equal(
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
        sha("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
    )
end)

it("builds contract requests", function()
    for _, name in ipairs({ "plain", "dropped", "error", "identify", "properties", "ttl" }) do
        local raw = fixture("requests/" .. name)
        local expected = oracle.decode(raw)
        assert.equal(expected._url, wire.url("", "test"))
        expected._url = nil
        local events = {}
        for i, e in ipairs(json.decode(raw).events) do
            events[i] = wire.event(e.event, e.time, e.distinct_id, e.props, e.ttl_days)
        end
        local actual = oracle.decode(
            wire.batch(expected.batch_id, events, expected.sdk.dropped, expected.sdk.name, expected.sdk.version)
        )
        assert.same(expected, actual)
        if name == "error" then
            assert.equal("array", getmetatable(actual.events[1].props["$frames"]).__jsontype)
        end
    end
    assert.matches('"props":{}', json.encode(wire.event("x", 1, "id", {})), 1, true)
    assert.equal("/v1/batch?key=a%26b", wire.url("/", "a&b"))
    assert.same(
        { name = "lua", version = "0.1.0" },
        oracle.decode(wire.batch("id", { wire.event("x", 1, "id", {}) }, 0)).sdk
    )
end)

it("checks names and serialized property values", function()
    assert.is_nil(validate.event(("😀"):rep(255), {}))
    for _, name in ipairs({ "", "$error", ("😀"):rep(256), "\255" }) do
        assert.is_string(validate.event(name, {}))
    end
    local limit = ("é"):rep(4095)
    assert.is_nil(validate.event("x", { v = limit, d = { { { 1 } } } }))
    local cycle = {}
    cycle.x = cycle
    for _, v in ipairs({ limit .. "a", { { { { 1 } } } }, 0 / 0, math.huge, -math.huge, cycle, { math.huge } }) do
        assert.is_string(validate.event("x", { v = v }))
    end
end)

it("checks 255 properties after merging with caller precedence", function()
    local caller = { a = 4 }
    for i = 1, 252 do
        caller["p" .. i] = i
    end
    local function merged()
        return wire.merge({ a = 1, b = 1 }, { a = 2, b = 2 }, "session", caller)
    end
    assert.equal(4, merged().a)
    assert.equal(2, merged().b)
    assert.is_nil(validate.event("x", merged()))
    caller.extra = true
    assert.is_string(validate.event("x", merged()))
end)

it("converts UTC calendar months and checks lifetime limits", function()
    local cases = oracle.decode(fixture("ttl-cases"))
    assert.equal(8, #cases)
    local warnings = {}
    local function warn(s)
        table.insert(warnings, s)
    end
    for _, c in ipairs(cases) do
        assert.equal(c.days, ttl.days(c.ttl, c.time_ms))
        assert.equal(c.init_valid ~= false, ttl.valid(c.ttl, c.time_ms, warn) ~= nil)
        assert.equal(c.event_days or c.days, ttl.for_event(c.ttl, "open", nil, c.time_ms, warn))
    end
    assert.equal(1, #warnings)
    assert.equal(29, ttl.days({ months = 1 }, 1769817600000 - 1))
    local invalid = {
        1,
        false,
        {},
        { weeks = -1 },
        { days = 0 },
        { days = 3651 },
        { days = 1.2 },
        { days = 0 / 0 },
        {
            days = 1,
            hours = 1,
        },
    }
    for _, v in ipairs(invalid) do
        assert.is_nil(ttl.valid(v, 0, warn))
    end
    assert.equal(10, #warnings)
    assert.equal(
        "duckpanel: ttl must be { months, weeks, days } in whole numbers, adding up to 1 to 3650 days; ignored",
        warnings[1]
    )
    assert.equal(2, ttl.for_event({ days = 5 }, "open", { days = 2 }, 0, warn))
    assert.equal(5, ttl.for_event({ days = 5 }, "$identify", { days = 2 }, 0, warn))
end)

it("masks ASCII identifiers and preserves route separators", function()
    local route = require("duckpanel").route_name
    assert.is_nil(route(42))
    for path, expected in pairs({
        [""] = "/",
        ["?x=1"] = "/",
        ["#top"] = "/",
        ["/orders/8841"] = "/orders/*",
        ["/orders/8841?tab=items"] = "/orders/*",
        ["/docs/v1/intro#top"] = "/docs/v1/intro",
        ["/settings/profile"] = "/settings/profile",
        ["/u/3f2a9c1e-8b7d-4c6a-9e5f-1a2b3c4d5e6f/edit"] = "/u/*/edit",
        ["/blog/2024/12/my-post"] = "/blog/*/*/my-post",
        ["/level_1"] = "/level_1",
        ["/"] = "/",
        ["//é1234567890123456/42/"] = "//é1234567890123456/*/",
    }) do
        assert.equal(expected, route(path))
    end
    if os.setlocale("en_US.ISO8859-1", "ctype") then
        local result = route("//é1234567890123456/42/")
        os.setlocale("C", "ctype")
        assert.equal("//é1234567890123456/*/", result)
    end
end)

it("recognizes numeric, UUID, hex and token identifiers", function()
    for _, s in ipairs({
        "8841",
        "3f2a9c1e-8b7d-4c6a-9e5f-1a2b3c4d5e6f",
        "9fceb02d0ae598e95dc970b74767f19372d61af8",
        "abcDEF123456ghiJKL",
        "abcdef123456",
    }) do
        assert.is_true(wire.id_like(s))
    end
    for _, s in ipairs({ "deadbeefcafe", "report-2024", "level_1", "v1", "٣٣", "１２", "é1234567890123456" }) do
        assert.is_false(wire.id_like(s))
    end
end)

describe("endpoint names before init", function()
    local name = require("duckpanel").endpoint_name

    it("normalizes authorities and routes", function()
        local cases = {
            ["https://api.example.com/users/8841/orders"] = "api.example.com/users/*/orders",
            ["https://API.Example.com/v1/users"] = "api.example.com/v1/users",
            ["https://api.example.com:443/a"] = "api.example.com/a",
            ["http://localhost:8080/items/42?x=1#f"] = "localhost:8080/items/*",
            ["http://localhost:80/items"] = "localhost/items",
            ["https://u:p@api.example.com/x"] = "api.example.com/x",
            ["https://api.example.com/orders/3f2a9c1e-8b7d-4c6a-9e5f-1a2b3c4d5e6f"] = "api.example.com/orders/*",
            ["https://api.example.com/commits/9fceb02d0ae598e95dc970b74767f19372d61af8"] = "api.example.com/commits/*",
            ["https://api.example.com/files/deadbeefcafe"] = "api.example.com/files/deadbeefcafe",
            ["https://api.example.com/tokens/abcDEF123456ghiJKL"] = "api.example.com/tokens/*",
            ["https://api.example.com/v2/report-2024"] = "api.example.com/v2/report-2024",
            ["https://api.example.com"] = "api.example.com/",
            ["https://api.example.com/search?q=1"] = "api.example.com/search",
            ["http://[::1]:8080/a/1"] = "[::1]:8080/a/*",
        }
        for url, expected in pairs(cases) do
            assert.equals(expected, name(url))
        end
    end)

    it("requires a URL with a host", function()
        for _, url in ipairs({ "not a url", 42, "https://", "https://:80/a" }) do
            assert.is_nil(name(url))
        end
    end)
end)
