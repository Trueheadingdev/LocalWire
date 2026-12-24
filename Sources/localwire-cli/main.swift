// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import LocalWire
import Foundation

// Tiny command-line companion for trying the package against a device or a mock.
//
//   swift run localwire-cli discover
//   swift run localwire-cli events http://garage.local
//   swift run localwire-cli get    http://garage.local "cover/Garage Door"
//   swift run localwire-cli post   http://garage.local "cover/Garage Door" open
//
// If the device has a password, put it in LOCALWIRE_USER and LOCALWIRE_PASSWORD.
// LOCALWIRE_DIGEST_ONLY=1 never sends it in readable form.

setvbuf(stdout, nil, _IOLBF, 0)  // line-buffer so piping to a file shows events live
let args = CommandLine.arguments.dropFirst()

func usage() -> Never {
    print("""
    usage: localwire-cli discover
           localwire-cli events <base-url>
           localwire-cli get <base-url> "<domain>/<Name>"
           localwire-cli post <base-url> "<domain>/<Name>" <action> [key=value ...]

    Device with a password: set LOCALWIRE_USER and LOCALWIRE_PASSWORD first.
    LOCALWIRE_DIGEST_ONLY=1 never sends the password in readable form.
    """)
    exit(2)
}

func makeClient(_ url: URL) -> ESPHomeClient {
    let env = ProcessInfo.processInfo.environment
    return ESPHomeClient(baseURL: url, username: env["LOCALWIRE_USER"], password: env["LOCALWIRE_PASSWORD"],
                         digestOnly: env["LOCALWIRE_DIGEST_ONLY"] == "1")
}

guard let command = args.first else { usage() }

switch command {
case "discover":
    print("Browsing for ESPHome devices (Ctrl-C to stop)…")
    for await devices in ESPHomeDiscovery().devices(onProblem: { print("Can't browse: \($0.localizedDescription)") }) {
        print("—")
        for d in devices {
            print("\(d.displayName)  \(d.host)  project=\(d.projectName ?? "-")  esphome=\(d.esphomeVersion ?? "-")")
        }
    }
case "events":
    guard args.count >= 2, let url = URL(string: Array(args)[1]) else { usage() }
    let client = makeClient(url)
    var store = EntityStore()
    for await update in client.events() {
        switch update {
        case .connected:
            store = EntityStore()
            print("connected")
        case .disconnected(let reason, let retry): print("disconnected: \(reason); retry in \(retry.map { "\($0)" } ?? "never")")
        case .unauthorized(let status):
            print("error: the device refused access (HTTP \(status)); check LOCALWIRE_USER and LOCALWIRE_PASSWORD")
            exit(1)
        case .event(let e):
            switch e {
            case .state:
                if let s = store.apply(e) {
                    var line = "\(s.id): \(s.state ?? "-")"
                    if let cover = CoverState(s) {
                        line += "  op=\(cover.operation?.rawValue ?? "-") pos=\(cover.position.map { String(format: "%.2f", $0) } ?? "-")"
                    }
                    print(line)
                }
            case .ping(let info): print("ping uptime=\(info.uptime.map { "\($0)" } ?? "-") \(info.title ?? "")")
            case .log(let line): print("log: \(line)")
            case .other(let m): print("[\(m.event)] \(m.data)")
            }
        }
    }
case "get", "post":
    let a = Array(args)
    guard a.count >= 3, let url = URL(string: a[1]), let id = EntityID(a[2]) else { usage() }
    let client = makeClient(url)
    do {
        if command == "get" {
            let s = try await client.state(of: id, detail: true)
            print(s.fields)
        } else {
            guard a.count >= 4 else { usage() }
            let query = a.dropFirst(4).map { pair -> URLQueryItem in
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { usage() }   // don't send half a command
                return URLQueryItem(name: kv[0], value: kv[1])
            }
            try await client.perform(a[3], on: id, query: query)
            print("ok")
        }
    } catch {
        print("error: \(error)")
        exit(1)
    }
default:
    usage()
}
