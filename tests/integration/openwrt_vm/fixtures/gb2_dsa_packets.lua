-- Raw Ethernet probes on root-namespace veth peers in the disposable VM.
-- VLAN child sockets prove tagged delivery without relying on capture offloads.
local ffi = require 'ffi'
ffi.cdef[[
int socket(int, int, int); int bind(int, const void *, unsigned int);
unsigned int if_nametoindex(const char *);
long recv(int, void *, unsigned long, int); long send(int, const void *, unsigned long, int);
int close(int); int poll(void *, unsigned long, int); int clock_gettime(int, void *);
struct gb2_ll { unsigned short family, protocol; int index; unsigned short hatype;
 unsigned char pkttype, halen, addr[8]; };
struct gb2_time { long sec, nsec; };
]]
local C = ffi.C
local descriptors = {}
local names = { 'peer1', 'peer2', 'peer3', 'peer4', 'ap8', 'ap32', 'bad100', 'bad8', 'ap4v8', 'ap4v32' }
if arg[1] == 'reassign' then names[#names + 1] = 'br-ports.8' end
for _, name in ipairs(names) do
	local fd = C.socket(17, 3, 0x0300) -- AF_PACKET, SOCK_RAW, htons(ETH_P_ALL)
	assert(fd >= 0, 'socket failed')
	local address = ffi.new('struct gb2_ll', { family = 17, protocol = 0x0300, index = C.if_nametoindex(name) })
	assert(address.index > 0 and C.bind(fd, address, ffi.sizeof(address)) == 0, 'bind failed: ' .. name)
	descriptors[name] = fd
end
local buffer = ffi.new('char[2048]')
local time = ffi.new('struct gb2_time')
local function now() assert(C.clock_gettime(1, time) == 0); return tonumber(time.sec) + tonumber(time.nsec) / 1e9 end
local function probe(source, expected, forbidden, sequence)
	for _, fd in pairs(descriptors) do while C.recv(fd, buffer, 2048, 64) >= 0 do end end
	local nonce = 'gb2-switch-' .. assert(arg[1]) .. '-' .. sequence
	local frame = string.rep('\255', 6) .. '\002\000\000\000\000\001' .. '\136\181' .. nonce .. string.rep('.', 40)
	assert(C.send(descriptors[source], frame, #frame, 0) == #frame, 'Ethernet send failed')
	local seen, deadline = {}, now() + 1
	repeat
		for name, fd in pairs(descriptors) do
			local n = C.recv(fd, buffer, 2048, 64)
			while n >= 0 do
				if ffi.string(buffer, n):find(nonce, 1, true) then seen[name] = true end
				n = C.recv(fd, buffer, 2048, 64)
			end
		end
		C.poll(nil, 0, 10)
	until now() >= deadline
	for _, name in ipairs(expected) do assert(seen[name], source .. ' did not reach ' .. name) end
	for _, name in ipairs(forbidden) do assert(not seen[name], source .. ' leaked to ' .. name) end
end
local phase = arg[1]
if phase == 'initial' then
	-- Every socket is on Jangala and emits untagged frames.
	probe('peer1', { 'peer2', 'peer3', 'peer4' }, { 'ap8', 'ap32', 'ap4v8', 'ap4v32' }, 1)
	probe('peer2', { 'peer1', 'peer3', 'peer4' }, { 'bad8', 'ap8', 'ap32', 'ap4v32' }, 2)
	probe('peer3', { 'peer1', 'peer2', 'peer4' }, { 'ap4v8', 'ap4v32' }, 3)
	probe('bad100', {}, { 'peer2', 'peer3', 'peer4' }, 4)
	probe('ap8', {}, { 'peer1', 'peer2', 'peer4' }, 5)
elseif phase == 'reassign' then
	probe('peer1', { 'br-ports.8' }, { 'peer2', 'peer3', 'peer4' }, 1)
	probe('br-ports.8', { 'peer1' }, { 'peer2', 'peer3', 'peer4' }, 2)
	probe('peer2', { 'peer3', 'peer4' }, { 'peer1', 'br-ports.8' }, 3)
	probe('bad8', {}, { 'peer1', 'peer3', 'peer4', 'br-ports.8' }, 4)
elseif phase == 'disable' then
	probe('peer1', {}, { 'peer2', 'peer3', 'peer4' }, 1)
	probe('peer2', { 'peer3', 'peer4' }, { 'peer1' }, 2)
else error('unknown phase') end
for _, fd in pairs(descriptors) do C.close(fd) end
print('GetBox DSA packet forwarding/isolation: ' .. phase .. ' passed')
