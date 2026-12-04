# Initial RAT search comparison

Run from `devicecode-lua` on the box's local network:

```sh
make env
luajit tests/integration/onbox/init_search_band/test_runner.lua
luajit tests/integration/onbox/init_search_band/test_box.lua \
  --host root@172.28.100.1 --ask-pass --timeout 420
```

This changes the live runtime/config and resets each modem. It tests the new build
**with `init_search_band: "4g"` first, then with the field absent everywhere**.
It uses the shared modem recovery test, including HAL/GSM lifecycle assertions,
producer monotonic timestamps, stable equipment identities and NET online checks.
Both phases restore and verify the original runtime files and persistent config,
also on failure/interruption. Cleanup stops the candidate and restores/verifies
each captured hardware mode pair before restoring files and restarting the
original service. File rollback still runs if hardware restoration fails, and
the run reports that cleanup failure. Hardware acquisition history is not cleared or
changed explicitly. The normal application may provision PDP contexts as usual.

The first phase builds once and preserves the box's installed APN database.
The second reuses that exact archive, overwriting only the active target config.
Each phase derives its config from the same frozen baseline and changes only
`init_search_band` in modem defaults and all known entries. If an older box has
no `cellular_modes` policy for a selected modem, the test snapshots that modem's
current hardware allowed/preferred modes and uses them in **both** phases.
Explicit configured policies are preserved. `policy-sources.json` records which
baseline each modem used; original configuration is restored after each phase.
A second identity check and copied SSH host key prevent switching boxes between phases.
Use `--known-hosts FILE` to preload a previously trusted key, `--password-file FILE`
for noninteractive authentication, and `--yes` to skip the initial identity prompt.
`--imei IMEI` limits readiness checks, resets, timing and mode restoration in
both phases to that modem, allowing an unrelated modem to have no SIM.

Selected modems must already be connected, permit 4G plus at least one other
supported generation, and exclude 2G. Settle PDP provisioning before measuring;
an extra application-triggered reset correctly fails this test. The enabled
phase must show LTE-only acquisition and expansion inside each reset's log
boundaries; the absent phase must show neither startup event. Both must finish
connected with the full configured mode pair verified directly through mmcli.

Artifacts are private and may contain credentials, configuration and full IMEIs.
The parent `results.json` contains per-modem timings and differences. Each child
contains its tested config, build archive, raw service log, lifecycle/timing
results and restoration verification. Timings start at HAL modem reappearance:
this excludes power-on/enumeration time. It reports first GSM connection and NET
online separately; expanding modes can cause another registration before NET
is usable. This is one ordered pair, not a controlled RF benchmark. Repeat runs when
studying cache/network effects; do not infer the cause of a delay from one pair alone.
