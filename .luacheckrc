std = "luajit"
files["spec"] = { std = "luajit+busted" }
local defold = { read_globals = { "crash", "http", "socket", "sys", "window", "zlib" } }
files["duckpanel_defold"] = defold
files["test/defold"] = defold
