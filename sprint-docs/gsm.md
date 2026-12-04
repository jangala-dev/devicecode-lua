# GSM Service Documentation

## Overview

The GSM service is responsible for managing GSM modems, handling their configuration, and ensuring they connect to the network using appropriate APNs. This document provides a high-level overview (black box) and a detailed internal explanation of how the `gsm.lua` module works.

## GSM Interface Overview

### Responsibilities

- **Modem Management**: Detects and manages GSM modems.
- **Configuration Handling**: Applies configurations to modems based on their IMEI or device type.
- **Network Connection**: Attempts to connect modems to the network using ranked APNs.
- **State Monitoring**: Monitors the state of modems and handles state transitions.

### Key Functions

- **`gsm_service:start`**: Starts the GSM service and initializes the modem manager.

### Bus Interactions

- **Incoming Messages**:
  - **Modem Capability**: Subscribes to `hal/capability/modem/+` to handle modem capability messages.
  - **Modem Info**: Subscribes to various endpoints under `hal/capability/modem/<modem_index>/info/` to get state and hardware information
  - **Configuration**: Subscribes to `config/gsm` to handle configuration messages.

- **Outgoing Messages**:
  - **Modem Control**: Publishes commands to various endpoints under `hal/capability/modem/<modem_index>/control/` to navigate modem through the state machine.
  - **Network Interface**: Publishes network interface information to `gsm/modem/<modem_idx>/net-interface`.

### Configuration

- **Default Configuration**: Holds default settings for modems.
- **Known Modems**: Specific configurations for known modems identified by IMEI or device path.

Set `pdp_type` in `modems.default` or override it in a `modems.known` entry.
Accepted values are `IP`, `IPV4V6`, and `IPV6`. Modems inherit the default;
if neither specifies a type, GSM uses `IP`.

```json
{
  "schema": "devicecode.config/gsm/1",
  "modems": {
    "default": { "enabled": true, "pdp_type": "IP" },
    "known": [
      { "name": "primary", "imei": "123456789012345", "pdp_type": "IPV4V6" }
    ]
  }
}
```

Whenever an autoconnecting modem is disabled, GSM checks active PDP contexts
against its configured `pdp_type` before enabling it. A mismatch is corrected
within a service-lifetime scope consisting of the modem ID, SIM identity (or a
fallback while ICCID is unavailable), effective PDP type, and CID. The write
preserves the complete existing `CGDCONT` definition after the PDP type,
including APN and modem-specific fields.

Enforcement is bounded and monotonic for the lifetime of the GSM service:

- A scope permits two failed outer inspections. Successful inspections do not
  consume or reset this budget.
- Each CID permits two correction invocations. An invocation is consumed before
  dispatch, including a pre-dispatch rejection.
- A correction episode permits two restart reservations. Reservations are made
  before the restart RPC and are not refunded after failure or cancellation.

Verified applied corrections continue through the remaining eligible CIDs and
then share one restart episode. A correction whose result is uncertain also
requires a restart, but stops later sibling corrections. Definite rejections do
not require a restart and allow later siblings to proceed unless that CID has
exhausted its correction budget. If a second rejection follows changes already
made in the same pass, GSM services their restart episode first, then fails open
without a post-restart inspection. Normal successful restarts always require a
fresh disabled-state inspection before enable.

When a budget is exhausted, GSM emits `pdp_enforcement_exhausted` at error level
with the budget kind (`inspection`, `correction`, or `restart`), its absorption
scope, modem, affected CID or CIDs, effective type, counts and limit, and
`enable_proceeding=true`; enabling then proceeds in that disabled pass. A CID
blocked by restart exhaustion is skipped on later passes, while eligible or new
CIDs remain enforceable. Enforcement state survives modem object recreation,
configuration application, temporary SIM absence, and fallback-to-ICCID
migration, but is neither persisted to disk nor evicted during the service
process lifetime.

If no contexts are reported active, no contexts are rewritten.
Replies containing another PDP command's records or a different command echo,
and active CIDs missing from the context list, fail inspection and prevent enabling.
Successful inspections log `pdp_contexts_checked` with the requested type and each
CID's observed type/activity. PDP logs never include raw ICCID, IMSI, APN,
credentials, private SIM keys, or the preserved context-definition tail.

