# APN cache connection benchmark

Run from the devicecode-lua checkout inside the devcontainer:

```bash
luajit tests/integration/onbox/apn_cache/test_box.lua \
  --ask-pass --host root@172.28.100.1 --rounds 2 --timeout 600
```

Use `--imei 123456789012345` to select one modem. Otherwise the test selects all
configured, enabled modems with `autoconnect: true`. `--help` lists shared
authentication, runtime, target, build and artifact-directory options. The box
needs its local UI HTTP API, ModemManager and the OpenWrt Devicecode service.
Missing dependencies are installed through the shared on-box helper.

The runner builds the current checkout once and stages the box's effective
configuration without changing source config files. Each phase stops Devicecode,
resets selected modems, waits for fresh disabled ModemManager objects, then
starts a fresh Devicecode process. Radio modes, PDP settings and APN lists stay
the same between phases. Other modems keep their configured cache setting.

1. **Warmup with caching enabled:** connect and confirm that the successful APN
   preference is durable. An unchanged preference already on disk also satisfies
   this check; the test does not erase existing cache data.
2. **Measured reconnections:** disable then enable caching. With the default two
   rounds, repeat in reverse order: enabled then disabled. These are connections
   after warmup; warmup is excluded from the statistics. Every phase restarts the
   process, so enabled trials exercise persisted data rather than only memory.
3. **Restore:** restore the original runtime, bootstrap/persistent configuration,
   and whether the service was running. Failure/interruption uses the same
   recovery path, with logs and backups retained locally. Learned cache artifacts
   remain on the data partition as normal runtime data. Installed packages remain.

Each eligible enabled trial must show a cache hit for the APN learned during
warmup, a fresh APN attempt, and a confirmed `connected` transition. Disabled
trials must show neither cache lookup nor learning. The successful APN must
match warmup in both arms; a changing successful APN invalidates the comparison.
Custom APNs retain explicit ordering: their results are marked ineligible for
cache reordering and do not require a cache hit. A cache hit may leave candidate
order unchanged if the working APN already came first.

The private artifact directory contains `results.json`, accumulated structured
GSM records per phase, service logs, one build archive, and original runtime and
configuration backups. Results include, per modem and phase:

- Devicecode process start to confirmed connection.
- First observed registration to connection, when registration was logged.
- First APN attempt to connection; attempt count and candidate names.
- Cache hits, successful candidate, eligibility, and persistence evidence.
- Per-arm sample counts, means and medians. `saved_seconds` is disabled mean
  minus enabled mean; a negative value means enabling caching was slower.

Timings use the box's `/proc/PID/stat` start tick divided by its `CLK_TCK`, and
monitor `mono` timestamps from the same box. They measure process startup and
observed bearer connection, not power-on time or Internet reachability. Polling
does not set the measured endpoint. A process replacement invalidates a trial.
The runner requests `/api/logs?min_level=debug&service=gsm` and its `boot=true`
variant so cache evidence is included. Plain `/api/logs` keeps its `info` default;
explicit log levels and service filters are validated by the HTTP handler.
Keep the box awake throughout the test. Network conditions and modem/carrier
caches still vary; alternating order reduces that bias without removing it.
There is no required positive speedup: caching mainly helps when otherwise
unsuccessful, equally ranked APNs would be tried before the working one.

Run offline scenario coverage without a box, credentials or a build:

```bash
cd tests
TEST_FILTER=apn_cache_onbox luajit run.lua
```

It checks warmup-before-comparison, alternating order, persisted-hit verification,
monotonic timing, stale/other-modem records, custom APN behavior, restoration on
failure, and rejection of measurements spanning different processes.
