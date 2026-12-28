// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import SwiftUI
import UIKit

enum ViewerSource {
    case camera(CameraConfiguration), grid, testVideo(URL, String)

    var title: String {
        switch self {
        case .camera(let camera): return camera.name
        case .grid: return "Test Grid"
        case .testVideo(_, let title): return title
        }
    }
}

struct ViewerSelection: Identifiable {
    let id = UUID()
    let source: ViewerSource
}

struct EditorSelection: Identifiable {
    let id = UUID()
    let camera: CameraConfiguration?
}

struct RootView: View {
    private let store = CameraStore()
    @State private var cameras: [CameraConfiguration] = []
    @State private var storageError = false
    @State private var storageResettable = false
    @State private var selection: ViewerSelection?
    @State private var editor: EditorSelection?
    @State private var previewVersion = 0
    @State private var resetFailed = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // Settings is pushed from the home screen's gear button (used rarely).
        CameraList(cameras: cameras, storageError: storageError, storageResettable: storageResettable,
                   previewVersion: previewVersion, reload: reload, reset: reset, open: { selection = ViewerSelection(source: .camera($0)) },
                   add: { editor = EditorSelection(camera: nil) },
                   sample: Bundle.main.url(forResource: "FixtureMotion", withExtension: "mp4").map { url in
                       { selection = ViewerSelection(source: .testVideo(url, "Sample Video")) }
                   }) {
            CameraSettings(cameras: cameras, storageError: storageError, reload: reload,
                           edit: { editor = EditorSelection(camera: $0) })
        }
        .sheet(item: $editor) { item in
            CameraEditor(camera: item.camera, cameras: cameras, persist: persist)
        }
        .fullScreenCover(item: $selection, onDismiss: { previewVersion += 1 }) { item in
            Surface(source: item.source, onClose: { selection = nil })
                .ignoresSafeArea().statusBarHidden()
                .interactiveDismissDisabled(true)
        }
        // A locked device makes saved cameras unavailable: retry on unlock.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && storageError { reload() }
        }
        .alert("Couldn't Reset Saved Cameras", isPresented: $resetFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Unlock this iPhone and try again.")
        }
        .onAppear {
            reload()
            #if DEBUG
            // Diagnostics: open a saved camera by name at launch (no address involved).
            if let name = TestHooks.openCamera, let camera = cameras.first(where: { $0.name == name }) {
                selection = ViewerSelection(source: .camera(camera))
            } else if let address = TestHooks.openCamera, address.hasPrefix("rtsp"), let url = URL(string: address) {
                // A stream address passed at launch: opened, never saved or logged.
                selection = ViewerSelection(source: .testVideo(url, "Direct Stream"))
            } else if TestHooks.openCamera == "Test Grid" {
                selection = ViewerSelection(source: .grid)
            } else if let name = TestHooks.openCamera,
                      let clip = ["Test Video": "FixtureMotion", "8K Test Video": "FixtureCapture8K"][name],
                      let url = Bundle.main.url(forResource: clip, withExtension: "mp4") {
                // Bundled test sources for UI tests and development.
                selection = ViewerSelection(source: .testVideo(url, name))
            }
            // Diagnostics: retry pending captures at launch.
            if TestHooks.retryPending {
                CaptureLibrary.retryPending { saved, remaining in
                    CaptureLibrary.log.info("Retry pending: saved \(saved, privacy: .public), remaining \(remaining, privacy: .public)")
                }
            }
            #endif
        }
    }

    private func reload() {
        do {
            cameras = try store.load()
            storageError = false
            storageResettable = false
            CameraPreviewStore.prune(keeping: Set(cameras.map(\.id)))
        } catch {
            storageError = true
            storageResettable = CameraStore.isResettable(error)
        }
    }

    private func reset() {
        do { try store.reset() } catch { resetFailed = true }
        reload()
    }

    private func persist(_ updated: [CameraConfiguration]) throws {
        do {
            try store.save(updated)
            // A different stream (not just a new login) makes the old preview wrong.
            func stream(_ url: URL) -> URL? {
                var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
                parts?.user = nil; parts?.password = nil
                return parts?.url
            }
            for camera in updated where cameras.contains(where: { $0.id == camera.id && stream($0.url) != stream(camera.url) }) {
                CameraPreviewStore.forget(camera.id)
            }
            cameras = updated
            CameraPreviewStore.prune(keeping: Set(updated.map(\.id)))
            previewVersion += 1
        } catch { reload(); throw error }
    }
}

