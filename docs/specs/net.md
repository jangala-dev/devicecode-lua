# NET service specification

This document describes the `net` service as implemented in this tree.

`net` is the product-level network authority. It owns network intent, apply generations, observation, drift modelling, WAN runtime decisions and retained state publication. It does not own platform implementation detail.

```text
net decides what the network should be.
HAL decides how the host implements it.
```

OpenWrt, UCI, netifd, ubus, dnsmasq, firewall4, MWAN3, `tc`, IFB, u32, HTB, fq_codel, init scripts, sysfs and command execution are HAL backend concerns. `net` talks to HAL through semantic operations only.

## Products

### Big Box

Big Box is a rugged communications station built around:

```text
CM5
  OpenWrt soft router
  main Devicecode Lua runtime
  MT7915 Wi-Fi AP card
  WAN sources including cellular modems

RP2350 MCU
  TinyGo bare-metal controller
  PMU and LTC4015 solar/battery charge-controller integration

RTL8380M switch fabric
  OpenWrt-capable switching fabric
  PoE and wired-port fabric management
```

Given Big Box intended use cases (remote schools, clinics, emergency response and displaced populations), Network behaviour must be resilient, observable, explainable and adaptive.

### Get Box

For Get Box the same `net` contract should apply, even when Wi-Fi, switching and routing are all realised on one OpenWrt target.

## Service boundaries

```text
net
  segments, VLAN identity, addressing, DHCP/DNS policy, firewall,
  routing, WAN, multi-WAN, VPN intent, shaping, diagnostics and state

wifi
  radios, SSIDs, wireless clients, AP policy, channel/power policy,
  wireless inter-links and wireless backhaul presentation

wired
  direct Ethernet surfaces, switch ports, access/trunk attachment,
  PoE capability, link state, provider validation and wired topology

HAL
  all OS-facing and hardware-facing implementation
```

Rules:

```text
If it changes who can talk to whom, it belongs to net.
If it changes how a wireless network is advertised or associated with, it belongs to wifi.
If it changes how a wired physical surface attaches to a segment, it belongs to wired.
If it touches OpenWrt, kernel networking, modem drivers, Wi-Fi drivers or switch ASICs, it belongs behind HAL.
```

`wifi` attaches SSIDs to segment names. `wired` attaches wired surfaces to segment names. Neither duplicates VLAN allocation, DHCP, firewall, routing or WAN policy.

## Implemented configuration shape

`src/services/net/config.lua` accepts only:

```text
devicecode.config/net/1
```

It normalises this into:

```text
devicecode.net.intent/1
```

There are no compatibility migrations inside `net`. Migration must happen before data is written to `cfg/net`.

The current Big Box example is:

```text
src/configs/bigbox-v1-cm-2.json
```

### Authority rules

The current clean config uses this authority split:

```text
segments
  ordinary per-network facts:
  VLAN identity, addressing, segment-local DHCP pool, local DNS behaviour,
  firewall zone attachment and shaping profile reference

top-level dns
  resolver policy, upstreams, cache size, global records and host-file catalogue

top-level dhcp
  defaults, reservations, options and relays

top-level firewall
  defaults, zone definitions, forwarding policies and rules

top-level routing
  explicit route records. Host routes use `kind = "host"` and render `/32` netmask; subnet routes use `kind = "subnet"` with explicit netmask. The default Big Box config includes `starlink_admin` for the Starlink dish/admin UI at `192.168.100.1` via wired WAN.

top-level wan
  uplink membership, metrics, base weights, dynamic weighting and health policy

top-level shaping
  profiles and classes; segments refer to profiles

top-level vpn
  overlay/tunnel intent; OpenWrt tunnel application is not implemented yet

top-level diagnostics/runtime
  reflectors, timings and service behaviour
```

In practical terms:

```text
A segment says: I am guest, VLAN 32, 172.28.32.1/24, DHCP enabled,
firewall zone lan_rst, shaping profile restricted_user_per_host.

The shaping section says what restricted_user_per_host means.

The DNS section says which upstreams, cache size, records and host-file sources
exist.

A segment DNS block says which host-file ids apply to that segment.
```

### Content-filter host files

`dns.host_files` is the top-level catalogue for local content-filter host files. A segment references host-file ids in its own `dns.host_files` array.

Example shape:

