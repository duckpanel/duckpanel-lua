local M = {}
local floor = math.floor

-- Portable XOR fallback for Lua without Defold's bit library.
local function xor(a, b)
    local value, place = 0, 1
    while a > 0 and b > 0 do
        if a % 2 ~= b % 2 then
            value = value + place
        end
        a, b, place = floor(a / 2), floor(b / 2), place * 2
    end
    return value + (a + b) * place
end
local bxor = bit and bit.bxor or xor
local lookup = {}
for i = 0, 255 do
    local n = i
    for _ = 1, 8 do
        n = bxor(floor(n / 2), n % 2 == 1 and 0xedb88320 or 0) % 4294967296
    end
    lookup[i] = n
end

function M.crc32(data)
    local crc = 0xffffffff
    for i = 1, #data do
        local index = bxor(crc, data:byte(i)) % 256
        crc = bxor(floor(crc / 256), lookup[index]) % 4294967296
    end
    return 0xffffffff - crc
end

local function le32(n)
    return string.char(n % 256, floor(n / 256) % 256, floor(n / 65536) % 256, floor(n / 16777216) % 256)
end

function M.encode(data)
    local raw = zlib.deflate(data):sub(3, -5)
    return "\031\139\008\000\000\000\000\000\000\255" .. raw .. le32(M.crc32(data)) .. le32(#data)
end
return M