PDP commands are allowed in disabled or registered state; restart is allowed from
any state. Unsupported manufacturers retain their existing enable/connect behavior.
The backend prefers the secondary AT port and falls back to the primary AT port
when no secondary port is available.
Changing this setting does not immediately disconnect an already connected modem;
it is enforced the next time an autoconnecting modem is disabled. Modems with
autoconnect disabled are not reconfigured or restarted.

### AT command ownership

AT callers use `services.hal.backends.modem.at.send_op(port, command, opts)`.
The modemcard manager starts and binds a scoped `at_proxy`, following the UCI
manager's explicit lifetime ownership. One bounded FIFO worker serves each
canonical serial-port path, so different drivers and fibers share a port while
separate modems can progress concurrently. The default queue capacity is 16
waiting commands per port; a full queue returns `AT proxy busy` without dispatch.
Queued requests whose callers cancel are skipped; their bounded mailbox slots
are released when the worker reaches those entries. Request options are copied
at admission.

`opts.timeout_s` defaults to 10 seconds and starts when the worker begins the
exchange. `opts.queue_timeout_s` separately bounds queue waiting to 30 seconds
by default; an expired request returns `at_queue_timeout` and never dispatches.
Caller/RPC cancellation withdraws queued work and abandons only the wait for an
active command, whose worker still owns the exchange.

A command timeout returns `nil, 'at_command_timeout'`. The worker allows 100 ms
for the original reader to drain a late terminal. If none arrives, it closes and
joins that exchange before probing `AT` with one recovery reader. Recovery
requires two acknowledged probes, each followed by 500 ms without response
activity; known registration and Quectel URCs do not restart that quiet interval.
Each probe waits up to one second, within a total recovery budget of 10 seconds
including writes. Failed recovery returns `at_recovery_failed` to pending
requests. A later request retries recovery before its command can dispatch.
Recovery never retries the original command or changes its timeout result.

This is a best-effort resynchronisation heuristic: arbitrarily delayed replies
can remain ambiguous, and another process may consume a response. Logs record
command timeouts and recovery start, success and failure without command
arguments. Modem port information publishes before optional identity/firmware
refreshes, so a firmware lookup cannot hide the network interface from GSM/NET.
The RM520 firmware reader consumes the final `OK` as well as the version line.

Standalone tools must explicitly create/start/bind a proxy under their lifetime
scope and perform `proxy:shutdown_op()` before normal completion. Owner
cancellation closes active exchanges and wakes pending callers. Rebinding waits
until the previous proxy has finished closing its readers. The low-level
`at_transport` module is reserved for the proxy and transport tests.

This coordinates Devicecode callers within one process. ModemManager and other
processes opening the same port remain independent owners; selecting the second
reported AT port does not reserve it exclusively for Devicecode.

### Cellular generations

Within the existing `devicecode.config/gsm/1` schema, modem defaults and individual
`modems.known` entries may specify:

```json
"init_search_band": "4g",
"cellular_modes": {
  "preferred": "4g",
  "allowed": ["3g", "4g"],
  "startup_timeout_s": 60
}
```

Generations are `2g`, `3g`, `4g`, and `5g`. Preferred may also be `none` to request
no explicit preference. Both fields must be present after inheritance from modem
defaults. Missing fields inherit individually; an explicit allowed list replaces
the default list completely. Allowed lists must be nonempty; duplicates and order
have no significance.

GSM applies settings only when the modem advertises an exact preferred/allowed
pair. If no pair matches, GSM logs a warning and leaves the modem's current modes
unchanged. It does not add or remove allowed generations or substitute a different
preference for a multi-generation request. With a single allowed generation,
`preferred = none` and preferring that generation are equivalent; GSM accepts
either representation advertised by the modem.

`init_search_band` enables temporary narrowing on initial acquisition. It accepts
`2g`, `3g`, `4g`, or `5g` and inherits from `modems.default`. All shipped GSM targets
set it to `4g` for default and known modems. Omit it from both inheritance layers
to apply the full allowed/preferred policy immediately, or use `false` on one
modem to override an inherited value. Removing the flag during the initial window
restores the full policy immediately.

When enabled, GSM temporarily allows only the requested generation if it is in
the configured allowed list. Otherwise it selects 4G, then 3G, then 2G, considering
only allowed generations.
A 5G-only configuration remains 5G-only. The initial restriction is applied before
GSM enables or connects the modem. A transient failure to apply it defers those
actions until a policy is verified. If the startup window expires first, retries
apply the full configured policy before enabling or connecting.
Single-generation initial policies are also verified before enable/connect,
including 5G-only. Failed-state SIM recovery and its retries continue while mode
settings are pending.