```json
{
  "dns": {
    "host_files": {
      "base_dir": "/data/devicecode/dns/hosts",
      "addnmount": true,
      "sources": {
        "ads": { "file": "ads.hosts" },
        "adult": { "file": "adult.hosts" }
      }
    }
  },
  "segments": {
    "jan": {
      "dns": { "host_files": ["ads", "adult"] }
    }
  }
}
```

The OpenWrt provider translates these to dnsmasq `addnhosts` and, where requested, `addnmount` entries. The location is configurable through `dns.host_files.base_dir`.

### Shared-device ranges and discovery intent

NET supports named, manual-only IPv4 ranges under
`segments.<id>.addressing.ipv4.reserved_ranges`. Each entry contains `from` and
`to` addresses. A range requires a static segment CIDR and must exclude the
network, router, broadcast, other reserved ranges and the effective dynamic
DHCP pool (`network + start` through `network + start + limit - 1`). DHCP
reservations cannot allocate these addresses. Interface-level addressing
overrides on these segments are rejected because their effective subnet would
be ambiguous. DHCP rendering and pool sizes are unchanged.

Generic discovery intent is passed to HAL in this form:

```json
{
  "dns": {
    "service_discovery": {
      "shared_devices": {
        "enabled": true,
        "source_segment": "adm",
        "advertise_to": ["jan"],
        "address_range": "shared_devices",
        "family": "ipv4",
        "services": {
          "ipp": { "type": "_ipp._tcp", "protocol": "tcp", "ports": [631] }
        }
      }
    }
  }
}
```

The policy identifies eligible service endpoints within the named source range
and the segments where those services should be discoverable. NET validates
references, distinct destinations, IPv4 family, DNS-SD service types, matching
TCP/UDP protocols and integer ports from 1 through 65535. Disabled policies
remain structurally validated. No daemon, Linux device name, individual device
address, MAC or printer identity belongs in this discovery policy.

Connectivity remains explicit in `firewall.rules`. Rules accepting a declared
service from a discovery consumer zone to its source zone must have positive
IPv4 destinations contained within the referenced reserved ranges. This check
associates rules by zones, protocol and port, independent of rule names; it does
not generate access rules or change existing rule syntax. Firewall fields also
receive zone, family, protocol, address/CIDR, port and target validation. Rules
and policies may reference zones created from segment zone names, segment IDs
when no zone name is set, and the default `wan` zone for WAN interfaces, as well
as explicitly configured zones.

`bigbox-v1-cm.json`, `bigbox-v1-cm-2.json` and `bigbox-ss.json` enable this
intent. Each reserves `172.28.8.250` through `172.28.8.254` and allows
`lan_rst` to reach those five
`/32` destinations in `lan` on TCP/631. Each UDP/5353 rule allows Guest input to
router-local `224.0.0.251` without a destination zone. No broad inter-zone
forwarding, NAT or bridging is added.

All three target configs (`bigbox-v1-cm.json`, `bigbox-v1-cm-2.json` and
`bigbox-ss.json`) also permit Guest TCP/443 to `172.28.8.250` for printer
status on iPhone and printing capability on Android. Testing with this exception
enabled did not allow Guest access to the printer dashboard. This is an observed result for the tested printer and
firmware, not a guarantee that HTTPS administrative functions are inaccessible.
The firewall permits TCP/443 to this device and cannot distinguish status
requests from management requests on that port. Administrative access has not
been exhaustively verified; any management functions exposed by the printer on
TCP/443 may also be reachable from Guest. The intended exception supports
iPhone printer status and Android printing with this unresolved management-access
risk. Other Admin addresses remain blocked on TCP/443.

The OpenWrt provider uses `mdns-repeater` for cross-network mDNS discovery.
NET expresses the discovery policy, while HAL resolves segment devices through
the same naming and device information used to render network interfaces. It owns the
`mdns_repeater` UCI package and renders exact `/32` entries for the reserved range
plus the destination subnet needed for client queries. No discovery policy emits
or replaces service-access firewall rules.

The mdns-repeater backend supports one active policy and one destination. Each
segment resolves to one enabled Linux device with a known IPv4 subnet. It rejects
ambiguous mappings, overlapping source/client subnets and ranges larger than
15 addresses. Disabled or absent policies produce a disabled configuration and
remove stale lists.

