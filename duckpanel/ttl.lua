local M = {}

M.warning = "duckpanel: ttl must be { months, weeks, days } in whole numbers, adding up to 1 to 3650 days; ignored"
local floor = math.floor
local lengths = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
local function month_length(y, m)
    if m == 2 and y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0) then
        return 29
    end
    return lengths[m]
end

local function before_year(year)
    local y = year - 1
    return y * 365 + floor(y / 4) - floor(y / 100) + floor(y / 400)
end

local function civil(days)
    local absolute = days + before_year(1970)
    -- Estimate from the Gregorian 400-year cycle, then correct near January.
    local year = floor(absolute / 365.2425) + 1
    if absolute < before_year(year) then
        year = year - 1
    elseif absolute >= before_year(year + 1) then
        year = year + 1
    end
    local day = absolute - before_year(year) + 1
    local month = 1
    while day > month_length(year, month) do
        day = day - month_length(year, month)
        month = month + 1
    end
    return year, month, day
end

function M.days(parts, time)
    local total = (parts.weeks or 0) * 7 + (parts.days or 0)
    local months = parts.months or 0
    if months == 0 then
        return total
    end
    local start = floor(time / 86400000)
    local y, m, d = civil(start)
    local target = m - 1 + months
    y, m = y + floor(target / 12), target % 12 + 1
    local finish = before_year(y) - before_year(1970) + math.min(d, month_length(y, m)) - 1
    for i = 1, m - 1 do
        finish = finish + month_length(y, i)
    end
    return total + finish - start
end

local limits = { months = 120, weeks = 521, days = 3650 }
local function checked(value, time)
    if type(value) ~= "table" then
        return
    end
    local parts = {}
    for k, v in pairs(value) do
        if not limits[k] or type(v) ~= "number" or v < 0 or v > limits[k] or v % 1 ~= 0 then
            return
        end
        parts[k] = v
    end
    local days = M.days(parts, time)
    if days >= 1 and days <= 3650 then
        return parts
    end
end

function M.valid(value, time, warn)
    if value == nil then
        return nil
    end
    local parts = checked(value, time)
    if not parts then
        warn(M.warning)
    end
    return parts
end

function M.for_event(default, name, override, time, warn)
    local days = default and math.min(3650, M.days(default, time))
    if name:sub(1, 1) ~= "$" then
        local own = M.valid(override, time, warn)
        if own then
            return math.min(days or 3650, M.days(own, time))
        end
    end
    return days
end

return M