When initial narrowing is enabled, on the first observed connection or after `startup_timeout_s` (default 60 seconds),
GSM restores the complete configured allowed list and preferred generation. The
window starts at the first usable reconciliation and includes mode-setting retries.
Zero skips the temporary restriction; other values must be finite nonnegative
numbers. Changes to unrelated settings, replayed configuration, and ordinary
reconnections do not restart the window. An already-connected modem skips it.
In-flight modem operations finish before expansion, and an initializing, locked,
or connecting modem waits for a usable state. The expansion timer does not bypass
an APN retry cooldown. The modem and network decide whether and when to move to another
generation after expansion; this policy does not force a handover.

Both the full configured combination and the temporary single-generation
combination must be advertised by the modem. If the temporary combination is
unsupported, GSM logs a warning and applies the full configured combination.
It never adds a generation excluded by the user.

Settings apply on modem discovery, configuration changes, and recovery, including
when `autoconnect` is false. Initialization, locked SIMs, and failed modem states
defer application until the modem becomes usable. Changes apply to connected
modems and may briefly interrupt connectivity. GSM skips an already-matching
setting, verifies writes by reading the modes back, and retries I/O/apply failures
after 20 seconds independently of APN retries. Invalid or unsupported requests
produce per-modem warnings without blocking normal connection management.

Omitting `cellular_modes` preserves existing behavior. Removing the effective
settings stops managing modes; it does not reset the modem to automatic selection.
If removed during the temporary restriction, GSM first restores the last configured
full combination, retrying transient failures before releasing control.
Unsupported requests and application failures log the requested pair and reason.

HAL exposes `get` fields `supported_modes` (a list of combinations) and
`current_modes` (one combination), each shaped as `{preferred, allowed}`. The
`set_modes` control operation takes typed `ModemSetModesOpts(preferred, allowed)`.
The modem backend provides `read_modes()` and `set_modes(preferred, allowed)`;
generation configuration validation belongs to GSM.

## GSM Internal Overview

The reproducible on-box comparison is documented in
[`tests/integration/onbox/init_search_band/README.md`](../tests/integration/onbox/init_search_band/README.md).

### Successful APN preferences

Each modem accepts an `apn_cache` boolean, inherited from `gsm.data.modems.default`
and overridden by its matching `known` entry. The default is `true`, including
when omitted; all target defaults set it explicitly. Setting it to `false`
disables cache lookup, identity reads for caching, learning and failure eviction
for that modem. Existing preferences remain available when re-enabled or used
by another enabled modem. Live configuration changes invalidate pending learning.

```json
"modems": {
  "default": { "apn_cache": true },
  "known": [
    { "id_field": "imei", "imei": "123456789012345", "apn_cache": false }
  ]
}
```

GSM keeps up to 64 per-SIM preferences, bounded to 64 KiB, using ICCID and the
SIM's current MCC/MNC, IMSI, SPN and GID1 selection context. A preference is
learned after the attempted APN has a confirmed `connected` modem state. It
records the current candidate name, APN and ranking tier; authentication values
are always taken from the current APN list and are not copied into the cache.
An already-connected bearer with an unknown APN does not create a preference.

On reconnect, a matching preference moves ahead of equally ranked eligible
candidates. Explicit custom APN order, higher-priority MVNO matches and
`apn_rank_cutoff` still apply. Removed/changed APNs and changed SIM selection
identifiers are cache misses. A failed preferred attempt falls back to the
normal remaining candidates and evicts that hint; carrier throttling retains
its existing six-minute backoff. A settle timeout while still `connecting`
preserves the hint and defers further APN attempts until a subsequent modem
state transition. SIM/config changes invalidate pending learning.
A confirmed bearer connection is the learning criterion; Internet reachability
remains the NET service's responsibility.

A service-owned background worker reads/writes through the artifact-store
capability (`main`, `require_durable`), whose configured data root is
`/data/devicecode/artifacts`. The GSM control store holds only a small
`successful-apns-v1` pointer to the latest committed snapshot. Commit precedes
pointer publication, and old artifacts retire only after publication succeeds.
Lost acknowledgements reuse the pending commit; uncertain appends are aborted.
A crash between commit and pointer publication may leave an unreferenced artifact
for store maintenance, while the prior snapshot remains usable.

