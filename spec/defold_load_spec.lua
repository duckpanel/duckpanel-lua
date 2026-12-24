describe("Defold start and proxy timing", function()
    local sdk, listener, starts, loads, posts, screens
    local sys, socket, window, hash, msg = _G.sys, _G.socket, _G.window, _G.hash, _G.msg
    local services, core = package.loaded["duckpanel_defold.services"], package.loaded["duckpanel.init"]
    after_each(function()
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
