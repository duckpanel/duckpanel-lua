describe("Defold shell timing", function()
    local previous_http = _G.http
    local sdk, listener, starts, loads, posts, screens
    local sys, socket, window, hash, msg = _G.sys, _G.socket, _G.window, _G.hash, _G.msg
    local services, core = package.loaded["duckpanel_defold.services"], package.loaded["duckpanel.init"]
    after_each(function()
        _G.http = previous_http
        _G.sys, _G.socket, _G.window, _G.hash, _G.msg = sys, socket, window, hash, msg
        package.loaded["duckpanel_defold.services"], package.loaded["duckpanel.init"] = services, core
    end)
    before_each(function()
        starts, loads, posts, screens = {}, {}, {}, {}
        _G.sys = {
            get_sys_info = function()
                return {}
            end,
            get_config_string = function() end,
            get_config_number = function()
                return 0.5
            end,
        }
        _G.socket = {
            gettime = function()
                return 0
            end,
        }
        _G.window = {
            WINDOW_EVENT_ICONFIED = 1,
            WINDOW_EVENT_FOCUS_GAINED = 2,
            WINDOW_EVENT_DEICONIFIED = 3,
            set_listener = function(fn)
                listener = fn
            end,
        }
        _G.hash = function(s)
            return s
        end
        _G.msg = {
            post = function(url, id)
                table.insert(posts, { url, id })
            end,
        }
        package.loaded["duckpanel_defold.services"] = { clock = {}, storage = function() end }
        package.loaded["duckpanel.init"] = {
            init = function(_, options)
                return {
                    error_options = options,
                    close = function() end,
                    _record_frame = function() end,
                    _record_hang = function() end,
                    _record_app_start = function(_, ms, kind)
                        table.insert(starts, { ms, kind })
                    end,
                    _record_screen_load = function(_, ms)
                        table.insert(loads, ms)
                    end,
                }
            end,
            update = function() end,
            screen = function(name)
                table.insert(screens, name)
            end,
        }
        sdk = dofile("duckpanel_defold/init.lua")
    end)

    it("passes HTTP arguments and results through and measures callback time", function()
        local client = sdk.init("key")
        local args, measured
        _G.http = {
            request = function(...)
                args = { ... }
                return 17
            end,
        }
        client._measure_call = function(_, ...)
            measured = { ... }
        end
        local headers, options, instance, response = {}, {}, {}, { status = 201 }
        local function callback(owner, id, result)
            assert.equals(instance, owner)
            assert.equals(17, id)
            assert.equals(response, result)
            return "done"
        end
        assert.equals(17, sdk.http_request("url", "POST", callback, headers, "data", options))
        assert.equals("url", args[1])
        assert.equals("POST", args[2])
        assert.equals(headers, args[4])
        assert.equals("data", args[5])
        assert.equals(options, args[6])
        sdk.update(0.025)
        assert.equals("done", args[3](instance, 17, response))
        assert.same({ "url", "POST", 25, 201 }, measured)
    end)

    it("forwards the HTTP callback without counting the call after opt-out", function()
        local reply, sent
        _G.http = {
            request = function(_, _, callback)
                reply = callback
            end,
        }
        local services_stub = package.loaded["duckpanel_defold.services"]
        services_stub.clock.now_ms = _G.socket.gettime
        services_stub.transport = {
            send = function()
                sent = true
            end,
        }
        package.loaded["duckpanel.init"].init = require("duckpanel.client").new
        local client = sdk.init("abc", { performance_sample_rate = 1 })
        local measure = spy.on(client, "_measure_call")
        local record = spy.on(client, "_record_call")
        local instance, response = {}, { status = 200 }
        sdk.http_request("https://192.0.2.1/play", "GET", function(owner, id, result)
            assert.equals(instance, owner)
            assert.equals(17, id)
            assert.equals(response, result)
            return "done"
        end)
        client:opt_out()
        assert.equals("done", reply(instance, 17, response))
        assert.spy(measure).was_not.called()
        assert.spy(record).was_not.called()
        client:close()
        assert.same({}, client.state.queue)
        assert.same({}, client.state.outbox)
        assert.is_nil(sent)
    end)

    it("reports no answer for zero and invalid statuses and isolates measurement errors", function()
        local client = sdk.init("key")
        local status, measured
        _G.http = {
            request = function(_, _, callback)
                return callback(nil, 1, { status = status })
            end,
        }
        client._measure_call = function(_, _, _, _, code)
            measured = { code }
            error("measurement failed")
        end
        for _, value in ipairs({ 0, "200" }) do
            status, measured = value, nil
            assert.equals(
                1,
                sdk.http_request("url", "GET", function(_, id)
                    return id
                end)
            )
            assert.same({}, measured)
        end
    end)

    it("requests before init and while opted out", function()
        _G.http = {
            request = function(_, _, callback)
                callback(nil, 1, {})
                return 1
            end,
        }
        assert.equals(1, sdk.http_request("url", "GET"))
        local client = sdk.init("key")
        local measured = false
        client.out = true
        client._measure_call = function()
            measured = true
        end
        assert.equals(1, sdk.http_request("url", "GET"))
        assert.is_false(measured)
    end)

    it("counts two steps from init and each iconified return", function()
        sdk.init("key")
        listener(nil, 2)
        sdk.update(0.01)
        assert.same({}, starts)
        sdk.update(0.02)
        sdk.update(0.01)
        assert.same({ { 30, "cold" } }, starts)
        listener(nil, 1)
        sdk.update(0.1)
        listener(nil, 2)
        sdk.update(0.01)
        listener(nil, 3)
        assert.equal(1, #starts)
        sdk.update(0.03)
        sdk.update(0.01)
        assert.same({ { 30, "cold" }, { 40, "warm" } }, starts)
    end)

    it("times only the latest proxy through two updates after matching delivery", function()
        local url = { socket = 1, path = 2, fragment = 3 }
        sdk.load_proxy(url, "before")
        sdk.on_message("proxy_loaded", {}, url)
        assert.same({ { url, "async_load" } }, posts)
        sdk.init("key")
        sdk.screen("plain")
        sdk.update(0.01)
        sdk.update(0.01)
        assert.same({}, loads)
        sdk.load_proxy({ socket = 1, path = 2, fragment = 4 }, "old")
        sdk.load_proxy(url, "Level 1")
        assert.same({ "plain", "old", "Level 1" }, screens)
        sdk.on_message("proxy_loaded", {}, { socket = 1, path = 2, fragment = 4 })
        sdk.on_message("other", {}, url)
        sdk.update(0.01)
        sdk.update(0.01)
        sdk.on_message("proxy_loaded", {}, { socket = 1, path = 2, fragment = 3 })
        sdk.update(0.01)
        assert.same({}, loads)
        sdk.update(0.01)
        sdk.update(0.01)
        assert.same({ 40 }, loads)
    end)
end)
