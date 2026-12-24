# LocalWire

A small Swift package that talks to ESPHome devices over their local web API
(the `web_server` component): read entity state, send commands, follow the live
`/events` stream, and find devices on the network. No UI, no dependencies.

> LocalWire is an independent project. It isn't affiliated with or endorsed by ESPHome,
> the Open Home Foundation or any device maker. "ESPHome" is used here only to say which
> devices it works with.

> **Status: early (0.1). Not tried on a real device yet.** Tested only with hand-built fixtures
> and a simulated device. Reports from real devices are very welcome.

> **Safety: don't control doors, gates or locks with 0.1.0.** On devices with sub-devices, a command could reach the wrong door, and the state shown could be out of date. It also sends your password in readable form, even to devices set up for digest sign-in. Fixes are coming in 0.2.0.

## What it does

- **REST**: `GET /<domain>/<Name>` and `POST /<domain>/<Name>/<action>` with helpers for
  covers (open, close, stop, toggle, set position), lights, switches, fans, buttons, locks,
  selects and numbers. Optional HTTP basic auth.
- **Live events**: `/events` (Server-Sent Events) with reconnect and exponential backoff,
  a 30 s idle watchdog, and typed `state` / `ping` / `log` events.
- **Both entity-ID formats**: ESPHome moved from `cover-garage_door` / `/cover/garage_door`
  to `cover/Garage Door` / `/cover/Garage%20Door` during 2026. `EntityID` treats both as the
  same entity, prefers `name_id` when present, and the client falls back to the legacy path
  on a 404 (and remembers it) for older firmware.
- **Discovery**: Bonjour browse for `_esphomelib._tcp`, with the TXT record
  (friendly name, project name and version, ESPHome version, MAC).

## Install

Swift Package Manager, in `Package.swift`:

```swift
.package(url: "https://github.com/Trueheadingdev/LocalWire.git", from: "0.1.0"),
// target dependency:
.product(name: "LocalWire", package: "LocalWire"),
```

Or in Xcode: File › Add Package Dependencies…, then the same URL.

## Requirements

Swift 6, iOS 17 / macOS 14 / watchOS 10 or later.
iOS apps need `NSLocalNetworkUsageDescription`, `NSBonjourServices` = `_esphomelib._tcp`,
and `NSAppTransportSecurity` → `NSAllowsLocalNetworking` (the device speaks plain HTTP).

## Examples

Open a garage door and follow it live:

```swift
import LocalWire

let client = ESPHomeClient(baseURL: URL(string: "http://garage.local")!)
let door = EntityID(domain: "cover", name: "Garage Door")

try await client.openCover(door)

var store = EntityStore()
for await update in client.events() {
    guard case .event(let event) = update, let entity = store.apply(event) else { continue }
    if entity.id == door, let cover = CoverState(entity) {
        print(cover.operation ?? .idle, cover.position ?? 0)   // OPENING 0.31 …
    }
}
```

More in [`Tests/LocalWireTests/ReadmeExamples.swift`](Tests/LocalWireTests/ReadmeExamples.swift):
reading one entity, a light with brightness and basic auth, discovery, and telling an unknown
entity (HTTP 404) apart from a network problem. They're compiled with the tests, so they stay
in step with the API.

Command line, for poking at a device:

```bash
swift run localwire-cli discover
swift run localwire-cli events http://garage.local
swift run localwire-cli post http://garage.local "cover/Garage Door" open
```

## Notes on ESPHome behavior the package relies on

- A cover's `state` is `CLOSED` only when fully closed; it reads `OPEN` while closing.
  `position` (0–1) is present when the cover supports it, and `value` carries the same number.
- Legacy slugs keep hyphens: `Pre-close Warning` → `pre-close_warning`. Konnected's guide shows
  `pre_close_warning`; this package follows ESPHome's own code.
- The first event burst after connecting includes `domain`, `name` and other detail fields;
  later events are partial. `EntityStore` merges them.
- `set?position=` on a cover without position support answers HTTP 409.

## Tests

```bash
swift test
```

Fixtures in `Tests/LocalWireTests/Fixtures` are made up for three firmware eras (before 2026.1.3,
2026.1.3–2026.7, 2026.8 on), not hardware captures. Their README says what they're based on.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT, see [LICENSE](LICENSE).

**This is not a clean-room implementation.** While writing it, the author read parts of
ESPHome's public source, including GPLv3 C++ files, to learn how the HTTP API behaves.
The Swift code was written separately, and was then compared with that source for similarities.

Public references for the API: [ESPHome's web API page](https://esphome.io/web-api/),
[Konnected's migration guide](https://github.com/konnected-io/konnected-esphome/blob/master/openapi/migration-guide.md)
for the two ID formats, and the MIT-licensed
[aioesphomeapi](https://github.com/esphome/aioesphomeapi) for the slug rule and discovery.
A few details, such as the 409 answer, are only in ESPHome's source.
