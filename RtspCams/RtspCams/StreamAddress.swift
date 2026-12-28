// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import Foundation
import CoreGraphics

enum StreamAddress {
    static let defaultRTSPPort = 554
    static let defaultRTSPSPort = 322 // RFC 7826

    static func isSecure(_ url: URL) -> Bool { url.scheme?.lowercased() == "rtsps" }

    // The camera port: the address's own, else 554 for rtsp:// and 322 for rtsps://.
    // Nil for other schemes.
    static func port(of url: URL) -> Int? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["rtsp", "rtsps"].contains(scheme) else { return nil }
        return parts.port ?? (scheme == "rtsps" ? defaultRTSPSPort : defaultRTSPPort)
    }

    // The host is on this network: private, loopback or link-local addresses,
    // and .local or single-label names. Anything else may cross the internet.
    static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty else { return false }
        if let v4 = ipv4(host) {
            return v4.0 == 10 || v4.0 == 127 || (v4.0 == 172 && (16...31).contains(v4.1)) ||
                (v4.0 == 192 && v4.1 == 168) || (v4.0 == 169 && v4.1 == 254)
        }
        if host.contains(":") { return host == "::1" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") }
        return host.hasSuffix(".local") || !host.contains(".")
    }

    // A numeric IPv4 or IPv6 host (no name lookup needed).
    static func isIPLiteral(_ host: String) -> Bool {
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return ipv4(bare) != nil || (bare.contains(":") && bare.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." || $0 == "%" || $0.isLetter })
    }

    private static func ipv4(_ host: String) -> (Int, Int, Int, Int)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ ($0 ?? -1) >= 0 && ($0 ?? 256) <= 255 }),
              !host.split(separator: ".").contains(where: { $0.isEmpty || !$0.allSatisfy(\.isNumber) }) else { return nil }
        return (parts[0]!, parts[1]!, parts[2]!, parts[3]!)
    }

    // No persistence or logging. Credentials remain in the supplied URL in memory.
    static func parse(_ input: String) -> URL? {
        guard let components = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["rtsp", "rtsps"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return components.url
    }

    // Sets userinfo with every reserved character encoded. URLComponents.user
    // leaves ":" unencoded, which would split such a username at the colon.
    static func setCredentials(_ parts: inout URLComponents, user: String?, password: String?) {
        var userAllowed = CharacterSet.urlUserAllowed
        userAllowed.remove(":")
        parts.percentEncodedUser = user?.addingPercentEncoding(withAllowedCharacters: userAllowed)
        parts.percentEncodedPassword = password?.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed)
    }

    static let invalidAddress = "Enter a valid rtsp:// or rtsps:// address."

    // The plain RTSP address VLC uses for an RTSPS camera: the local end of an
    // RTSPSTunnel, with the same credentials, path and query.
    static func tunneled(_ url: URL, port: UInt16) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "rtsp"
        parts.host = "127.0.0.1"
        parts.port = Int(port)
        return parts.url
    }

    // A pasted rtsp://user:password@host/… address: the address without
    // credentials plus the decoded username/password, so they can move into
    // the dedicated (masked) fields. Nil when there is no userinfo.
    static func extractCredentials(_ input: String) -> (address: String, user: String?, password: String?)? {
        guard var parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.user != nil || parts.password != nil else { return nil }
        let user = parts.user.flatMap { $0.isEmpty ? nil : $0 }
        let password = parts.password
        parts.user = nil; parts.password = nil
        guard let address = parts.string else { return nil }
        return (address, user, password)
    }

    // Camera address embedded in saved captures: scheme, host and
    // port only. Paths, queries, usernames and passwords are never included.
    static func shareable(_ url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["rtsp", "rtsps"].contains(scheme),
              let host = parts.percentEncodedHost, !host.isEmpty else { return nil }
        var shared = URLComponents()
        shared.scheme = scheme
        shared.percentEncodedHost = host
        shared.port = port(of: url)
        return shared.string
    }

    // Splits a credential-free address into what may be stored as plain
    // metadata (scheme, host, port) and the path/query, which can carry
    // access tokens (e.g. UniFi Protect) and is stored in the Keychain.
    static func splitSecret(_ url: URL) -> (base: URL, secret: String)? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var secret = parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { secret += "?" + query }
        parts.percentEncodedPath = ""
        parts.percentEncodedQuery = nil
        guard let base = parts.url else { return nil }
        return (base, secret)
    }

    static func joinSecret(_ base: URL, _ secret: String) -> URL? {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let pieces = secret.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(pieces.first ?? "")
        guard path.isEmpty || path.hasPrefix("/") else { return nil }
        parts.percentEncodedPath = path
        parts.percentEncodedQuery = pieces.count > 1 ? String(pieces[1]) : nil
        return parts.url
    }
}
