-- Independent, deterministic PRNG streams for virtual-time simulations.
-- Park-Miller arithmetic stays below IEEE-754's integer precision limit and
-- works with LuaJIT and standard Lua without global math.randomseed().
local M = {}
local MOD = 2147483647
local MULT = 48271

local function stream_seed(seed, name)
    local n = (math.floor(seed or 0) % (MOD - 1)) + 1
    for i = 1, #name do
        n = (n * 131 + name:byte(i)) % MOD
    end
    return math.max(1, n)
end

function M.new(seed, name)
    assert(type(seed) == 'number' and seed >= 0 and seed == math.floor(seed), 'seed must be nonnegative integer')
    assert(type(name) == 'string' and name ~= '', 'stream name required')
    local state = stream_seed(seed, name)
    return {
        next_int = function(self, lo, hi)
            assert(type(lo) == 'number' and type(hi) == 'number' and lo <= hi and lo == math.floor(lo) and hi == math.floor(hi))
            state = (state * MULT) % MOD
            return lo + (state % (hi - lo + 1))
        end,
        snapshot = function() return state end,
    }
end
return M
