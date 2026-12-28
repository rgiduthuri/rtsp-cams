// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import Foundation
import Security
import CoreGraphics

enum RTSPTransport: String, Codable, CaseIterable {
    case automatic, tcp, udp

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .tcp: return "TCP"
        case .udp: return "Prefer UDP"
        }
    }

    // Automatic starts with TCP: libVLC's UDP-first default waits ~10 s before its
    // TCP fallback, and UDP loses packets on NAT/Wi-Fi. StreamPlayback alternates
    // Automatic retries with UDP-first. "Prefer UDP" can still fall back to TCP.
    var vlcOption: String? {
        switch self {
        case .automatic, .tcp: return ":rtsp-tcp"
        case .udp: return ":no-rtsp-tcp"
        }
    }
}

struct CameraConfiguration: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let url: URL
    let transport: RTSPTransport
    let captureAudio: Bool
    // Seconds between the camera's keyframes; nil is Automatic (codec default).
    let keyframeInterval: Double?
    // RTSPS only: accept a certificate iOS can't verify (e.g. self-signed).
    let allowUntrustedCertificate: Bool

    private enum CodingKeys: String, CodingKey { case id, name, url, transport, captureAudio, keyframeInterval, allowUntrustedCertificate }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        url = try values.decode(URL.self, forKey: .url)
        transport = try values.decode(RTSPTransport.self, forKey: .transport)
        captureAudio = try values.decodeIfPresent(Bool.self, forKey: .captureAudio) ?? false
        keyframeInterval = try values.decodeIfPresent(Double.self, forKey: .keyframeInterval)
        allowUntrustedCertificate = try values.decodeIfPresent(Bool.self, forKey: .allowUntrustedCertificate) ?? false
    }

    init?(id: UUID = UUID(), name: String, address: String, transport: RTSPTransport, captureAudio: Bool = false,
          keyframeInterval: Double? = nil, allowUntrustedCertificate: Bool = false) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60,
              let url = StreamAddress.parse(address) else { return nil }
        self.id = id
        self.name = name
        self.url = url
        self.transport = transport
        self.captureAudio = captureAudio
        self.keyframeInterval = keyframeInterval
        self.allowUntrustedCertificate = allowUntrustedCertificate
    }
}

// The URL can hold credentials and access tokens: never print or dump it.
extension CameraConfiguration: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "CameraConfiguration(name: \(name), transport: \(transport))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["id": id, "name": name, "transport": transport, "captureAudio": captureAudio,
                                     "keyframeInterval": keyframeInterval as Any, "allowUntrustedCertificate": allowUntrustedCertificate]) }
}


// Sandboxed metadata holds only scheme, host and port; the stream path/query
// (which may carry an access token) and userinfo are in the Keychain. Each committed generation has
// a matching device-only Keychain credential dictionary. Write the new key
// first, commit metadata atomically, then retire older keys. No app backups.
struct CameraStore {
    enum StoreError: Error { case unavailable, invalidData }
    // Missing/undecodable saved data cannot be fixed by retrying (e.g. its
    // Keychain generation is gone); a locked device or Keychain error can.
    static func isResettable(_ error: Error) -> Bool {
        error is DecodingError || (error as? StoreError) == .invalidData
    }
    private struct Metadata: Codable {
        let id: UUID
        let name: String
        let address: URL
        let transport: RTSPTransport
        let captureAudio: Bool?
        let keyframeInterval: Double?
        let allowUntrustedCertificate: Bool?
    }
    // path: percent-encoded path and query.
    private struct Credentials: Codable { let username: String?; let password: String?; let path: String }
    private struct Manifest: Codable { let generation: UUID; let cameras: [Metadata] }
    private let directory: URL
    private let secrets: SecretStore

    init() {
        let service = TestHooks.isolated("com.praxmati.RtspCams.camera", separator: ".test.")
        self.init(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent(service, isDirectory: true),
                  secrets: KeychainSecrets(service: service))
    }
    // Checks use a temporary directory and in-memory secrets.
    init(directory: URL, secrets: SecretStore) {
        self.directory = directory
        self.secrets = secrets
    }
    private var manifestURL: URL { directory.appendingPathComponent("Cameras.json") }

