-- Deterministic, source-scoped simulated instruments. No global simulation tick.
-- Sample deadlines model acquisition opportunities; *only* meaningful changes
-- become Devicecode LOCF observations. Values are synthetic, not physical data.
local M = {}
local sin, pi, floor, max = math.sin, math.pi, math.floor, math.max
-- Display stability policy for simulated live sources.
--
-- The generator may sample frequently, but the UI should only receive a fresh
-- observation when the change is meaningful enough to be seen by an operator.
-- Traffic therefore requires both an absolute floor and a relative movement
-- from the last carried value. Radio signal uses a modest absolute delta.
local RATE_ABSOLUTE_THRESHOLD_BPS = 350000
local RATE_RELATIVE_THRESHOLD = .04
local SIGNAL_ABSOLUTE_THRESHOLD_DBM = 1.0

local function rounded(n, decimals)
    local multiple=10^(decimals or 0)
    return floor(n*multiple+0.5)/multiple
end
function M.phase(key)
    local hash=0
    for i=1,#key do hash=(hash*31+key:byte(i))%10007 end
    return hash/10007*2*pi
end
function M.default_rates(media)
    if media=='cellular' then return 12000000,1100000 end
    if media=='wired' then return 19000000,2100000 end
    return 6000000,700000
end
function M.traffic(at_ms,down,up,phase)
    local t=at_ms/1000
    local fluctuation=.12*sin(2*pi*.43*t+phase)+.065*sin(2*pi*1.31*t+phase*.7)
        +.025*sin(2*pi*2.63*t+phase*.33)
    return max(0,rounded(down*(1+fluctuation))),
        max(0,rounded(up*(1+fluctuation*.8+.06*sin(2*pi*.82*t+phase))))
end
function M.signal(at_ms,centre,phase)
    local t=at_ms/1000
    local rsrp=centre+2.2*sin(2*pi*.79*t+phase)+1.1*sin(2*pi*2.17*t+phase*.9)
    return rounded(max(-170,math.min(-30,rsrp)),1)
end
function M.changed_rate(old,new)
    if old==nil then return true end
    if (old==0) ~= (new==0) then return true end
    return math.abs(new-old)>=max(RATE_ABSOLUTE_THRESHOLD_BPS,math.abs(old)*RATE_RELATIVE_THRESHOLD)
end
function M.changed_signal(old,new)
    return old==nil or math.abs(new-old)>=SIGNAL_ABSOLUTE_THRESHOLD_DBM
end
return M
