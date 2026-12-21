local M = { null = {} }

local object, array = {}, {}
function M.object(t)
    return setmetatable(t or {}, object)
end

function M.array(t)
    return setmetatable(t or {}, array)
end

function M.is_object(t)
    return type(t) == "table" and t ~= M.null and getmetatable(t) ~= array and t[1] == nil
end

-- Restrict the second byte to exclude overlong forms, surrogates and values above U+10FFFF.
function M.length(s)
    local i, n = 1, 0
    while i <= #s do
        local b = s:byte(i)
        local size, lo, hi = 1, 128, 191
        if b >= 240 and b <= 244 then
            size = 4
            if b == 240 then
                lo = 144
            elseif b == 244 then
                hi = 143
            end
        elseif b >= 224 and b <= 239 then
            size = 3
            if b == 224 then
                lo = 160
            elseif b == 237 then
                hi = 159
            end
        elseif b >= 194 and b <= 223 then
            size = 2
        elseif b >= 128 then
            return nil
        end
        for j = i + 1, i + size - 1 do
            local c = s:byte(j)
            if not c or c < lo or c > hi then
                return nil
            end
            lo, hi = 128, 191
        end
        i, n = i + size, n + 1
    end
    return n
end

local escapes = { ['"'] = '"', ["\\"] = "\\", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
local quoted = {}
for k, v in pairs(escapes) do
    quoted[v] = "\\" .. k
end

escapes["/"] = "/"
local function quote(s)
    assert(type(s) == "string" and M.length(s), "invalid JSON string")
    return '"'
        .. s:gsub('[%z\1-\31"\\]', function(c)
            return quoted[c] or ("\\u%04x"):format(c:byte())
        end)
        .. '"'
end

local function finite(v)
    return v > -math.huge and v < math.huge
end

local function encode(v, depth)
    if v == M.null then
        return "null"
    end
    local kind = type(v)
    if kind == "string" then
        return quote(v)
    end
    if kind == "boolean" then
        return tostring(v)
    end
    if kind == "number" then
        assert(finite(v), "non-finite number")
        local number_type = rawget(math, "type")
        if number_type and number_type(v) == "integer" then
            return tostring(v)
        end
        if v % 1 == 0 then
            return ("%.0f"):format(v)
        end
        return (("%.17g"):format(v):gsub(",", "."))
    end
    assert(kind == "table" and depth > 0, "invalid JSON value or depth")
    local out = {}
    if getmetatable(v) == array or (getmetatable(v) ~= object and v[1] ~= nil) then
        local count = 0
        for _ in pairs(v) do
            count = count + 1
        end
        for i = 1, count do
            out[i] = encode(v[i], depth - 1)
        end
        return "[" .. table.concat(out, ",") .. "]"
    end
    for k, item in pairs(v) do
        out[#out + 1] = quote(k) .. ":" .. encode(item, depth - 1)
    end
    return "{" .. table.concat(out, ",") .. "}"
end

function M.encode(v, depth)
    return encode(v, depth or 64)
end

local function codepoint(n)
    local char = string.char
    if n < 128 then
        return char(n)
    end
    local tail = char(128 + n % 64)
    n = math.floor(n / 64)
    if n < 32 then
        return char(192 + n) .. tail
    end
    tail = char(128 + n % 64) .. tail
    n = math.floor(n / 64)
    if n < 16 then
        return char(224 + n) .. tail
    end
    return char(240 + math.floor(n / 64), 128 + n % 64) .. tail
end

function M.decode(s)
    assert(M.length(s), "invalid UTF-8")
    local i = 1
    local function skip()
        i = s:match("^[ \t\r\n]*()", i)
    end
    local function take(c)
        if s:sub(i, i) == c then
            i = i + 1
            return true
        end
        return false
    end
    local function hex()
        local digits = assert(s:match("^%x%x%x%x", i))
        i = i + 4
        return tonumber(digits, 16)
    end
    local function read_string()
        assert(take('"'))
        local out = {}
        while true do
            local j = assert(s:find('[%z\1-\31"\\]', i))
            out[#out + 1] = s:sub(i, j - 1)
            i = j
            if take('"') then
                return table.concat(out)
            end
            assert(take("\\"))
            if take("u") then
                local n = hex()
                if n >= 0xd800 and n <= 0xdbff then
                    assert(take("\\") and take("u"))
                    local low = hex()
                    assert(low >= 0xdc00 and low <= 0xdfff)
                    n = 65536 + (n - 0xd800) * 1024 + low - 0xdc00
                else
                    assert(n < 0xdc00 or n > 0xdfff)
                end
                out[#out + 1] = codepoint(n)
            else
                out[#out + 1] = assert(escapes[s:sub(i, i)])
                i = i + 1
            end
        end
    end
    local function digits()
        i = assert(s:match("^%d+()", i))
    end
    local function read(depth)
        skip()
        if s:sub(i, i) == '"' then
            return read_string()
        end
        local obj = take("{")
        if obj or take("[") then
            assert(depth > 0)
            local result = obj and M.object() or M.array()
            local close = obj and "}" or "]"
            skip()
            if take(close) then
                return result
            end
            repeat
                local k = #result + 1
                if obj then
                    skip()
                    k = read_string()
                    skip()
                    assert(take(":"))
                end
                result[k] = read(depth - 1)
                skip()
            until not take(",")
            assert(take(close))
            return result
        end
        local word = s:match("^%a+", i)
        if word then
            i = i + #word
            if word == "null" then
                return M.null
            end
            assert(word == "true" or word == "false")
            return word == "true"
        end
        local start = i
        take("-")
        if not take("0") then
            digits()
        end
        if take(".") then
            digits()
        end
        if take("e") or take("E") then
            if not take("+") then
                take("-")
            end
            digits()
        end
        local n = tonumber(s:sub(start, i - 1))
        assert(finite(n))
        return n
    end
    local value = read(64)
    skip()
    assert(i > #s)
    return value
end

return M
