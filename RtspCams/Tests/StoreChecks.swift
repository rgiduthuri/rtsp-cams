// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import Foundation
import AVFoundation
import ImageIO

// In-memory stand-in for the Keychain.
final class MemorySecrets: SecretStore {
    var items: [String: Data] = [:]   // generation items
    var failing = false               // e.g. a locked device
    func read(_ account: String) throws -> Data? {
        if failing { throw CameraStore.StoreError.unavailable }
        return items[account]
    }
    func add(_ account: String, _ data: Data) throws {
        if failing { throw CameraStore.StoreError.unavailable }
        items[account] = data
    }
    func remove(_ account: String) throws {
        if failing { throw CameraStore.StoreError.unavailable }
        items[account] = nil
    }
    func accounts() throws -> [String] {
        if failing { throw CameraStore.StoreError.unavailable }
        return Array(items.keys)
    }
}

// Saved cameras (storage split, recovery) and the camera
// information embedded in captures. Synthetic addresses and credentials only.
func storeChecks(_ check: (Bool, String) -> Void) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("store-checks-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let secrets = MemorySecrets()
    let store = CameraStore(directory: folder, secrets: secrets)
    let manifest = folder.appendingPathComponent("Cameras.json")
    func manifestText() -> String { (try? String(contentsOf: manifest, encoding: .utf8)) ?? "" }

    check((try? store.load()) == [], "No saved cameras")
    let token = "synthToken9f3a"
    let front = CameraConfiguration(name: "Front", address: "rtsp://synth-user:p%40ss%3Aw%23rd@192.0.2.10:7447/\(token)?channel=1",
                                    transport: .tcp, captureAudio: true, keyframeInterval: 10)!
    let back = CameraConfiguration(name: "Back", address: "rtsp://192.0.2.11/live", transport: .automatic)!
    check(!back.captureAudio && back.keyframeInterval == nil, "New cameras: Capture Audio off, Automatic keyframes")
    try? store.save([front, back])
    check((try? store.load()) == [front, back], "Save and load round trip")

    // Credentials and the stream path/query live only in the secrets.
    let text = manifestText()
    check(text.contains("192.0.2.10") && text.contains("Front"), "Manifest keeps name and host")
    check(!text.contains("synth-user") && !text.contains("p%40ss") && !text.contains(token) && !text.contains("channel"),
          "Manifest holds no username, password, path or query")
    check(secrets.items.count == 1, "One secrets item per save")
    try? store.save([back])
    check(secrets.items.count == 1 && (try? store.load()) == [back], "Older generations are pruned")

    try? store.reset()
    check((try? store.load()) == [] && secrets.items.isEmpty, "Reset removes saved cameras")
    try? store.save([back])

    // Recovery: missing secrets can be reset; a locked Keychain must be retried.
    secrets.items.removeAll()
    do { _ = try store.load(); check(false, "Missing secrets fail") }
    catch { check(CameraStore.isResettable(error), "Missing secrets offer reset") }
    try? store.reset()
    try? store.save([back])
    secrets.failing = true
    do { _ = try store.load(); check(false, "Locked Keychain fails") }
    catch { check(!CameraStore.isResettable(error), "Locked Keychain offers retry, not reset") }
    check((try? store.save([front])) == nil, "Save fails while locked")
    secrets.failing = false
    check((try? store.load()) == [back], "Failed save keeps the previous cameras")

    // Captures carry the camera name and rtsp://host:port only.
    let metadata = CaptureMetadata(cameraName: "Front", url: front.url)
    check(metadata.address == "rtsp://192.0.2.10:7447", "Capture address is host and port")
    let values = metadata.videoItems.compactMap { $0.value as? String } + [String(describing: metadata.imageProperties)]
    check(values.allSatisfy { !$0.contains("synth-user") && !$0.contains("p%40ss") && !$0.contains("p@ss") && !$0.contains(token) && !$0.contains("channel") },
          "Capture metadata holds no credentials, path or query")
    check(values.contains("Front") && values.contains("rtsp://192.0.2.10:7447") && values.contains("RTSP Cams"), "Capture metadata names the camera")
    check(CaptureMetadata(cameraName: "Test Video", url: nil).videoItems.count == 2, "Test sources: name only")
    let videoKeys = metadata.videoItems.compactMap(\.identifier)
    check(videoKeys == [.quickTimeMetadataMake, .quickTimeMetadataSoftware, .quickTimeMetadataModel], "Video: camera information only, no caption")
    let image = metadata.imageProperties
    check(image.keys.map { $0 as String } == [kCGImagePropertyTIFFDictionary as String]
          && (image[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFImageDescription] == nil, "Photo: camera information only, no caption")
}