Malformed cache/index content and missing blobs are cache misses. Unavailable
storage does not gate modem connection: the worker retries, merges successes
learned while loading, and serializes both modems' updates. Closed write sessions
are replaced after checking whether their commit already became durable.
Filesystem errors or damaged provider metadata require the artifact store to
recover before persistence resumes. Unchanged successful reconnects do not write
again. ICCID and selection identifiers stay in the cache body and are not added
to logs or public state. Durable artifact IDs now use Linux kernel UUIDs so
fresh processes cannot repeat the unseeded Lua PRNG sequence.

The [APN cache on-box benchmark](../tests/integration/onbox/apn_cache/README.md)
warms durable preferences before comparing alternating disabled/enabled trials.
It saves per-modem connection timings, APN attempts and cache-hit evidence, and
restores the original runtime/configuration after the test.

### Connection-critical modem reads

MCC/MNC and operator/access-technology reads use the HAL `network` group.
Optional `active_band_class` telemetry uses a separate `radio` group and
`ModemRadioInfo` backend snapshot. A QMI `read_network_info()` therefore requests
home-network identifiers without waiting for `--nas-get-rf-band-info`; the
regular information emitter collects the radio group independently of APN
selection. The public `active_band_class` getter, info schema and timestamps
remain available.

RF-band queries have a five-second deadline covering output and process exit. A failed or timed-out
radio query does not prevent network identifiers from being returned and does
not advance the band's observation timestamp. Backends without radio enrichment
successfully observe an absent band through the default `read_radio_info()`.
Subprocess cleanup uses the command's owning fiber scope.

This first Android-inspired efficiency follows AOSP's separation of registration
polling and radio telemetry: see `SignalStrengthController.java` (`EVENT_POLL_SIGNAL_STRENGTH`)
and `ServiceStateTracker.java` (`EVENT_PHYSICAL_CHANNEL_CONFIG`) in
`aosp-telephony`, reference revision `307806916047d68377ff74674f95ca499243e068`.
RAT policy, APN ranking/MVNO identity reads and PDP reconciliation are unchanged.
The regression test holds a radio query open for 60 simulated seconds, verifies
that MCC/MNC return without advancing time, and verifies the radio deadline.
Actual registration/connection gains still need hardware measurement.

### Data Structures

- **`configs`**: Holds configurations for modems, indexed by IMEI or device type.
- **`modems`**: Stores active modems, indexed by preferred ID fields (IMEI or device).

### Classes and Methods

#### `Modem` Class

- **`Modem:autoconnect(ctx, cutoff)`**:
  - Gathers Modem and sim information.
  - Retrieves ranked APNs and attempts to connect using them.
  - Monitors the connection status and retries if necessary.

- **`Modem:enable_autoconnect(ctx)`**:
  - Spawns a fiber to monitor modem state changes.
  - Handles state transitions such as `failed`, `no_sim`, `disabled`, `registered`, and `connected`.

- **`Modem:update_config(config)`**:
  - Updates the modem configuration and enables/disables autoconnect based on the configuration.

- **`new_modem(ctx, bus_conn, imei, index, modemcard)`**:
  - Creates a new modem instance and initializes its context, bus connection, IMEI, index, and modem card.

#### `gsm_service` Table

- **`gsm_service:start(service_ctx, bus_connection)`**:
  - Starts the GSM service by spawning a fiber for the GSM manager.
  - The GSM manager handles modem capability detection and configuration updates.

### Event Handling

- **`modem_capability_handler(ctx, bus_conn, modem_capability_msg)`**:
  - Handles modem capability messages, subscribes to modem information topics, and updates the modem configuration.

- **`config_handler(config_msg)`**:
  - Handles configuration messages, updates the default and known modem configurations, and applies them to active modems.

### GSM Manager

- **`gsm_manager(ctx, bus_conn)`**:
  - Subscribes to modem capability and configuration topics.
  - Processes capability and configuration messages in a loop, updating modem states and configurations as needed.

### Modem State Transitions

```mermaid
stateDiagram
    [*] --> Disabled
    [*] --> Failed
    Disabled --> Enabled : enable
    NoSim --> Disabled : sim_inserted
    Registered --> NoSim
    Connected --> NoSim
    Enabled --> Registered : sim_detect
    Registered --> Connecting : autoconnect
    Connecting --> Connected : success
    Failed --> Disabled : fix_failure
```
