# Contributing to LocalWire

Thanks for helping. LocalWire stays small on purpose: one job (talk to ESPHome devices over
the local `web_server` API), no dependencies, no UI.

## Before you start

- Open an issue first for anything bigger than a bug fix, so we can agree on the shape.
- Bug reports help most with the ESPHome version, the entity's domain, and the raw JSON or
  `/events` lines the device sent (remove passwords and anything personal).

## Working on it

```bash
swift build
swift test
swift run localwire-cli events http://your-device.local   # watch a real device
```

- Swift 6 with strict concurrency; keep everything `Sendable`.
- Keep files small and focused (one type per file, roughly under 150 lines).
- Every public type and function gets a `///` comment that says what it's for.
- Tests use Swift Testing. Add a fixture in `Tests/LocalWireTests/Fixtures` for any new wire
  format, and say in `Fixtures/README.md` where it came from.
- If you change the public API, update the README and `ReadmeExamples.swift`.

## No copied code

LocalWire is its own implementation of ESPHome's public HTTP API. Please don't
paste code from ESPHome, device firmware or other GPL projects, or copy documentation text.
Describe behavior in your own words and link to the source.

## License

By contributing you agree your work is released under the MIT license in [LICENSE](LICENSE).
Each source file starts with an `SPDX-License-Identifier: MIT` line; keep it on new files.