    // Clean up abandoned generations on every successful load/save, including
    // orphaned Keychain entries after reinstall. iOS itself may retain them.
    private func prune(keeping generation: UUID?) throws {
        for account in try secrets.accounts() where account != generation?.uuidString {
            try secrets.remove(account)
        }
    }
    func load() throws -> [CameraConfiguration] {
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
            let creds: [String: Credentials]
            if manifest.cameras.isEmpty { creds = [:] }
            else {
                guard let data = try secrets.read(manifest.generation.uuidString) else { throw StoreError.invalidData }
                creds = try JSONDecoder().decode([String: Credentials].self, from: data)
            }
            var cameras: [CameraConfiguration] = []
            for item in manifest.cameras {
                guard let credential = creds[item.id.uuidString],
                      let address = StreamAddress.joinSecret(item.address, credential.path) else { throw StoreError.invalidData }
                guard var parts = URLComponents(url: address, resolvingAgainstBaseURL: false),
                      parts.user == nil, parts.password == nil else { throw StoreError.invalidData }
                StreamAddress.setCredentials(&parts, user: credential.username, password: credential.password)
                guard let url = parts.url, let profile = CameraConfiguration(id: item.id, name: item.name,
                      address: url.absoluteString, transport: item.transport, captureAudio: item.captureAudio ?? false,
                      keyframeInterval: item.keyframeInterval,
                      allowUntrustedCertificate: item.allowUntrustedCertificate ?? false) else { throw StoreError.invalidData }
                cameras.append(profile)
            }
            cleanUp(keeping: manifest.cameras.isEmpty ? nil : manifest.generation)
            return cameras
        }
        cleanUp(keeping: nil)
        return []
    }
    // Explicit user recovery: forget all saved cameras and their credentials.
    // Pending captures live elsewhere and are kept.
    func reset() throws {
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            try FileManager.default.removeItem(at: manifestURL)
        }
        try prune(keeping: nil)
    }

    // Complete file protection on iOS; macOS (host-side checks) rejects it for plain files.
    #if os(iOS)
    static let protectedWrite: Data.WritingOptions = [.atomic, .completeFileProtection]
    #else
    static let protectedWrite: Data.WritingOptions = .atomic
    #endif

    func save(_ cameras: [CameraConfiguration]) throws {
        let generation = UUID()
        var entries: [Metadata] = []
        var credentials: [String: Credentials] = [:]
        for camera in cameras {
            guard var parts = URLComponents(url: camera.url, resolvingAgainstBaseURL: false) else { throw StoreError.invalidData }
            let user = parts.user, password = parts.password
            parts.user = nil; parts.password = nil
            guard let bare = parts.url, let split = StreamAddress.splitSecret(bare) else { throw StoreError.invalidData }
            credentials[camera.id.uuidString] = Credentials(username: user, password: password, path: split.secret)
            entries.append(Metadata(id: camera.id, name: camera.name, address: split.base, transport: camera.transport,
                                    captureAudio: camera.captureAudio, keyframeInterval: camera.keyframeInterval,
                                    allowUntrustedCertificate: camera.allowUntrustedCertificate))
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var flags = URLResourceValues(); flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let account = generation.uuidString
        if !cameras.isEmpty { try secrets.add(account, JSONEncoder().encode(credentials)) }
        do {
            let manifest = try JSONEncoder().encode(Manifest(generation: generation, cameras: entries))
            try manifest.write(to: manifestURL, options: CameraStore.protectedWrite)
        } catch {
            try? secrets.remove(account)
            throw error
        }
        // Committed: the save succeeded. Cleanup must never fail it, or a caller
        // could act on the old generation and delete the new credentials.
        cleanUp(keeping: cameras.isEmpty ? nil : generation)
    }

    // Best effort: leftover generations are harmless and retried on every load/save.
    private func cleanUp(keeping generation: UUID?) {
        try? prune(keeping: generation)
    }
}

// Where saved-camera secrets live: one item per save generation.
// Replaceable in checks.
protocol SecretStore {
    func read(_ account: String) throws -> Data?
    func add(_ account: String, _ data: Data) throws
    func remove(_ account: String) throws
    func accounts() throws -> [String]
}

// Device-only, non-synchronizing Keychain items, readable while unlocked.
struct KeychainSecrets: SecretStore {
    let service: String

    private func query(_ account: String? = nil) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service + ".credentials",
            kSecAttrSynchronizable as String: false]
        if let account { q[kSecAttrAccount as String] = account }
        return q
    }
    func read(_ account: String) throws -> Data? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw CameraStore.StoreError.unavailable }
        return data
    }
    func add(_ account: String, _ data: Data) throws {
        let values: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        guard SecItemAdd(query(account).merging(values) { _, new in new } as CFDictionary, nil) == errSecSuccess else {
            throw CameraStore.StoreError.unavailable
        }
    }
    func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CameraStore.StoreError.unavailable }
    }
    func accounts() throws -> [String] {
        var request = query()
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let entries = result as? [[String: Any]] else { throw CameraStore.StoreError.unavailable }
        return entries.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

// Last viewed frame (small PNG) and source size per camera, for the camera
// list. Local, backup-excluded, never exported; pruned when a camera is deleted.
enum CameraPreviewStore {
    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(TestHooks.isolated("CameraPreviews"), isDirectory: true)
    }
    static func imageURL(for id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".png") }
    private static func sizeURL(for id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    // Creates the backup-excluded folder before VLC writes the snapshot.
    static func writableImageURL(for id: UUID) -> URL? {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete])
            var folder = directory
            var flags = URLResourceValues(); flags.isExcludedFromBackup = true
            try folder.setResourceValues(flags)
            // New files inherit the folder's class; set it for folders made before this.
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
            return imageURL(for: id)
        } catch { return nil }
    }

    // [codedWidth, codedHeight, displayWidth, displayHeight]; older files have two values.
    private static func sizes(for id: UUID) -> [Double]? {
        guard let data = try? Data(contentsOf: sizeURL(for: id)),
              let size = try? JSONDecoder().decode([Double].self, from: data), size.count >= 2 else { return nil }
        return size
    }

    // Camera's coded resolution (shown on its card).
    static func resolution(for id: UUID) -> CGSize? {
        sizes(for: id).map { CGSize(width: $0[0], height: $0[1]) }
    }

    // Shape the camera is displayed with (after sample-aspect correction).
    static func displaySize(for id: UUID) -> CGSize? {
        sizes(for: id).map { $0.count >= 4 ? CGSize(width: $0[2], height: $0[3]) : CGSize(width: $0[0], height: $0[1]) }
    }

    static func saveResolution(_ size: CGSize, display: CGSize, for id: UUID) {
        let values = [size.width, size.height, display.width, display.height].map(Double.init)
        guard let data = try? JSONEncoder().encode(values) else { return }
        try? data.write(to: sizeURL(for: id), options: [.atomic, .completeFileProtection])
    }

    // A camera's stream changed: its old frame and size no longer apply.
    static func forget(_ id: UUID) {
        try? FileManager.default.removeItem(at: imageURL(for: id))
        try? FileManager.default.removeItem(at: sizeURL(for: id))
    }

    static func prune(keeping ids: Set<UUID>) {
        let keep = Set(ids.map(\.uuidString))
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where !keep.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