struct CameraList<Settings: View>: View {
    let cameras: [CameraConfiguration]
    let storageError: Bool
    let storageResettable: Bool
    let previewVersion: Int
    let reload: () -> Void
    let reset: () -> Void
    @State private var confirmReset = false
    let open: (CameraConfiguration) -> Void
    let add: () -> Void
    // Bundled sample video, so the app can be tried without a camera.
    let sample: (() -> Void)?
    @ViewBuilder let settings: () -> Settings

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if storageError && storageResettable {
                        message(icon: "exclamationmark.lock", title: "Saved cameras can't be opened",
                                detail: "Their saved credentials are missing from this iPhone's Keychain. Reset to remove the saved cameras, then add them again. Pending captures are kept.") {
                            Button("Try Again", action: reload).buttonStyle(.bordered)
                            Button("Reset Saved Cameras", role: .destructive) { confirmReset = true }
                                .buttonStyle(.borderedProminent).tint(.red)
                                .accessibilityIdentifier("RtspCams.resetCameras")
                        }
                    } else if storageError {
                        message(icon: "lock", title: "Cameras unavailable",
                                detail: "Unlock this device and try again. Your saved cameras have not been replaced.") {
                            Button("Try Again", action: reload).buttonStyle(.borderedProminent)
                        }
                    } else if cameras.isEmpty {
                        message(icon: "video.badge.plus", title: "No Cameras", detail: "Add a camera to start viewing.") {
                            Button("Add Camera", action: add).buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("RtspCams.addFirstCamera")
                            if let sample {
                                Button(action: sample) { Label("Try Sample Video", systemImage: "play.circle") }
                                    .font(.subheadline).buttonStyle(.borderless)
                                    .accessibilityIdentifier("RtspCams.trySample")
                            }
                        }
                    } else {
                        ForEach(cameras) { camera in
                            Button { open(camera) } label: { CameraCard(camera: camera, version: previewVersion) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("RtspCams.open." + camera.name)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Responsible Use").font(.footnote.weight(.semibold))
                        Text("Only view or record cameras you own or are authorized to access, and follow local recording and consent laws. Saved photos and videos include the camera name, host and port.")
                            .font(.footnote)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4).padding(.top, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("RtspCams.responsibleUse")
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 24)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Security Cameras")
            .confirmationDialog("Reset saved cameras?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset Saved Cameras", role: .destructive, action: reset)
                Button("Cancel", role: .cancel) {}
            } message: { Text("Saved camera addresses, previews and any remaining credentials are removed from this device. Pending captures are kept.") }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // Standard iOS bar button: plain outline symbol in the app tint.
                    NavigationLink { settings() } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                    .accessibilityIdentifier("RtspCams.openSettings")
                    // Lets UI tests confirm they run in an isolated namespace (Debug only).
                    .accessibilityValue(TestHooks.namespace == nil ? "" : "isolated")
                }
            }
        }
    }

    private func message<Action: View>(icon: String, title: String, detail: String,
                                       @ViewBuilder action: () -> Action) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 36, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            action()
        }
        .frame(maxWidth: .infinity).padding(24)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.stroke))
    }
}

// Card: the last frame seen in this app (local, backup-excluded) in the camera's
// shape, above the name, last-seen resolution and transport. No background probing.
struct CameraCard: View {
    let camera: CameraConfiguration
    let version: Int

    private var details: String {
        var parts: [String] = []
        if let size = CameraPreviewStore.resolution(for: camera.id) {
            parts.append("\(Int(size.width))×\(Int(size.height))")
        }
        parts.append(camera.transport.title)
        if !camera.captureAudio { parts.append("No capture audio") }
        return parts.joined(separator: " · ")
    }

    // Wide shapes show whole; taller ones (4:3, fisheye, portrait) are letterboxed in 16:9.
    private var aspect: CGFloat {
        guard let size = CameraPreviewStore.displaySize(for: camera.id), size.height > 0 else { return 16/9 }
        return min(max(size.width / size.height, 16/9), 32/9)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Rectangle().fill(Color.black.opacity(0.35))
                if let image = UIImage(contentsOfFile: CameraPreviewStore.imageURL(for: camera.id).path) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "video").font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
                }
            }
            .aspectRatio(aspect, contentMode: .fit)
            .clipped()
            .id(version)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(camera.name).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                    Text(details).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.stroke))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}
