# LocalWire

A small Swift package that talks to ESPHome devices over their local web API
(the `web_server` component): read entity state, send commands, follow the live
`/events` stream, and find devices on the network. No UI, no dependencies.

> LocalWire is an independent project. It isn't affiliated with or endorsed by ESPHome,
> the Open Home Foundation or any device maker. "ESPHome" is used here only to say which
> devices it works with.

> **Status: early (0.2). Not tried on a real device yet.** Tested only with hand-built fixtures,
> a small test server and a simulated device. Reports from real devices are very welcome.

> **Safety: don't use 0.1.0 with doors, gates or locks; update to 0.2.0.** 0.1.0 could move the
> wrong door or show an open door as closed. It also sent your password in readable form without being
> asked. 0.2.0 fixes these problems, but it has never been tried on a real device either. Don't rely on
> it as the only sign that a door is closed.

## What it does

- **REST**: `GET /<domain>/<Name>` and `POST /<domain>/<Name>/<action>` with helpers for
  covers (open, close, stop, toggle, set position), lights, switches, fans, buttons, locks,
  selects and numbers. Signs in with a username and password if the device asks
  (`type: basic` or `type: digest`).
- **Live events**: `/events` (Server-Sent Events) with reconnect and exponential backoff,
  a 30 s idle watchdog, and typed `state` / `ping` / `log` events. It stops with
  `.unauthorized` if the device refuses access.
- **Both entity-ID formats**: ESPHome moved from `cover-garage_door` / `/cover/garage_door`
  to `cover/Garage Door` / `/cover/Garage%20Door` during 2026. `EntityStore` finds an entity
  by either, and understands sub-devices (`cover/Bay 2/Door`). For a device before ESPHome
  2026.1.3, create the client with `usesLegacyPaths: true`.
- **Discovery**: Bonjour browse for `_esphomelib._tcp`, with the TXT record
  (friendly name, project name and version, ESPHome version, MAC). Finds devices whose
  firmware has ESPHome's native API (`api:`); for one with only `web_server`, use its address.

## Install

Swift Package Manager, in `Package.swift`:

```swift
.package(url: "https://github.com/Trueheadingdev/LocalWire.git", .upToNextMinor(from: "0.2.0")),
// target dependency:
.product(name: "LocalWire", package: "LocalWire"),
```

Or in Xcode: File › Add Package Dependencies…, then the same URL.

## Requirements

Swift 6, iOS 17 / macOS 14 / watchOS 10 or later.

The device needs `web_server:` in its ESPHome config.

iOS apps need these in Info.plist:

- `NSLocalNetworkUsageDescription`: a sentence saying why the app uses the local network.
- `NSBonjourServices`: an array with one item, `_esphomelib._tcp` (only for discovery).
- `NSAppTransportSecurity`: a dictionary with `NSAllowsLocalNetworking` set to `YES`
  (the device speaks plain HTTP).

Sandboxed Mac apps need the "Outgoing Connections (Client)" capability
(`com.apple.security.network.client`).

On Apple Watch, use a known address: Apple limits Bonjour browsing on real watches, so
discovery isn't expected to work there.

## Examples

Open a garage door and follow it live:

```swift
import Foundation
import LocalWire

let client = ESPHomeClient(baseURL: URL(string: "http://garage.local")!)
let door = EntityID(domain: "cover", name: "Garage Door")

try await client.openCover(door)

var store = EntityStore()
var hasMoved = false
for await update in client.events() {
    if case .event(let event) = update {
        store.apply(event)
    } else {
        store = EntityStore()   // new, lost or refused connection: forget what was last seen
    }
    let cover = store[door].flatMap { CoverState($0) }
    let position = cover?.position.map { "\($0)" } ?? "unknown"
    print(cover?.operation?.rawValue ?? "unknown", position)   // OPENING 0.31 …
    if cover?.isMoving == true { hasMoved = true }
    if hasMoved, cover?.operation == .idle { break }   // it can still say idle just after the command
}
```

More in [`Tests/LocalWireTests/ReadmeExamples.swift`](Tests/LocalWireTests/ReadmeExamples.swift):
reading one entity, a light with brightness and a password, discovery, and telling an unknown
entity (HTTP 404) apart from a network problem. They're compiled with the tests, so they stay
in step with the API.

Command line, for poking at a device:

```bash
git clone https://github.com/Trueheadingdev/LocalWire.git
cd LocalWire
swift run localwire-cli discover
swift run localwire-cli events http://garage.local
swift run localwire-cli post http://garage.local "cover/Garage Door" open
```

If the device has a password, set `LOCALWIRE_USER` and `LOCALWIRE_PASSWORD` first.
With `LOCALWIRE_DIGEST_ONLY=1` it's never sent in readable form.

## Safety: moving the right door

- The client sends a command only to the path of the entity you name. It never tries another path
  after a 404, because different names can share one legacy slug: "Gate +" and "Gate %" are both
  `gate__`. For the same reason `EntityID("cover-gate__")` isn't equal to either name.
- Firmware before 2026.7 also accepts slugs. There, a command for a name that is itself a slug
  (`door`) may reach "Door" if `door` doesn't exist. Avoid such pairs of names.
- Use sub-devices only with ESPHome 2026.1.3 or later. Older versions may not say which
  sub-device an update is about.
- Names with a "/" are refused for reading and commands, because the path could be read as a
  sub-device. Their state still arrives through `/events`. An ID such as `cover/Bay 2/Door` always
  means the "Door" of sub-device "Bay 2".
- The client can't know that the device at an address is still the one you chose. A router can
  give an IP address to another device. Prefer the `.local` name, and check the device's title.
- After `.disconnected`, show the state as unknown, not as the last one seen. A door can still show
  its last state for up to 30 seconds after the device loses power.
- `CoverState.isClosed` is `nil` if the device's answer is unclear. Show that as unknown, never as
  closed. If `isAssumed` is `true`, the device itself is only guessing.
- A command that succeeds was accepted by the device; the door may not have moved. After a timeout
  it may still have run, so check the state before repeating it, above all with `toggle`.
- `type: basic` sends the password readable on your network. With `type: digest` on the device,
  also pass `digestOnly: true`, so nothing at its address can ask for the readable form.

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
