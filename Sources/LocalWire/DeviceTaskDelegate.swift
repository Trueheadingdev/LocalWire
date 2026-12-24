// SPDX-License-Identifier: MIT
// Copyright (c) 2026 TrueHeading Digital. See LICENSE.

import Foundation
import os

/// Rules for one request: signs in when the device asks, and never follows a redirect.
///
/// The password is only used after a challenge from the device's own address. A device with
/// `type: digest` never gets it in readable form. But whatever answers at that address chooses
/// the type, so an impostor could ask for `basic` and read it, unless `digestOnly` is set.
/// If both types are offered, digest is used.
final class DeviceTaskDelegate: NSObject, URLSessionTaskDelegate {
    private let baseURL: URL
    private let username: String?
    private let password: String?
    private let digestOnly: Bool
    /// How often this request has answered with the password. Not the challenge's own count: that
    /// one includes failures elsewhere, such as at a proxy.
    private let tries = OSAllocatedUnfairLock(initialState: 0)
    private let refused = OSAllocatedUnfairLock<Int?>(initialState: nil)

    /// The device's status (401) if the request was cancelled because it can't sign in.
    var refusedStatus: Int? { refused.withLock { $0 } }

    init(baseURL: URL, username: String?, password: String?, digestOnly: Bool = false) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.digestOnly = digestOnly
    }

    /// The same rules for a new request.
    func forNewRequest() -> DeviceTaskDelegate {
        DeviceTaskDelegate(baseURL: baseURL, username: username, password: password, digestOnly: digestOnly)
    }

    /// The credential to answer with, or `nil` not to sign in.
    /// - Parameter offered: the device's `WWW-Authenticate` header.
    func credential(for space: URLProtectionSpace, offered: String = "", tries: Int) -> URLCredential? {
        let methods = digestOnly || DeviceTaskDelegate.offersDigest(offered) ? [NSURLAuthenticationMethodHTTPDigest]
            : [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest]
        let port = baseURL.port ?? (baseURL.scheme?.lowercased() == "https" ? 443 : 80)
        guard let username, let password,
              // A second challenge means the password was wrong, unless the device says that only
              // its one-time code (nonce) was too old.
              tries == 0 || (tries == 1 && DeviceTaskDelegate.isStale(offered)),
              methods.contains(space.authenticationMethod),
              !space.isProxy(),
              space.host.lowercased() == baseURL.host()?.lowercased(),
              space.port == port else { return nil }
        return URLCredential(user: username, password: password, persistence: .none)
    }

    private static func offersDigest(_ header: String) -> Bool {
        header.range(of: #"(^|,)\s*digest\s"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isStale(_ header: String) -> Bool {
        header.range(of: #"\bstale\s*=\s*"?true\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let response = challenge.failureResponse as? HTTPURLResponse
        let offered = response?.value(forHTTPHeaderField: "WWW-Authenticate") ?? ""
        let tried = tries.withLock { $0 }
        if let answer = credential(for: space, offered: offered, tries: tried) {
            tries.withLock { $0 += 1 }
            completionHandler(.useCredential, answer)
        } else if space.isProxy() || [NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodClientCertificate]
                    .contains(space.authenticationMethod) {
            completionHandler(.performDefaultHandling, nil)   // the system's proxy and https settings
        } else if tried == 0, username != nil, password != nil, DeviceTaskDelegate.offersDigest(offered),
                  space.authenticationMethod != NSURLAuthenticationMethodHTTPDigest {
            completionHandler(.rejectProtectionSpace, nil)   // digest comes next
        } else {
            // No password, a wrong one, or no type we accept. Any answer that lets the request go on
            // makes the system send it once more without a password, so cancel it and keep the
            // device's status. The default handling could use a password from the URL.
            refused.withLock { $0 = response?.statusCode ?? 401 }
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// A device never redirects. Following one could turn a command into a harmless-looking
    /// GET that "succeeds", so the redirect itself is reported as an HTTP error.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