`plan_op().plan.domains.discovery` reports `backend = mdns_repeater` and these
capabilities: `directional = false`, `range_filter = source_ip`,
`service_filter = false`, `port_filter = false`. The whitelist checks the packet
sender, not endpoint addresses inside DNS-SD records. Other services from a
shared device can be discovered, and Guest advertisements also reach Admin.
Actual cross-network connectivity remains governed by the firewall.

Activation runs after network/firewall activation. The firmware supplies
`/etc/init.d/mdns-repeater`, whose `capabilities` command returns
`source-whitelist-v1`. Its `apply` command validates the UCI policy, waits for
IPv4 data devices, restarts the supervised process and checks that it starts.
An enabled apply fails if the script is missing or does not support this contract.
On activation failure, the UCI manager restores all packages and
synchronously reactivates the previous services in dependency order. Recovery
failure is reported separately. Disabled discovery tolerates a missing daemon.
Snapshots expose configured interfaces, whitelist and backend capabilities;
`configured` does not imply the daemon is running. Continuous discovery health
and service counters are not implemented.

## Current source layout

```text
src/services/net.lua
src/services/net/service.lua
src/services/net/config.lua
src/services/net/schema.lua
src/services/net/model.lua
src/services/net/topics.lua
src/services/net/projection.lua
src/services/net/publisher.lua
src/services/net/events.lua
src/services/net/backpressure.lua
src/services/net/stale.lua
src/services/net/hal_client.lua
src/services/net/generation.lua
src/services/net/apply_runtime.lua
src/services/net/wan_runtime.lua

src/services/net/domain/addressing.lua
src/services/net/domain/dhcp.lua
src/services/net/domain/diagnostics.lua
src/services/net/domain/dns.lua
src/services/net/domain/firewall.lua
src/services/net/domain/interfaces.lua
src/services/net/domain/multiwan.lua
src/services/net/domain/routing.lua
src/services/net/domain/segments.lua
src/services/net/domain/shaping.lua
src/services/net/domain/vpn.lua
```

`src/services/net.lua` is a thin entry point. `service.lua` owns the coordinator loop and service state. Domain modules are pure validation and normalisation code.

## Service discipline

`net` follows the Devicecode `fibers` service discipline.

```text
Ops describe possible waits.
Scopes own lifetimes.
Coordinator branches do not block.
Workers perform blocking HAL, diagnostic or backend-facing work.
Completions carry identity and generation.
Finalisers terminate; they do not wait.
```

The coordinator receives a single next event, reduces it into state changes, starts scoped work where required and publishes immediate retained state. It does not perform HAL work inline.

Implemented scoped work includes:

```text
structural apply
  services.net.apply_runtime

WAN speedtests
  services.net.wan_runtime

live WAN weight application
  services.net.wan_runtime
```

Stale completion rejection is centralised in `services.net.stale` and covers apply, speedtest and live-weight completions.

## HAL network provider

The semantic HAL network provider is under:

```text
src/services/hal/backends/network/provider.lua
src/services/hal/backends/network/contract.lua
src/services/hal/backends/network/providers/fake/init.lua
src/services/hal/backends/network/providers/openwrt/init.lua
```

The OpenWrt provider implements the current platform backend. It translates `devicecode.net.intent/1` into OpenWrt packages and runtime operations. `net` must not require it directly.

Current provider operations include:

```text
validate_op
plan_op
apply_op
snapshot_op
watch_op
probe_link_op
read_counters_op
apply_live_weights_op
apply_shaping_op
speedtest_op
```

## Current OpenWrt apply coverage

The OpenWrt provider applies the current Big Box config domains as follows:

```text
network
  unconditional loopback and globals baseline
  segment trunk VLAN devices on the configured base interface
  bridge-backed LAN/system/user/guest segments by default
  direct WAN/uplink segments by default
  segment logical interfaces
  explicit interfaces
  named explicit static route records

dhcp / dnsmasq
  grouped dnsmasq instances by effective DNS policy
  dns cache size
  upstream DNS servers
  top-level DNS records as dnsmasq address entries
  segment content-filter host files through addnhosts/addnmount
  segment-local DHCP pools bound to their dnsmasq instance
  DHCP reservations
  per-segment DHCP options where configured

firewall
  defaults, including extra default keys present in config
  zones and network membership
  forwarding policies
  rules

mwan3
  realised WAN interfaces, members, policies and config-declared rules
  HTTPS stickiness as a product policy rule, not an implicit provider default
  automatic distinct /etc/config/network route metrics for realised uplinks
  health basics and mark mask
  structural mwan3 restart through activation runner after UCI changes
  live weight application through runtime path without mwan3 restart

traffic shaping
  segment shaping profile references are compiled into HAL shaper requests
  OpenWrt backend uses the u32/HTB/fq_codel shaper locally

vpn
  intent is normalised and published
  OpenWrt provider currently reports configured tunnels as unsupported
```

