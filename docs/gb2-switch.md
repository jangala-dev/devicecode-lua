# GetBox v2 switch support

The GetBox v2 MT7531 switch uses Linux DSA/netifd. `eth1` is the separate
MT7981 WAN MAC. `eth0` is the CPU conduit; `wwan` is an unidentified internal
switch port. Neither is a configurable external socket.

| Socket | Linux device | Untagged/PVID | Tagged | Policy |
| --- | --- | --- | --- | --- |
| LAN1–LAN4 | lan1–lan4 | 32 | — | One Jangala LAN; dashboard and SSH access |
| WAN | eth1 | Separate interface | — | Existing WAN firewall/multi-WAN policy |

GetBox v2 follows the legacy GetBox v1 arrangement: four ordinary untagged
LAN sockets share one Jangala network at `172.28.1.1/24`.
`config.getbox.home` resolves to that address, and dashboard/SSH access is
available from every LAN socket. Clients share Layer 2 connectivity.
There are no separate Admin or Internal LANs and no tagged AP trunks.

VLAN32 is the common internal DSA membership joining the four access ports
to the CPU/NET path. It does not create another LAN or expose a tagged trunk.
The CPU path is implicit; there is no separate switch management address or
WAN VLAN4 on `br-ports`. Wi-Fi stays on Jangala. Existing shaping logic,
rate/burst settings, small fq_codel queues, modem configuration and GC setting
are unchanged; the existing shaper consumes the Jangala bridge and subnet.

## Configuration ownership

Set desired attachments in the existing `wired.data.surfaces` product config:

```json
{
  "lan-1": {"attachment": {"mode": "access", "segment": "jng"}},
  "lan-2": {"attachment": {"mode": "access", "segment": "jng"}},
  "lan-3": {"attachment": {"mode": "access", "segment": "jng"}},
  "lan-4": {"attachment": {"mode": "access", "segment": "jng"}}
}
```

The Device assembly binds these semantic surfaces to actual provider ports.
Wired retains desired `state/wired/layout` independently of observed NET state.
`net.data.wired.bridge = "br-ports"` opts NET into compiling those bindings
with realised segment VLAN IDs. If changing the bridge name, update the HAL DSA
provider bridge name in the same product configuration. The generic compiler
also supports trunks, but the GetBox default uses only access ports. VLAN numbers belong to NET;
raw `tagged`/`untagged` overrides are rejected. `enabled=false` removes a
switch port's VLAN memberships; it isolates forwarding without turning off its
physical PHY. Direct WAN cannot be disabled/rebound through this compiler.

NET is the sole writer. The existing OpenWrt network transaction writes
`/etc/config/network` bridge/bridge-vlan sections together with segment
bridges, firewall, DHCP and multi-WAN configuration. For example:

```uci
config device 'dev_wired_switch'
        option name 'br-ports'
        option type 'bridge'
        option vlan_filtering '1'
        option bridge_empty '1'
        list ports 'lan1'
        list ports 'lan2'
        list ports 'lan3'
        list ports 'lan4'

config bridge-vlan 'wired_vlan_32'
        option device 'br-ports'
        option vlan '32'
        option local '1'
        list ports 'lan1:u*'
        list ports 'lan2:u*'
        list ports 'lan3:u*'
        list ports 'lan4:u*'
```

The Jangala bridge consumes `br-ports.32`; there are no VLAN8/VLAN100 or
Admin/Internal segment bridges. NET waits for valid physical bindings before
applying, and invalid updates preserve the active configuration. Reserved
conduit/internal devices, duplicate ownership and generated device-name
collisions are excluded. An admitted transaction owns activation and verifies
actual kernel bridge membership, tagging, PVIDs, CPU/self membership and
filtering. Missing/extra VLANs or unexpected bridge slaves fail verification
and trigger the existing UCI restore/reactivation path. This is kernel
readback, not proof of ASIC forwarding or remote management reachability.

The RTL8380M HTTP observer remains available for BigBox v1, with its existing
read-only controls and PoE/runtime/identity observations. Targets without
`net.wired` retain their previous network configuration path, including SS.

## Observations and metrics

The `openwrt_dsa` HAL provider only reads:

| Observation | Source | Default polling |
| --- | --- | --- |
| Carrier, negotiated speed/duplex, autonegotiation, flow control | `ubus call network.device status '{"name":"lan1"}'` | 5 s |
| Hardware bytes, packet classes, drops, errors, collisions, pause, size buckets | `ethtool -S lan1` (MT7530/7531 MIB names); `ethtool -S eth1` (MTK MAC names) | 5 s |
| VLAN/PVID, tagged/untagged memberships and filtering | `bridge -j vlan show`; `ip -j -d link show` | 30 s |
| Adjacent LLDP neighbors, including expiry | `lldpcli -f json show neighbors` | 30 s |

