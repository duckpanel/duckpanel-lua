local M = {}

function M.new(cap_s, wall, warn)
    local previous = wall and wall()
    local elapsed, first, warned = 0, true, false

    local function step(dt, resumed)
        if type(dt) ~= "number" or not (dt >= 0 and dt < math.huge) then
            if not warned then
                warned = true
                warn("duckpanel: pass dt to update for performance measuring")
            end
            return nil
        end

        local start, initial = previous, first
        previous, first = wall and wall(), false
        local ms = dt * 1000
        local stalled = initial or (cap_s > 0 and dt >= cap_s - 1e-6)
        if stalled and not resumed and start and previous then
            local gap = (previous - start) * 1000
            if gap > ms and gap <= 60000 then
                ms = gap
            end
        end
        elapsed = elapsed + ms
        if initial or resumed then
            return nil
        end
        return ms
    end

    return {
        step = step,
        now = function()
            return elapsed
        end,
    }
end

return M