Provider apply is a complete rewrite for the UCI packages it owns. Devicecode-generated OpenWrt packages do not carry `devicecode_*` watermark options; the provider instead returns the semantic-to-generated-name map from `plan_op` and `apply_op` under `openwrt_names`. UCI application uses the scoped UCI manager transaction path with package snapshots and rollback on partial failure. Missing package files are created before apply.


`wan.last_resort` sets what mwan3 does with new client connections when every uplink is
marked offline. It defaults to `default`, which uses the normal route, the lowest metric
installed: tracking only pings, so an uplink can look dead on a network that just blocks
them. Connections already open keep their mark either way. If the link really is dead and
its route is still installed, clients usually wait for a timeout rather than being refused
at once. The box's own traffic through a policy's interface isn't affected either way,
because the policy marks locally generated traffic by its outgoing interface first.

WAN route metrics are generated by NET/HAL and are not product configuration.
They exist so OpenWrt and mwan3 have distinct main-table route metrics for
realised WAN uplinks. `mwan_metric` is the mwan3 member policy tier and is a
separate concept.

GSM-backed members are realised only after NET observes
`state/gsm/uplink/<role>` with `linux.ifname`. NET does not guess `wwan0` or
`wwan1`, and unavailable GSM members are not emitted into `/etc/config/mwan3`.

MWAN rules are product policy under `wan.rules`.  For example, HTTPS stickiness
is expressed as a rule with `proto = tcp`, `dest_port = 443`, `sticky = true`
and `policy = balanced`; the OpenWrt provider translates that into an mwan3
`config rule` using `option sticky '1'` and `option use_policy '<policy>'`.

### Transaction cancellation

Network applies forward caller abandonment to the UCI transaction as a local
cancellation Op. A cancelled queued transaction is discarded without changes.
Before activation, cancellation restores the saved UCI packages without
restarting services. Once activation begins, cancellation is ignored and the
transaction completes normally, including recovery if activation fails.

Other UCI callers can opt into the same behavior with `transaction_op`'s
`opts.cancel_op`; cancelling their wait alone does not cancel admitted work.

## OpenWrt VM generated-config renderer

The OpenWrt VM lane includes a renderer for inspecting the exact generated
`/etc/config` files for the default Big Box NET config without modifying the
VM's real `/etc/config` packages. It is a documentation and regression tool for
reviewing the product config, NET normalisation, GSM realisation and OpenWrt
provider output as one chain.

The renderer is:

```text
tests/integration/openwrt_vm/scripts/render-default-configs
```

The Makefile entry points are:

```sh
make render-default-configs
make print-default-configs
```

`render-default-configs` writes files under:

```text
tests/integration/openwrt_vm/work/generated-default-etc-config/
```

`print-default-configs` does the same and also prints the rendered `network`,
`dhcp`, `firewall`, `mwan3` and `mdns_repeater` files to stdout. The output directory also
contains `manifest.json`, which records the source config, generated OpenWrt
name map, realised WAN members, activation commands that would have been run,
and shaping commands that would have been run.

Internally the tool copies `src` and `vendor` into the VM, normalises
`src/configs/bigbox-v1-cm-2.json`, realises the NET intent and runs the real
OpenWrt network provider against a temporary UCI `confdir`/`savedir`. Provider
activation and shaper command hooks are stubbed so the generated config can be
reviewed safely without touching the VM's live network, firewall or mwan3
state. This makes it useful for reviewing complete UCI output while keeping the
real end-to-end connectivity tests separate.

By default the renderer uses `eth0` as the segment trunk and has no GSM uplink
facts, so only the wired WAN member is realised. The trunk and GSM realisation
inputs can be overridden with environment variables:

```sh
DEVICECODE_RENDER_TRUNK_IFNAME=eth0 make print-default-configs

DEVICECODE_RENDER_GSM_PRIMARY_IFNAME=wwan0 \
DEVICECODE_RENDER_GSM_SECONDARY_IFNAME=wwan1 \
make print-default-configs
```

