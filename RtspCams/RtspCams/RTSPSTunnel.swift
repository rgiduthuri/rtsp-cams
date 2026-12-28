// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import Foundation
import Network
import CryptoKit
#if DEBUG
import OSLog
#endif

// RTSPS for libVLC 3, which has no RTSPS client: VLC connects over plain RTSP to
// a listener on the loopback interface, and every byte is relayed unchanged over
// TLS to the camera. RTP stays interleaved in that connection, so RTSPS always
// uses TCP. Requests keep VLC's local URL; cameras answer by path, and RTSP
// authentication works end to end because nothing is rewritten.
//
// Certificates are verified against the system trust store. A camera set to
// allow a self-signed certificate accepts one iOS can't verify, but only the
// certificate seen on the first connection (stored as a SHA-256 fingerprint):
// a different one is refused until the camera is saved again in Edit Camera.
final class RTSPSTunnel: @unchecked Sendable {
    private let queue = DispatchQueue(label: "RtspCams.rtspsTunnel")
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let allowUntrusted: Bool
    private var listener: NWListener?
    private var pairs: [ObjectIdentifier: (inbound: NWConnection, outbound: NWConnection)] = [:]
    private var stopped = false
    private var reportedFailure = false
    private var readyReported = false
    private let pinKey: String
    private enum Rejection { case untrusted, invalid, changed }
    private var rejection: Rejection?

    /// Called once on the main queue when the camera's certificate is rejected.
    var onCertificateFailure: (@MainActor @Sendable (String) -> Void)?

