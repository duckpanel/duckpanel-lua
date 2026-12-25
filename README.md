# Duckpanel Lua SDK

Meets duckpanel contract 1.3. See the [conformance report](docs/conformance/contract-1.3.txt) for platform limitations.

## Quick start

Install it from LuaRocks.

```sh
luarocks install duckpanel
```

For Defold, add the release ZIP URL under **Project → Dependencies** in
`game.project` and choose **Project → Fetch Libraries**:

```
https://github.com/duckpanel/duckpanel-lua/archive/refs/tags/v0.1.0.zip
```

Defold supplies the host services, so you can initialise with just your project key.

```lua
local sdk = require("duckpanel_defold")
local client = sdk.init("YOUR_PROJECT_KEY")
```

Both clients use `duckpanel.DEFAULT_ENDPOINT` (`https://ingest.duckpanel.io`)
when you omit `endpoint`. See [Defold](#defold) for TLS and frame updates.

### Connect a Lua host

The core has no external dependencies and runs on LuaJIT 2.1 and Lua 5.5.
Your host supplies an existing writable directory (`save_dir`) and an
asynchronous HTTP POST function (`post_async`) that
calls its callback once with the numeric HTTP status or nil on network
failure. Keep network work off the frame loop.

```lua
local dp = require("duckpanel")

local function start(key)
    return dp.init(key, {
        clock = {
            now_ms = function() return os.time() * 1000 end,
            monotonic_ms = host_monotonic_ms, -- optional function supplied by the host
        },
        transport = {
            send = function(url, headers, body, on_done)
                post_async(url, headers, body, on_done)
            end,
        },
        storage = dp.io_storage(save_dir),
        random = random_bytes and { bytes = random_bytes },
        ttl = { months = 1 },
    })
end

local client = start(project_key)

-- Call this every frame, even when no events are being recorded.
local function on_frame()
    client:update()
end
```

- **Clock** returns Unix time in milliseconds. The example has one-second
  resolution. Use a finer wall clock for timely retries and snapshots.
- **Transport** receives the complete URL, headers and encoded JSON body.
  The SDK handles batching and retries.
- **Storage** keeps consent, identity and unsent events across launches.
  Keep the directory stable. File names use the SHA-256 hex digest of the
  project key with a `.json` snapshot and a journal. A custom store supplies
  `read(name)` returning a string or nil, atomic `write(name, data)` and
  `append(name, data)` returning booleans, and `remove(name)`.
- **Random** is optional. Supply a function such as
  `function(n) return rng:read(n) end` that returns exactly n random bytes.
  Omitting it uses the shared `math.random` generator and seeds it once.

After a successful `dp.init`, reuse the client. Repeated calls warn and return the first client.
Use `dp.new(key, options)` for independent clients. Set `app_version` to
your application's version if known. Otherwise the SDK omits it.

## Self-hosting

Set `endpoint` in the options passed to `dp.init` or `sdk.init`. For example,
add this field alongside `clock` in the Lua example.

```lua
endpoint = "https://x.example/duckpanel/",
```

The SDK removes trailing slashes and keeps the path prefix, so batches go to
`https://x.example/duckpanel/v1/batch`.

The SDK never reads environment variables implicitly. To require a configured
endpoint, have the host read it and pass it in the same options table.

```lua
endpoint = assert(os.getenv("DUCKPANEL_ENDPOINT"), "DUCKPANEL_ENDPOINT is required"),
```

An invalid explicit endpoint leaves the client uninitialised. It sends nothing
and never falls back to the hosted default. You can call `init` again with a
valid endpoint. The warning reads

```text
duckpanel: invalid endpoint; expected an http(s) base URL without query or fragment
```

## Track and identify

The first event with a session ID queued in each session carries `$session_start: true`.
`track` and `register` drop `$session_start`, `$groups`, `$referrer_host`, `$utm_source`,
`$utm_medium`, `$utm_campaign`, `$utm_term` and `$utm_content` with a warning for each.

Set `release` and `update_id` at init to include them on every event.
Neither plain Lua nor Defold exposes a build number, so there is no default
release. A non-production `environment` goes on every event. Errors default
to `production`.

```lua
client:track("level_started", { level = 3 })
client:identify(user_id) -- after sign-in
client:set_user_properties({ tier = "premium" })
client:reset() -- on sign-out
```

## Groups

Use `dp.group` to associate events with up to five accounts, one per type.

```lua
dp.group("company", "acme", { plan = "pro" })
dp.group("team", "t1")
dp.track("joined")
dp.group("team", nil) -- forget the team
```

Types use 1–40 lowercase ASCII letters, digits or underscores. IDs contain
1–255 Unicode characters. Supplying a properties object also sends a
`$group_set` event. Events include remembered accounts in `$groups`, except
for performance events. With storage, accounts survive restarts. A recovered
Defold crash carries the accounts saved by the crashed run.

`reset` clears all accounts. `opt_out` keeps them and the SDK ignores
`group` calls while opted out.

## Custom timings

Supply a function in `clock.monotonic_ms` that returns elapsed milliseconds
from a fixed origin and never goes backwards. Without it, the first `time`
call warns and timings are disabled. Defold supplies this clock automatically.

```lua
client:time("load_level")
load_level(3)
client:time_end("load_level", { level = 3 })
```

`time_end` records a `$timing` event with the duration rounded to the nearest
millisecond. Starting the same name again restarts the timer.

## Screens

Call `client:screen("Inventory")` when the view changes. Tracked events,
identity and profile updates, and error reports include the current
`$screen_name` when queued. For routes, `dp.route_name` strips queries and
fragments and replaces ID-like segments with `*`.

```lua
client:screen(dp.route_name("/orders/8841?tab=items")) -- /orders/*
```

## Performance options

Plain Lua measures custom timings only. The Defold package feeds the
performance recorders. At initialisation, the
`performance` table accepts `app_start`, `screen_load`, `web_vitals`, `hangs`,
`frames` and `network`. Set a switch to `false` to disable it.
`performance_sample_rate` ranges from 0 to 1 (default 1) and applies to
screen loads, frames and network calls. Custom timings are always unsampled.

Set `hang_threshold_ms` at initialisation to choose the shortest frame that
counts as a hang (default 500 ms, minimum 250 ms).

`dp.endpoint_name(url)` returns the lower-case host and normalised route,
keeping non-default ports and dropping credentials, query and fragment.
It returns `nil` for a URL without a scheme or host. To customise grouping,
pass a `network_name(url, method, name)` function at initialisation. Return
the default `name`, a replacement string or `nil` to skip the call.

## Consent

```lua
client:opt_out()
local disabled = client:has_opted_out()
client:opt_in() -- when the user opts back in
```

Set `opt_out_by_default = true` at initialization to start with tracking
disabled until the user opts in.

## Lifetime

The shorter of the initialization and event lifetimes wins. Use whole
months, weeks or days totaling 1 to 3650 days. Months follow the UTC calendar.

```lua
client:track("preview", { level = 3 }, { ttl = { days = 2 } })
```

## Errors and shutdown

Capture failures manually. Include only context you intend to send.

Unlike 0.1.0, the SDK shortens absolute script paths in stack frames and
anonymous function names to `/` followed by the file name. It does the same
for `file:` URLs, paths the runtime cut to `...tail` and local paths with
a `..` segment.

The SDK sends the error message as written, cutting it to 8 KiB at a UTF-8
character boundary. If the runtime puts a `path:line: ` location at the
very start, the SDK shortens the path as it does in stack frames. It uses
`?` if there is no file name. Other relative locations such as Defold’s
`main/main.script:5: ` and the rest of the message stay unchanged.

To remove secrets or personal data, set `before_send` in the options passed
at initialisation. It receives only the report’s own properties, such as
`$error_message`, `$frames`, `$context` and `$trail`, after the SDK shortens
paths and applies limits. The SDK adds super and automatic properties later.

Edit and return the table, or return `nil` or `false` to drop the report.
If the hook raises an error, the SDK drops the report and logs a warning.
The SDK reapplies the limits to the returned table.

```lua
local dp = require("duckpanel")
local client = dp.init("YOUR_PROJECT_KEY", {
    clock = { now_ms = function() return os.time() * 1000 end },
    before_send = function(report)
        report["$error_message"] = report["$error_message"]:gsub("token=%S+", "token=[redacted]")
        return report
    end,
})
```

```lua
local ok, err = pcall(load_level, 3)
if not ok then
    client:capture_error(err, { level = 3 })
end
```

### `dp.wrap`

After `dp.init`, use `dp.wrap(fn)` to return a function that reports uncaught
errors and rethrows them. It rethrows Lua interrupts without reporting them
when the error is `interrupted!` or ends in `:<line number>: interrupted!`.

### Shutdown

Call `client:flush(on_done)` before shutdown and keep running updates and
HTTP callbacks until the attempt completes. Then call `client:close()`.
Failed attempts can leave work in storage for the next launch.

## Defold

**TLS certificates.** By default, Defold's `http.request` does not verify TLS
certificates. For strict checking, set `network.ssl_certificates` in
`game.project` to a PEM bundle containing your endpoint's CA certificate.
Use a hostname for the endpoint. Defold 1.9.8's TLS library checks the
certificate's common name and ignores IP address subject alternative names.

Attach a script to a game object in the bootstrap collection. Replace the
placeholder with your project key. Initialize once and
call `update` every frame, even when the game records no events.

```lua
local sdk = require("duckpanel_defold")

function init(self)
    self.client = sdk.init("YOUR_PROJECT_KEY", {
        capture_errors = true,
    })
    self.client:track("game_started")
end

function update(self, dt)
    sdk.update(dt)
end

function final(self)
    sdk.final()
end
```

The returned client supports the core methods and consent options above.
Defold supplies the clock, transport and storage. Requests use `http.request`
with gzip when `zlib` is available. Otherwise the SDK warns once and sends
plain JSON.

- **Device properties.** Events include the mapped platform and OS, OS
  version, language and territory as a locale, and window size when available.
  Set `app_version` to override `project.version`. An empty version omits
  `$app_version`.
- **Lifecycle.** Focus loss, iconification and `final()` save state and
  start a non-blocking flush. Pass your game's callback as
  `window_listener(self, event, data)` in the options to keep receiving
  window events after the SDK installs its listener.
- **Lua errors.** Set `capture_errors = true` to install a
  `sys.set_error_handler` callback. It reports uncaught Lua errors with
  traceback frames, `$handled = false` and `$fatal = false`. Defold has no
  getter for an existing handler. Pass it as `previous_error_handler` so
  the SDK calls it with `source, message, trace` after capture.
- **Native crashes.** On the next launch, the SDK reads Defold’s crash
  record if the `crash` module is available. Unless the player has opted
  out, it sends one fatal `$error` with `$mechanism` set to `"signal"`.
  This works independently of `capture_errors`. The `before_send` hook sees
  both Lua error reports and the native crash report from the previous run.

  The report includes the signal and the native addresses on the crashing
  thread’s stack. It lists only the modules containing those addresses,
  each with its name and load address. On macOS and Linux, the SDK adds
  function names when the system writes them into the record’s text.
  It leaves out the crash handler’s own frames when it can identify them.
  If it cannot read the stack as native frames, it warns once and sends
  the available signal, backtrace and extra data as before.

  The report describes the run that crashed: crash user fields 26 to 31 hold
  its last known time, environment, release, app version, session ID and
  screen, in that order. The SDK saves the time at startup and refreshes it
  on the first update after at least 500 ms have passed since the last
  write. If the time is missing or invalid, the SDK uses the time it builds
  the report. A missing environment is omitted. A field holds at most 255
  bytes; a longer value is not saved, and the report leaves it out rather
  than using the new run's. The report’s `$trail` is empty, because the
  breadcrumbs of the crashed run are not saved. **Do not use user fields 26
  to 31** in your game.

  Defold records no debug ID, so reports are grouped by module and address
  offset and are not symbolicated.

  Reading the record on a real Defold engine remains unverified. The
  headless engine has no `crash` module. Tests use stand-ins that match
  Defold 1.9.8’s crash API. The conformance suite uses a stand-in engine.
- **Storage.** Native builds use files in the Defold save folder. On HTML5,
  `io` writes do not persist. The SDK uses `sys.save` and `sys.load` tables
  and writes a full snapshot for each event in place of a journal append.

### Performance

Call `sdk.update(dt)` every frame. If `dt` is missing or invalid, the SDK
warns once and adds nothing to its clock. If this happens on the first
frame, the next valid frame still counts as the first frame.

The clock adds up Defold’s `dt` values, with one-frame resolution. Defold
caps `dt` at `engine.max_time_step` (0.5 seconds by default). On a frame
that hits the cap, or on the first frame, the SDK uses
the wall time since the previous frame or initialisation if it exceeds
`dt` and is at most 60 seconds. Longer gaps count as `dt`. A backwards
wall-clock change never moves the SDK clock back. Without LuaSocket, the
SDK warns once and uses only `dt`. The first frame after focus returns or
the window is restored counts only `dt` and contributes no frame sample or hang.

- **App start.** Cold start runs from `sdk.init` to the first drawn frame.
  Engine boot before Lua runs is invisible. Every return to focus is treated
  as a resume; only a return after iconification is a warm start. Warm start
  runs from that return to the first drawn frame.
- **Frames and hangs.** The SDK groups `$frame_stats` by screen in one-minute
  windows. A single frame lasting at least `hang_threshold_ms` counts as a
  hang. The SDK reports the duration only. No second Lua thread can read
  the main stack for a hang error. A freeze that never ends goes undetected.
- **Network.** `sdk.http_request(...)` takes the same arguments as
  `http.request`. Only calls through the wrapper are measured. The SDK
  excludes its own requests and records no query, headers or body.
- **Screen loads.** Only `sdk.load_proxy(proxy_url, name)` measures a proxy
  load. It posts `async_load` and sets the screen. Calling `screen()` alone
  sends no `$screen_load`. Forward messages from the loading script as shown
  below. The game still posts `init` and `enable`.

```lua
function show_inventory(self)
    sdk.load_proxy(msg.url("#inventory"), "Inventory")
end

function on_message(self, message_id, message, sender)
    sdk.on_message(message_id, message, sender)
    if message_id == hash("proxy_loaded") then
        msg.post(sender, "init")
        msg.post(sender, "enable")
    end
end
```

### [Declared platform limits](docs/conformance/defold-limits.txt)

- **C-PLAT-9 (HTML5 beacon) is skipped.** Defold exposes no `pagehide` or
  `visibilitychange` hooks or beacon API to Lua. Lifecycle flushes rely on
  focus loss, iconification and `final()`.
- **C-PLAT-13 (development detection) is skipped.** Defold exposes no editor
  or development signal to Lua. Error reports default to `production` unless
  you set `environment` explicitly in `sdk.init`.

### Headless test coverage

The headless engine lacks `http.request` and `crash`. The harness tests
transport over plain local HTTP using a test-only LuaSocket shim. Native
`http.request` and HTTPS remain unverified in headless tests.

Tests exercise the crash reader with stand-ins for Defold 1.9.8’s crash
API. The conformance suite runs against a stand-in engine. Reading a
crash record on a real Defold engine remains unverified.