The GSM override path is the preferred way to inspect configs where semantic
WAN members such as `modem_primary` and `modem_secondary` have been realised
into concrete Linux interfaces. It should show the generated OpenWrt logical
interface names consistently across `network`, `dhcp`, `firewall` and `mwan3`,
while preserving semantic member names where they are valid bounded mwan3
section names.

The renderer complements, but does not replace, the real VM connectivity tests.
`test_openwrt_vm_generated_configs_expected.sh` asserts expected generated UCI
shape, while `test_openwrt_vm_mwan_connected.sh` applies generated config to
the VM and proves that routes and mwan3 are active over the VM WAN links.

## Traffic shaping

The current OpenWrt shaping backend is:

```text
src/services/hal/backends/network/providers/openwrt/tc_u32_shaper.lua
```

It is HAL-local. `net` describes product-level shaping profiles and segment attachments; the backend owns `tc`, IFB, u32, HTB and fq_codel detail.

The model supports per-direction ingress/egress policy, IFB ingress, host-set expansion, per-host HTB/fq_codel deltas, dirty-state recovery and `tc -batch` programming.

`budgeted_peak` uses one HTB class per host with an fq_codel leaf. The class
attaches directly to its HTB qdisc, with no parent class to borrow from:
`rate` and `burst` enforce the sustained rate and refillable burst budget,
while `ceil` and a small `cburst` enforce the peak rate. The peak bucket defaults
to the size calculated by `tc`; the sustained burst budget is not reused for it.
When a segment aggregate limit is configured, it wraps the shared host HTB
qdisc. Host classes must remain parentless within that qdisc to preserve the
sustained limit. `borrow_to_ceil` retains its separate borrowing semantics.
The former nested-stage overrides `sustained_ceil`, `peak_ceil`,
`peak_prio`/`host_peak_prio` and `peak_quantum`/`host_peak_quantum` are retired;
canonical segment configuration never exposed them. Peak bucket sizing can
still be overridden through the backend's `peak_burst`/`host_peak_burst` and
`peak_cburst`/`host_peak_cburst` options.

fq_codel options resolve per field: backend defaults, then
`shaping.host_default.fq_codel`, then `shaping.fq_codel`. Empty tables produced
by normalisation preserve inherited options, and explicit false values such
as `ecn = false` override them.

## WAN runtime

Speedtests apply to WAN members generally, not only cellular/GSM members. The current service starts scoped speedtest work for eligible WAN members when enabled by config, records identity-bearing completions, and then computes live weights from current speedtest results.

Live weight application is also scoped work and is stale-checked before reduction into the model.

### Active uplink

`state/net/backhaul` carries `active_uplink`, the uplink currently carrying traffic:

```lua
active_uplink = {
	status = 'uplink' | 'last_resort' | 'none' | 'unknown',
	uplink_id = 'wan',          -- member carrying most traffic; nil unless status is 'uplink'
	uplink_ids = { 'wan' },     -- every member carrying traffic (several when load-balanced)
	interface = 'wan', metric = 1,
	source = 'mwan3_policy' | 'lowest_metric',
}
```

HAL translates mwan3's live policy into `observed.multiwan.policies_by_semantic`. Policy members name interfaces; where several members share one, the lowest metric owns it. When the configured load-balancing policy (default `balanced`) lists members, those are active. Otherwise the lowest-metric online members are active, which is what mwan3 does under strict failover. With nothing online the status follows `wan.last_resort`: `default` gives `last_resort` (clients use the main routing table), `unreachable` or `blackhole` gives `none`. Before any observation it is `unknown`. Each change emits an `active_uplink_changed` event.

### Speedtest scope

Speedtest settings live in one place, normally `wan.load_balancing.speedtests` (the older `wan.load_balancing.speedtest`, `wan.runtime.speedtests` and `wan.runtime.speedtest` are still read). Config rejects settings in more than one of them, so enablement and options always come from the same entry.

`scope` chooses which uplinks are tested:

- `all` (default): every online uplink is tested in turn. When several are due, the one tested longest ago goes first (ties go to the active uplink), so no backhaul is starved. Members sharing an interface measure one path, so only its owner (lowest metric) is tested; the others are skipped with `shares_interface`. Results feed live weights unless `live_weights = false`.
- `active`: only `active_uplink.uplink_id` is tested, and live weights are never changed (`live_weights.reason = 'speedtest_scope_active'`). Standby uplinks are skipped with `not_active_uplink`, and a test still running on an uplink that stops carrying traffic is cancelled.

