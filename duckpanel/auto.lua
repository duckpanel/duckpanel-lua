local host, version
local function detect()
    host = "lua"
    if package.config:sub(1, 1) == "\\" then
        host = "windows"
        return
    end
    local runtime = rawget(_G, "jit")
    local names = { Darwin = "macos", OSX = "macos", Linux = "linux", Windows = "windows" }
    host = names[runtime and runtime.os] or host
    local pipe = io.popen("uname -s -r")
    if pipe then
        local line = pipe:read("*l")
        pipe:close()
        if line then
            local system, release = line:match("^(%S+)%s+(%S+)")
            host = names[system] or host
            version = release
        end
    end
end
local function locale(value)
    if not value then
        local ok, lang = pcall(function()
            return os.getenv("LANG")
        end)
        value = ok and lang
    end
    if type(value) ~= "string" then
        return
    end
    local tag = value:match("^[^%.@]+")
    if not tag or tag:upper() == "POSIX" or tag:upper() == "C" then
        return
    end
    return (tag:gsub("_", "-"))
end
local function nonempty(value)
    if type(value) == "string" and value ~= "" then
        return value
    end
end
return function(o)
    if not host and not (o.platform and o.os and o.os_version) then
        pcall(detect)
    end
    return {
        ["$platform"] = (o.platform or host):lower(),
        ["$os"] = (o.os or host):lower(),
        ["$os_version"] = o.os_version or version,
        ["$locale"] = locale(o.locale),
        ["$app_version"] = o.app_version,
        ["$release"] = nonempty(o.release),
        ["$update_id"] = nonempty(o.update_id),
        ["$environment"] = o.environment ~= "production" and nonempty(o.environment) or nil,
    }
end