The four lowercase DSA software byte/packet counters omit ASIC-forwarded
traffic and are deliberately ignored on lan1–lan4. `eth1` uses its actual
MAC hardware counters. Unsupported fields are absent, never synthesized as
zero. No GetBox switch CPU, memory, temperature, PoE power or switch identity
is emitted. Neighbor chassis identity is LLDP data, not switch identity.
Common RX/RMON names match the RTL8380 observations where hardware supports
them; MT7531 additionally exposes TX and direction-specific size buckets.

Raw observations remain under HAL, with normalized per-surface state and
counters under `state/wired`. Scalar observations use the existing Metrics
pipelines `wired_counter` (DeltaValue) and `wired_state` (any_change), producing
names such as `wired.lan-1.rx.bytes`, `wired.lan-1.link.speed_mbps`,
`wired.lan-1.vlan.pvid`, and `wired.gbv2-local-wired.lldp_neighbors`.
Counter scalars are producer-lifetime accumulated totals; the cloud pipeline
emits interval deltas. Initial/rebound samples establish a baseline, resets
skip unknown traffic, and short, unambiguous 32-bit wraps are counted.
Ambiguous wraps and failed-sample gaps rebaseline rather than inventing traffic. Byte rates
use observation timestamps. Values above Lua's exact integer range are
rejected. Availability and sample age accompany counters; failed groups stay
failed until their own successful sample. Emission yields in small bursts to
avoid overflowing Metrics ingress. BigBox sensor/PoE scalar exports remain.

## Firmware dependencies

The companion builder branch selects tiny `ethtool` (full variant unnecessary
for `-S`), `ip-full`, `ip-bridge`, and `lldpd` with **LLDPD_WITH_JSON=y**.
The target's lldpd UCI config uses `readonly_mode=1` and listens only on
lan1–lan4/eth1. No discovery advertisements or switch writes are required.
The builder selects the matching `feat/gb2-switch` devicecode branch during
development. Its clone helper accepts a branch/tag; select a reviewed release
tag before deployment.

