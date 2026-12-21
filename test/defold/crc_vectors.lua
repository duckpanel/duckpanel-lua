return function()
    local crc = require("duckpanel_defold.gzip").crc32
    assert(crc("") == 0)
    assert(crc("123456789") == 0xcbf43926)
    assert(crc("The quick brown fox jumps over the lazy dog") == 0x414fa339)
end
