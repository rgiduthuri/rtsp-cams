// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import Foundation

// Debug-only launch options for UI tests and developer diagnostics, in one place.
// Release builds have none: every option is off and `namespace` is nil.
enum TestHooks {
    #if DEBUG
    private static let environment = ProcessInfo.processInfo.environment

    // UI tests: an isolated namespace (a UUID) for stored cameras, previews,
    // pending captures and settings, so a test never touches the user's data.
    static let namespace: String? = environment["RTSPCAMS_TEST_KEYCHAIN"].flatMap { UUID(uuidString: $0) != nil ? $0 : nil }

    // Test-only behaviors; each requires the isolated namespace.
    static let failFirstImport = namespace != nil && environment["RTSPCAMS_FAIL_FIRST_IMPORT"] == "1"
    static let silentRecording = namespace != nil && environment["RTSPCAMS_TEST_SILENT_RECORDING"] == "1"

    // Developer diagnostics: open a saved camera by name, a stream address, or
    // a bundled test source ("Test Grid", "Test Video", "8K Test Video").
    static let openCamera = environment["RTSPCAMS_OPEN_CAMERA"]
    static let forceTransport = environment["RTSPCAMS_FORCE_TRANSPORT"].flatMap(RTSPTransport.init(rawValue:))
    static let retryPending = environment["RTSPCAMS_RETRY_PENDING"] == "1"
    #else
    static let namespace: String? = nil
    static let failFirstImport = false
    static let silentRecording = false
    static let openCamera: String? = nil
    static let forceTransport: RTSPTransport? = nil
    static let retryPending = false
    #endif

    // Appends the test namespace to a storage name.
    static func isolated(_ name: String, separator: String = "-") -> String {
        namespace.map { name + separator + $0 } ?? name
    }
}

#if DEBUG
// Debug builds: appends numeric diagnostics to Library/Caches/diagnostics.log
// (copy it with `xcrun devicectl device copy from`). Restarted when over 1 MB.
enum DiagnosticsFile {
    private static let queue = DispatchQueue(label: "RtspCams.diagnostics")
    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("diagnostics.log")

    static func append(_ message: String) {
        let line = "\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(message)\n"
        queue.async {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            guard size < 1_000_000, let handle = try? FileHandle(forWritingTo: url) else {
                try? Data(line.utf8).write(to: url)
                return
            }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }
}
#endif
