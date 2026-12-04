This repository contains the Lua version of [Jangala's](https://www.janga.la) `devicecode`, the
program that powers our Big Box and Get Box devices.

## Run devicecode (current runtime)

Use the devcontainer for dependencies (see [.devcontainer/devcontainer.json](.devcontainer/devcontainer.json)).

Runtime entrypoint is `src/main.lua`.

For on-box runs, copy both `src/` and `vendor/` to the target, then run devicecode from inside `src/`.

### Required environment variables

- `DEVICECODE_SERVICES`: Comma-separated services to start (example: `hal,config,monitor`).
- `DEVICECODE_CONFIG_DIR`: Directory that contains `<CONFIG_TARGET>.json` used at startup by HAL.
- `CONFIG_TARGET`: Base filename (without `.json`) for the config blob consumed by the config service.

### Optional environment variables

- `DEVICECODE_ENV`: `dev` or `prod` (defaults to `dev`).

### Run command

Run from `src/` so Lua module paths resolve correctly:

```bash
cd src
DEVICECODE_ENV=dev \
DEVICECODE_SERVICES='hal,config,monitor' \
DEVICECODE_CONFIG_DIR=/path/to/config/dir \
CONFIG_TARGET=config \
luajit main.lua
```
## Diagnostic telemetry pipelines

The shipped BigBox configs use change-driven reporting to retain diagnostic
movement while suppressing repeated small fluctuations. Absolute differences
are measured from the last accepted value, so gradual growth accumulates into
a report. Processing state is separate for each device/metric/modem endpoint.

| Metric | Pipeline |
| --- | --- |
| System CPU utilisation | Absolute change of 2 percentage points |
| System memory utilisation | Absolute change of 0.5 percentage points |
| System temperature, where configured | Absolute change of 2 degrees C |
| Modem SNR / RSRQ | Absolute change of 2 dB |
| Modem RSSI | Absolute change of 5 dB |
| Modem RSRP | Existing 5% relative step, with periodic refresh |
| MCU charger `vin` / `vsys` | Absolute change of 50 mV |
| MCU allocation, `bigbox-v1-cm` | Existing 60-second time trigger, then 5% relative change |
| MCU allocation, `bigbox-v1-cm-2` | Existing 60-second time trigger |
| `system.heartbeat` | Unfiltered constant `1`, refreshed every 30 seconds and coalesced into one-minute publishes |

All listed change filters include `max_interval: 900`. The first observation
passes, then a reading passes when either its change reaches the threshold or
15 minutes have elapsed since the last accepted reading. A qualifying change
does not wait for that interval. Refresh uses the next available input sample;
it does not invent readings while a sensor is unavailable. The interval resets
on any accepted reading and is separate for every endpoint. This extends the
existing `DiffTrigger`; old pipelines without `max_interval` behave as before.

The independent heartbeat fiber starts immediately and does not wait for
configuration or HAL sensor reads. Its empty processing pipeline lets repeated
constant values reach the cloud. Refreshing twice per publish period keeps the
sample at most 30 seconds old at a normal publish boundary; coalescing still
produces only one heartbeat record per publish. It reports service liveness; it does not
establish that every hardware capability is healthy. Cloud publishing remains
at 60 seconds in all shipped configs, inside the existing two-minute online
window during normal delivery.

These initial thresholds were selected from seven days of Grafana telemetry
and a one-hour local capture. The two MCU profiles showed very different
allocation patterns; this distinction does not establish their cause. A 5%
allocation filter suppressed most records on CM, but almost none on CM-2.
RSRP retains its existing relative step because smaller absolute steps could
increase traffic.

No additional time gates are placed ahead of CPU, memory, temperature, modem
signal or charger-voltage changes. Existing fault-state pipelines remain on
any-change. Sampling and HTTP publish intervals are unchanged, so the filters
do not guarantee capture or delivery of sub-minute faults. Delta triggers do
not replace board-specific fault/limit detection.

CPU values retain their existing instantaneous meaning; sustained-load and
memory-growth diagnosis belongs in cloud trend analysis. Unchanged gauges
refresh on the next available reading after 15 minutes. Use last-known values with their
timestamps and time-weighted aggregation: record-weighted daily averages are
biased by change-driven reporting.

## Build

Run `make build-all` to copy sources into `build/` and inject secrets into config files.

### Secret substitution

Config files under `src/configs/` may contain `$VAR` placeholders for sensitive values (credentials, URLs, etc.). During `make build-all`, these are replaced in the **build output only** — `src/` is never modified.

Create `.env.secret` in the repository root with the following keys:

```
SWITCH_USERNAME=
SWITCH_PASSWORD=
UNIFI_ADDRESS=
CLOUD_URL=
USER_SALT=
```

`.env.secret` is listed in `.gitignore` and must never be committed. If the file is absent, `make build-all` will print a warning and leave placeholders unreplaced.

## Vendor Versions

`lua-fibers`: v0.8.1
`lua-trie`: v0.3
`lua-bus`: v0.4
