# Changelog

## Unreleased

- Add `group()` to associate events with accounts and update account
  properties. `track` now refuses `$group_set`. A recovered Defold crash
  carries the accounts saved by the crashed run.
- Mark the first event of each session with `$session_start`. `track` and
  `register` drop `$session_start`, `$groups`, `$referrer_host` and the
  `$utm_*` properties with a warning.
- Include the current `$screen_name` on tracked events, identity and profile
  updates.
- Include configured release and update IDs and non-production environments
  on every event. A recovered Defold crash no longer carries the new run's
  update ID.
- Error reports drop super properties when they would exceed 255 properties.
- Recovered Defold crashes use the crashed run's last known time and
  environment. Crash user fields 26 and 27 are now also reserved.
- Report a previous native crash with the crashed run's release, app version
  and session, and with no breadcrumbs, never the new run's. Defold crash user
  fields 28 to 30 are now reserved for this.
- Skip native crash frames whose addresses appear to contain pointer authentication bits.
- Unlike 0.1.0, the SDK replaces absolute script paths with `/` and the file
  name in stack frames, anonymous function names and the source locations
  at the start of error messages.
- Report native frames and the modules they use from Defold’s crash record.
- Read the screen at the time of the crash from Defold crash user field 31.
- Limit `$modules` in error reports to 50 entries and 16 KiB.
- Keep Defold’s first-frame timing rule when the first `dt` is invalid.
- Record custom timings with `time`, `time_end` and a host-supplied
  `clock.monotonic_ms` function.
- Set the current screen with `screen` and normalise paths with `route_name`.
  Error reports include `$screen_name` when set and `$mechanism` (`exception`
  for Lua errors, `signal` for previous Defold crashes).
- `track` now refuses `$timing`, `$app_start`, `$screen_load`, `$web_vitals`,
  `$hang`, `$frame_stats` and `$network_stats`.
- Added `performance` and `performance_sample_rate` options.
- Defold now advances its clock with `sdk.update(dt)` and accounts for stalls.
- Measure cold and warm app starts in Defold.
- Measure proxy screen loads with `sdk.load_proxy` and `sdk.on_message`.
- Report the duration of single-frame hangs in Defold.
- Group Defold frame statistics by screen in one-minute windows.
- Measure Defold HTTP calls through `sdk.http_request`.
- Group calls with `dp.endpoint_name` and customise names with `network_name`.
- Set `hang_threshold_ms` to adjust hang detection (default 500, minimum 250).
- Drop call samples with a non-numeric status.
- Never send negative custom timings.
- `wrap` rethrows Lua interrupts without reporting them.

## 0.1.0 (2026-12-21)

- The first release supports LuaJIT 2.1 and Lua 5.5. The pure Lua client
  provides frame-driven delivery, offline storage, retries, identity,
  consent, event lifetimes and manual error capture.
- The SDK meets duckpanel contract 1.2. Omitting the endpoint selects
  the hosted service exposed as `DEFAULT_ENDPOINT`. An invalid explicit
  endpoint triggers a warning and leaves the client uninitialised.
  The [conformance report](docs/conformance/contract-1.2.txt) lists
  platform-specific skips.
- The Defold integration provides gzip delivery, save-folder storage,
  HTML5 snapshots, device properties and lifecycle flushes. It supports
  opt-in Lua error capture and reporting of native crashes from the
  previous run.