`live_weights` (default `true`; ignored by `active`) controls whether `all` feeds results into mwan3 live weights. Live weights rewrite the policy chain across every member they are given, ignoring metric, so under strict failover they would load-balance across the failover tiers. BigBox therefore runs `scope = "all"` with `live_weights = false` (`live_weights.reason = 'live_weights_disabled'`): every backhaul is measured, standby SIMs included, and routing is left to mwan3's metrics.

In both scopes:

- Each tested uplink is re-tested every `interval_s`. Observations are event-led, so the service keeps a timer per uplink for its next deadline: the cached result expiring or a failure retry.
- The uplink carrying traffic is also re-tested when traffic moves to it. A move does not re-test an uplink whose last success is younger than `failover_retest_min_s` (default 300), so a flapping link does not spend modem data on every flap.
- Each speedtest record carries `in_use`: whether that path (its interface) carried traffic when the test started. A test that starts on standby and fails over mid-download still reports `false`.

Telemetry:

Telemetry names the product interface id (for example `modem_primary`), never the generated OpenWrt name, so the series can be joined:

- `speedtest` (`net.<interface>.speedtest`): Mbps for each successful test.
- `speedtest_in_use` (`net.<interface>.speedtest_in_use`): whether that test ran on the backhaul carrying traffic. Standby results show what is left on the table; in-use results are measured under client load.
- `active_uplink` (`net.active_uplink`): the interface carrying traffic, or `last_resort` / `none`. It is sent on each change, with each speedtest result, and every `active_uplink_refresh_s` (service parameter, default 300). Metrics drops samples received before it is configured, and with nothing online no speedtest runs to resend the value. The `any_change` pipeline drops the repeats.

## Observation and drift

Observation is event-led.

```text
events tell us something changed
snapshots tell us what is now true
```

The OpenWrt provider owns raw event ingestion and live snapshots. The current event sources are:

```text
hotplug-style UNIX socket ingress
mwan3.user-style UNIX socket ingress
optional ubus network.interface listener
```

The provider coalesces raw events, takes targeted live snapshots and emits semantic observed events to `net`. `net` reduces those events into observed state and drift.

Current drift is intentionally shallow but structured. It is expected to grow by domain, including firewall, DNS/DHCP, routes, MWAN, shaping and VPN.

## Retained state

`net` currently publishes:

```text
state/net/summary
state/net/apply
state/net/segments
state/net/vlan-policy
state/net/segment/<id>
state/net/interface/<id>
state/net/addressing
state/net/dns
state/net/dhcp
state/net/firewall
state/net/routing
state/net/wan
state/net/wan_runtime
state/net/shaping
state/net/vpn
state/net/diagnostics
state/net/observed
state/net/drift
```

`net` owns `state/net/...` only. It does not publish into `state/wifi/...`, `state/wired/...` or `state/device/...`.

## Current tests

Relevant coverage in this tree includes:

```text
unit net config validation and Big Box clean config shape
unit net service behaviour, stale completion handling and WAN runtime behaviour
unit HAL OpenWrt provider planning/application for DNS, firewall, routes and shaping
unit UCI manager transaction and rollback behaviour
OpenWrt VM baseline
OpenWrt VM UCI manager
OpenWrt VM network provider apply/snapshot/live snapshot
OpenWrt VM observer ingress
OpenWrt VM VLAN/MWAN/shaping
OpenWrt VM live MWAN weights
OpenWrt VM segment trunk
Big Box phase-one composition and broken-trunk checks
```

The VM suite confirms the main OpenWrt-facing seams against a real OpenWrt test target.

## Current limits

Current deliberate limits:

```text
VPN tunnel application is not yet implemented in the OpenWrt provider.
Drift modelling is still early and should be expanded by domain.
The segment trunk implementation is Phase 1 and assumes the configured base interface.
Traffic shaping is powerful but still one backend strategy, not a product-wide optimiser.
```

## Design north star

`net` is the connectivity brain of Big Box and Get Box while remaining platform-agnostic.

```text
net decides connectivity policy.
wifi realises wireless access and wireless transport.
wired realises wired fabric.
HAL performs host/device-specific work.
Devicecode publishes clear, explainable state and decisions.
```