    init?(camera url: URL, allowUntrusted: Bool) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme?.lowercased() == "rtsps",
              let host = parts.host, !host.isEmpty,
              let number = StreamAddress.port(of: url), let port = NWEndpoint.Port(rawValue: UInt16(number)) else { return nil }
        self.host = NWEndpoint.Host(host)
        self.port = port
        self.allowUntrusted = allowUntrusted
        pinKey = CertificatePins.key(for: url)
    }

    /// Starts listening on 127.0.0.1; `ready` gets the local port (nil on failure) on the main queue.
    func start(ready: @escaping @MainActor @Sendable (UInt16?) -> Void) {
        let parameters = NWParameters.tcp
        // Bound to the loopback address: only this device can connect.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: parameters) else {
            DispatchQueue.main.async { ready(nil) }
            return
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, !self.readyReported else { return }
            switch state {
            case .ready:
                #if DEBUG
                Self.log.info("RTSPS tunnel: listening on port \(listener?.port?.rawValue ?? 0, privacy: .public)")
                #endif
                self.readyReported = true
                let port = listener?.port?.rawValue
                DispatchQueue.main.async { ready(port) }
            case .failed, .cancelled:
                self.readyReported = true
                DispatchQueue.main.async { ready(nil) }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] inbound in self?.accept(inbound) }
        listener.start(queue: queue)
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            listener?.cancel()
            listener = nil
            for pair in pairs.values { pair.inbound.cancel(); pair.outbound.cancel() }
            pairs.removeAll()
        }
    }

    // MARK: Relay (all on `queue`)

    #if DEBUG
    private static let log = Logger(subsystem: "RtspCams", category: "PlaybackPerformance")
    #endif

    private func accept(_ inbound: NWConnection) {
        #if DEBUG
        Self.log.info("RTSPS tunnel: player connected")
        #endif
        guard !stopped else { inbound.cancel(); return }
        // One player at a time (RTP is interleaved in its single connection): a
        // new connection replaces the previous one, so another local client
        // can't hold an extra session to the camera.
        for key in Array(pairs.keys) { close(key) }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { [weak self] _, trust, complete in
            complete(self?.verify(sec_trust_copy_ref(trust).takeRetainedValue()) ?? false)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 10
        let outbound = NWConnection(host: host, port: port, using: NWParameters(tls: tls, tcp: tcp))
        let key = ObjectIdentifier(inbound)
        pairs[key] = (inbound, outbound)
        outbound.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            #if DEBUG
            Self.log.info("RTSPS tunnel: camera connection \(String(describing: state), privacy: .public)")
            #endif
            switch state {
            case .ready:
                self.pump(from: inbound, to: outbound, key)
                self.pump(from: outbound, to: inbound, key)
            case .waiting(let error), .failed(let error):
                if Self.isCertificateError(error) { self.reportCertificateFailure() }
                self.close(key)
            default: break
            }
        }
        inbound.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close(key) }
        }
        inbound.start(queue: queue)   // VLC's request waits in the socket until the camera is ready
        outbound.start(queue: queue)
    }

    private func pump(from source: NWConnection, to destination: NWConnection, _ key: ObjectIdentifier) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.pairs[key] != nil else { return }
            if let data, !data.isEmpty {
                destination.send(content: data, completion: .contentProcessed { [weak self] sendError in
                    guard let self else { return }
                    if sendError != nil { self.close(key) } else if !isComplete && error == nil { self.pump(from: source, to: destination, key) }
                })
            } else if !isComplete && error == nil {
                self.pump(from: source, to: destination, key)
                return
            }
            if isComplete || error != nil { self.close(key) }
        }
    }

    private func close(_ key: ObjectIdentifier) {
        guard let pair = pairs.removeValue(forKey: key) else { return }
        pair.inbound.cancel()
        pair.outbound.cancel()
    }

    // System trust first; with the self-signed option, the first certificate seen
    // is remembered and later connections must present the same one.
    private func verify(_ trust: SecTrust) -> Bool {
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) { return true }
        let code = error.map { CFErrorGetCode($0) } ?? 0
        guard allowUntrusted else {
            // Expired or issued for another name: not the self-signed case, so
            // the option isn't suggested.
            let invalid: Set<CFIndex> = [CFIndex(errSecCertificateExpired), CFIndex(errSecCertificateNotValidYet),
                                         CFIndex(errSecHostNameMismatch)]
            rejection = invalid.contains(code) ? .invalid : .untrusted
            return false
        }
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return false }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        if CertificatePins.check(fingerprint, for: pinKey) { return true }
        rejection = .changed
        return false
    }

    private func reportCertificateFailure() {
        guard !reportedFailure, let report = onCertificateFailure else { return }
        reportedFailure = true
        let message: String
        switch rejection {
        case .changed: message = "Camera certificate changed · if you replaced it, save the camera again in Edit Camera"
        case .invalid: message = "Camera certificate expired or for another address · check the camera's certificate"
        case .untrusted: message = "Camera certificate not trusted · if it's self-signed, allow that in Edit Camera"
        case nil: message = allowUntrusted ? "Secure connection failed · check the camera's RTSPS port"
            : "Camera certificate not trusted · if it's self-signed, allow that in Edit Camera"
        }
        DispatchQueue.main.async { report(message) }
    }

    private static func isCertificateError(_ error: NWError) -> Bool {
        guard case .tls(let status) = error else { return false }
        let certificate: Set<OSStatus> = [errSSLXCertChainInvalid, errSSLBadCert, errSSLUnknownRootCert, errSSLNoRootCert,
                                          errSSLCertExpired, errSSLCertNotYetValid, errSSLHostNameMismatch, errSSLPeerBadCert,
                                          errSSLPeerCertUnknown, errSSLPeerUnknownCA, errSecNotTrusted]
        return certificate.contains(status)
    }
}

// Fingerprints of accepted self-signed certificates, one per camera host and
// port (stored under a hash, never the address), in a backup-excluded file.
enum CertificatePins {
    private static let lock = NSLock()
    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(TestHooks.isolated("CertificatePins") + ".json")
    }

    static func key(for url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        let port = StreamAddress.port(of: url) ?? 0
        return SHA256.hash(data: Data("\(host):\(port)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// True if `fingerprint` matches the stored one, or none was stored (then it is stored).
    static func check(_ fingerprint: String, for key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var pins = load()
        if let pinned = pins[key] { return pinned == fingerprint }
        pins[key] = fingerprint
        store(pins)
        return true
    }

    /// Accept whatever certificate the camera presents next (camera saved again).
    static func forget(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        var pins = load()
        guard pins.removeValue(forKey: key(for: url)) != nil else { return }
        store(pins)
    }

    private static func load() -> [String: String] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private static func store(_ pins: [String: String]) {
        guard let data = try? JSONEncoder().encode(pins) else { return }
        var url = file
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
