# GetBox v2 switch support

GetBox v2 uses Linux DSA/netifd. All four external LAN ports attach directly
to `br-jng`, serving Jangala at `172.28.1.1/24`. WAN remains the separate
`eth1` interface. The CPU conduit `eth0` and unidentified internal `wwan`
port are not configurable external sockets.

| Socket | Linux device | Network | Management access |
| --- | --- | --- | --- |
| LAN1–LAN4 | lan1–lan4 | Jangala, ordinary untagged Ethernet | Dashboard and SSH |
| WAN | eth1 | Existing wired WAN policy | Existing WAN firewall policy |

There is no intermediate `br-ports`, VLAN32 child, Admin/Internal LAN or AP
trunk in the product defaults. Existing Wi-Fi attachments still use `jng`.
Shaping, DHCP/DNS, firewall and cellular/WAN policy continue through NET's
existing implementation.

## Network configuration

Fixed LAN membership belongs to `net.data.interfaces.jng.members`:

```json
"jng": {
  "kind": "bridge",
  "role": "lan",
  "segment": "jng",
  "members": ["lan1", "lan2", "lan3", "lan4"]
}
```

The product omits `net.data.wired` and `net.data.segments.jng.vlan`. NET's
normal OpenWrt renderer produces the following relevant network sections:

```uci
config device 'dev_bridge_jng'
        option name 'br-jng'
        option type 'bridge'
        option bridge_empty '1'
        list ports 'lan1'
        list ports 'lan2'
        list ports 'lan3'
        list ports 'lan4'

config interface 'jng'
        option device 'br-jng'
        option proto 'static'
        option ipaddr '172.28.1.1'
        option netmask '255.255.255.0'

config interface 'wan'
        option device 'eth1'
        option proto 'dhcp'
        option peerdns '0'
        option metric '11'
```

NET is the sole writer. Its existing package transaction replaces obsolete
network sections when migrating from the VLAN layout. Activation failure
uses the existing transaction rollback. The VLAN-specific post-activation
verification hook only runs for configurations opting into `net.wired`;
plain-bridge membership is reported by the local observer and bench helper.

Wired surfaces and Device assembly retain stable port identities for local
status. With the fixed product layout, port membership is configured in NET;
changing a Wired attachment alone does not reconfigure a physical port.

The optional `net.wired` VLAN compiler remains available to configurations
that explicitly need per-port VLAN assignments. Its tests use an explicit
VLAN fixture independently of the product defaults. BigBox v1's HTTP switch
provider and configurations retain their existing path.

## Local observations and cloud telemetry

The `openwrt_dsa` provider targets `br-jng` with `vlan_filtering=false`:

- `ubus call network.device status` supplies carrier, speed/duplex and link
  properties for the five external sockets every five seconds.
- `ip -j -d link show` checks bridge membership and disabled VLAN filtering
  every 30 seconds. WAN must remain outside any bridge. Wi-Fi interfaces may
  also join Jangala.
- Plain mode reports access attachment and filtering disabled, without
  inventing a PVID or tagged/untagged VLAN lists. Missing/wrong bridge state
  is degraded and can recover on a later successful observation.

The provider's existing default remains `vlan_filtering=true` for explicit
VLAN configurations, which continue to use `bridge -j vlan show`. The bench
helper passes the configured mode through to the provider.

Cloud metric namespaces stay `net.jng.*`, `net.wan.*` and
`net.modem_primary.*`. Interface traffic counters continue to read their
resolved Linux L3 devices, including `br-jng`, `eth1` and `wwan0`. They are
router-interface counters and do not measure every hardware-switched frame
between LAN clients. No per-port scalar export or LLDP collection is added.

Plain observation mode uses the existing `ubus` and `ip-tiny`; it does not
invoke `bridge`, ethtool or lldpd. The optional VLAN path still requires
`ip-bridge`.

## Validation

Run from devicecode-lua:

```sh
make test
TEST_FILTER=getbox_v2 make test
TEST_FILTER=dsa_observation make test
make build build-vendor
make check-indent
```

Target regressions check one direct four-port bridge, one LAN address,
correct DHCP/firewall bindings, separate WAN, unchanged shaping and logical
metric aliases. Observer tests cover plain and VLAN modes, incorrect
membership/filtering, recovery, and absence of a VLAN-tool dependency in plain
mode.

The existing disposable OpenWrt VM VLAN regression explicitly constructs a
VLAN configuration to retain optional compiler coverage. It is not a test of
the plain product default:

```sh
OPENWRT_SSH_PORT=2292 tests/integration/openwrt_vm/tests/test_getbox_dsa_switch.sh
```

On a recoverable bench box, install a candidate and verify DHCP/DNS,
dashboard/SSH, shaping and client-to-client connectivity on all four LANs;
check WAN/cellular failover, restart and reboot persistence. Kernel links
should place lan1–lan4 directly under `br-jng` with VLAN filtering disabled,
and keep eth1 separate. A firmware image build and physical validation of
this simplified layout remain outstanding.

The opt-in helper is read-only; it does not upload, restart services or write
UCI. Run it locally from a checkout with dependencies and an effective config:

```sh
touch /tmp/gb2-safe-bench
GB2_SAFE_BENCH=1 luajit tools/gb2-switch-readback.lua src/configs/getbox-v2.json
```

Prior supervised checks of the VLAN-based implementation established the
single-Jangala addressing, dashboard/shaping and WAN failover behaviour. They
do not validate this simplification. No physical-device operations accompany
this branch.
