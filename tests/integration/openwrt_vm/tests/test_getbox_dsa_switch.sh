#!/bin/sh
# Mutates only the disposable QEMU VM, reached through the localhost-only helper.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
vm=$(dirname "$here")
root=$(CDPATH= cd -- "$vm/../../.." && pwd)
remote=/tmp/gb2-dsa-test
work="$vm/work/gb2-dsa-test"
mkdir -p "$work"
cd "$root"
for phase in initial reassign disable; do
	luajit "$vm/fixtures/gb2_dsa_plan.lua" "$phase" "$work/$phase.json"
done
"$vm/scripts/ssh" 'test "$(cat /sys/class/dmi/id/sys_vendor)" = "QEMU"'
"$vm/scripts/ssh" "mkdir -p '$remote/src/services/hal/backends/wired'; cp /etc/config/network '$remote/network.before'"
"$vm/scripts/ssh" "rm -rf '$remote/plans'"
"$vm/scripts/scp-to" "$work" "$remote/plans"
"$vm/scripts/scp-to" "$root/src/services/hal/backends/wired/dsa_observation.lua" \
	"$remote/src/services/hal/backends/wired/dsa_observation.lua"
"$vm/scripts/scp-to" "$vm/fixtures/gb2_dsa_kernel.lua" "$remote/kernel.lua"
"$vm/scripts/scp-to" "$vm/fixtures/gb2_dsa_packets.lua" "$remote/packets.lua"
# Restore configuration and remove only this test's VM interfaces/namespaces.
cleanup() {
	"$vm/scripts/ssh" "cp $remote/network.before /etc/config/network; /etc/init.d/network reload; for n in 1 2 3 4; do ip netns del gb2c\$n 2>/dev/null || true; ip link del lan\$n 2>/dev/null || true; done" || true
}
trap cleanup EXIT
"$vm/scripts/ssh" 'sh -s' <<'VM'
set -eu
for n in 1 2 3 4; do
	ip netns del "gb2c$n" 2>/dev/null || true
	ip link del "lan$n" 2>/dev/null || true
	ip link add "lan$n" type veth peer name "peer$n"
	ip link set "lan$n" up
	ip link set "peer$n" up
done
VM
"$vm/scripts/ssh" 'sh -s' <<'CLIENTS'
set -eu
ip link add link peer3 name ap8 type vlan id 8
ip link add link peer3 name ap32 type vlan id 32
ip link add link peer1 name bad100 type vlan id 100
ip link add link peer2 name bad8 type vlan id 8
ip link add link peer4 name ap4v8 type vlan id 8
ip link add link peer4 name ap4v32 type vlan id 32
for dev in ap8 ap32 bad100 bad8 ap4v8 ap4v32; do ip link set "$dev" up; done
CLIENTS
for phase in initial reassign disable; do
	"$vm/scripts/ssh" "cd '$remote'; cp plans/$phase.json .; luajit kernel.lua '$phase' apply; /etc/init.d/network reload"
	ok=0
	for attempt in $(seq 1 60); do
		if "$vm/scripts/ssh" "cd '$remote'; luajit kernel.lua '$phase'" > "$work/$phase.log" 2>&1; then ok=1; break; fi
		sleep 1
	done
	cat "$work/$phase.log"
	if [ "$ok" != 1 ]; then
		"$vm/scripts/ssh" 'ip -j -d link show; bridge -j vlan show; uci show network; logread | tail -20'
		exit 1
	fi
	"$vm/scripts/ssh" "luajit $remote/packets.lua '$phase'"
done
echo 'GetBox DSA netifd reconfiguration and disabled-port isolation: passed'