Sources checked against OpenWrt v25.12.6:
[ethtool package](https://github.com/openwrt/openwrt/blob/v25.12.6/package/network/utils/ethtool/Makefile),
[iproute2 package](https://github.com/openwrt/openwrt/blob/v25.12.6/package/network/utils/iproute2/Makefile),
[lldpd build options](https://github.com/openwrt/openwrt/blob/v25.12.6/package/network/services/lldpd/Config.in),
[lldpd init/UCI implementation](https://github.com/openwrt/openwrt/blob/v25.12.6/package/network/services/lldpd/files/lldpd.init).
MIB names/widths follow the target kernel's
[MT7530 driver](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/v6.12/drivers/net/dsa/mt7530.c).

## Validation and safe-box follow-up

Run from devicecode-lua:

```sh
make test
TEST_FILTER=getbox_v2 make test
TEST_FILTER=wired_provider make test
TEST_FILTER=wired_group_health make test
TEST_FILTER=wired_rich_switch make test
```

The local OpenWrt 24.10.4 x86_64 VM test uses veth ports, raw Ethernet probes, VLAN child
sockets and the actual generated UCI device plan. It checks untagged connectivity among all four LANs,
rejected nonmember tags, a test-only reassignment segment, removing old
membership, disabling a port, and keeping WAN outside the switch bridge.
It restores VM configuration on exit. The helper connects only to localhost
and refuses a non-QEMU guest. After provisioning the VM with `kmod-veth`,
`ip-full`, `ip-bridge`, `luajit`, `lua-cjson`, and `libuci-lua`:

```sh
OPENWRT_SSH_PORT=2292 tests/integration/openwrt_vm/tests/test_getbox_dsa_switch.sh
```

The VM cannot validate MT7531 offload, physical socket labels, hardware
counter increments on locally switched traffic, or real link/LLDP behavior.
Initial forwarding validation used only the local VM. Later, explicitly
authorized bench sessions are recorded below; the VM tests themselves do not
authorize deployment.

On a recoverable bench device later, manually install a candidate image,
confirm console/recovery access and socket labels, and exercise DHCP/DNS,
WAN failover, dashboard/SSH access from every LAN and the existing shaping. Check ASIC counter
increments with traffic between two front ports, speed/duplex after unplug/
replug, LLDP neighbor expiry, idempotent reapply and restart persistence.
Exercise rollback only on that bench with recovery access. A read-only helper
can then check expected kernel state and every observation group:

```sh
# Run locally on the bench box, from a checkout with dependencies present.
touch /tmp/gb2-safe-bench
GB2_SAFE_BENCH=1 luajit tools/gb2-switch-readback.lua src/configs/getbox-v2.json
```

It performs no UCI writes, network reloads, control RPCs or SSH. Use an effective
configuration file if bench attachments differ from the product defaults.
A recoverable BigBox v1 should also be used later to confirm the unchanged
RTL8380 HTTP/PoE path and new scalar exports under real polling failures.

## Implementation validation record

- The complete project suite passes; target, RTL8380 compatibility, real Metrics
  ingress, per-group failure recovery and UCI rollback regressions are included.
- `LUA_FIBERS_BACKEND_FAMILIES=ffi,posix make test-all` passes the project and
  all vendor suites with the backends available on this host. The unconstrained
  vendor run fails because this host lacks nixio; the firmware selects it.
- New modules/tests pass luacheck. Repository-wide lint remains blocked by
  1,185 existing warnings (zero errors), verified against the base branch.
- The local VM passed kernel readback and Ethernet forwarding/isolation for
  initial, reassigned and disabled layouts. It does not emulate the MT7531 or
  replace validation of the OpenWrt 25.12.6 target image on safe hardware.
- Independent review cleared `c85efd3`, `ca5b748` and `97ef6b8` against base
  `e5478a76d0e1e67b593648dcea5171a7ac117068`, each with zero remaining blocking
  findings after test-first fixes. Final test/documentation/packaging review
  is recorded in the branch history.
- The requested Claude review process was attempted using the root
  `scripts/external-review.sh claude` helper and failed with
  `Not logged in · Please run /login`. Under AGENTS.md, an independent fresh
  Codex agent substituted. Findings were checked against code and fixed;
  this is not represented as a Claude approval.

## Supervised bench validation

The sessions below used the earlier BigBox-style port roles. The later
single-Jangala requirements supersede that product layout; these historical
physical results do not validate the revised layout.

On 2026-12-07, the wired-only candidate was exercised on a physically supervised
GetBox v2. Reported client results matched the intended roles: LAN1 obtained
172.28.32.x, reported approximately 1.5 Mbps and could not reach the dashboard;
LAN2 obtained 172.28.8.x with approximately 600/100 Mbps and dashboard access;
LAN4 obtained 172.28.100.x with approximately 600/100 Mbps and dashboard access.
LAN3 had earlier reported approximately 700/100 Mbps and dashboard access; its
client subnet was not confirmed. The original runtime and network were restored
at the user's request.

On 2026-12-09, a separate locally connected GetBox v2 was exercised with GSM
enabled. This reproduced a startup race: GSM supplied its interface binding
while an earlier switch activation was still draining. HAL's generic 30-second
control deadline expired before the next serialized network apply completed,
leaving NET marked failed despite working switch and cellular connectivity.

The default deadline for `network-config.apply` is now 120 seconds. Other
controls retain their existing deadline, explicit HAL control timeout overrides
remain effective, and caller cancellation and transaction ownership are
unchanged. Real-HAL virtual-time regressions cover a slow apply, a new apply
waiting behind an abandoned activation, a stuck apply, other verbs and an
explicit override. The original regression failed at 30 seconds before the fix;
all 1,805 project tests pass with the fix.

The updated full-service candidate completed a verified network apply, reported
five wired surfaces with no validation violations, and selected the connected
cellular uplink. The modem had an IPv4 address and default route, and an HTTPS
request from the box returned HTTP 200. The opt-in readback helper passed all
four observation groups and hardware counter availability for all five ports,
with unsupported switch sensors absent. The installed `ip-tiny` supported the
required JSON/detail commands; the bench added `ethtool`, `ip-bridge` and
JSON-enabled `lldpd` without replacing it.

This bench device had no `/data/configs/mainflux.cfg` before deployment. Cloud
metrics publication and cloud-provided SSID settings remained unconfigured;
local wired observations were available.

These sessions used a temporary runtime and an independent one-hour recovery
watchdog, preserving the original runtime and saved host network profiles.
They do not validate a complete firmware image, reboot persistence, tagged AP
client forwarding on the physical switch, ASIC counter increments for traffic
switched between front ports, or the BigBox v1 hardware path.

## Revised single-LAN validation

The confirmed requirements replace the earlier port roles with one Jangala
LAN on all four sockets, including dashboard and SSH access at 172.28.1.1.
The revised target removes Admin/Internal interfaces, DHCP instances and
restricted-LAN firewall policy. The existing Jangala shaping settings and
implementation, WAN/cellular policy, and shared switch services are unchanged.

All 1,806 project tests pass. Target rendering checks the common untagged
membership, single LAN/DHCP/resolver, management access and separate WAN.
The local OpenWrt VM passed kernel readback and raw Ethernet probes for
four-port untagged forwarding, rejecting nonmember VLANs, a test-only port
reassignment, removal of old membership and disabled-port isolation. The
changed Lua test files pass lint with zero warnings or errors.

The revised product layout still requires physical-device validation. The
test-only reassignment segment is absent from the product configuration.
