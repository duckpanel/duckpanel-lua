describe("Defold transport", function()
    local previous, request, compressor
    before_each(function()
        previous, compressor = _G.http, _G.zlib
        _G.zlib = nil
        _G.http = {
            request = function(url, method, callback, headers, body, options)
                request = { url, method, callback, headers, body, options }
            end,
        }
    end)
    after_each(function()
        _G.http, _G.zlib = previous, compressor
        request = nil
    end)

    it("matches CRC-32 vectors", require("test.defold.crc_vectors"))

    it("passes gzip bytes and encoding to http.request", function()
        _G.zlib = {
            deflate = function(body)
                assert.equals("hello", body)
                return "zzrawtail"
            end,
        }
        require("duckpanel_defold.services").transport.send("https://example.invalid", {}, "hello", function() end)
        assert.equals("gzip", request[4]["Content-Encoding"])
        assert.equals("\031\139", request[5]:sub(1, 2))
        assert.equals("raw", request[5]:sub(11, -9))
    end)

    it("posts JSON with a timeout and maps missing and zero statuses to network failure", function()
        local transport = require("duckpanel_defold.services").transport
        local url = "https://example.invalid/v1/batch?key=test"
        local headers = { ["Content-Type"] = "application/json" }
        local body = '{"events":[]}'
        for _, response in ipairs({ { status = 201 }, { status = 0 }, {} }) do
            local result = false
            transport.send(url, headers, body, function(status)
                result = status
            end)
            assert.equals(url, request[1])
            assert.equals("POST", request[2])
            assert.same(headers, request[4])
            assert.equals(body, request[5])
            assert.equals(30, request[6] and request[6].timeout)
            request[3](nil, 1, response)
            assert.equals(response.status == 201 and 201 or nil, result)
        end
    end)
end)
