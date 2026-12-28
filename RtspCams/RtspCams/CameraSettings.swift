// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import SwiftUI
import UIKit

struct CameraSettings: View {
    static let copyright = "© 2026 Radhakrishna Giduthuri"

    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
    let cameras: [CameraConfiguration]
    let storageError: Bool
    let reload: () -> Void
    let edit: (CameraConfiguration?) -> Void
    @State private var pendingCount = CaptureLibrary.pendingFiles.count
    @State private var exportMessage: String?
    @State private var exporting = false
    @State private var confirmDiscard = false
    @State private var exportingOriginals = false


    var body: some View {
            List {
                Group {
                    Section {
                        if storageError {
                            Button("Cameras unavailable · Try Again", action: reload)
                        } else {
                            ForEach(cameras) { camera in
                                Button { edit(camera) } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(camera.name).foregroundStyle(.primary)
                                            Text(camera.transport.title).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                    .accessibilityIdentifier("RtspCams.edit." + camera.name)
                            }
                            Button { edit(nil) } label: {
                                Label("Add Camera", systemImage: "plus.circle.fill")
                            }.accessibilityIdentifier("RtspCams.addCamera")
                        }
                    } header: {
                        Text("Cameras")
                    } footer: {
                        Text("Can't connect? Check that the camera's RTSP service is on and reachable, and that Local Network is allowed for RTSP Cams in Settings › Privacy & Security.")
                    }
                    if pendingCount > 0 { pendingSection }
                    Section {
                        Text("No account, analytics, ads or tracking. RTSP Cams doesn't collect, upload or share your data.")
                        Text("Camera names, hosts, ports, settings and last frames stay in this app, excluded from backups. Stream paths, usernames and passwords stay in this iPhone's Keychain.")
                        Text("Video comes directly from your camera. Plain RTSP is unencrypted; use RTSPS or a trusted network.")
                        Text("Captures are saved to Photos with the camera name, host and port, and sync with iCloud Photos if it's on. Videos Photos can't play go to Files › On My iPhone › RTSP Cams › Recordings, which is included in device backups.")
                        Text("Unsaved captures stay here until you retry, export or discard them. Deleting a camera removes its settings, preview and credentials.")
                    } header: { Text("Privacy") }
                    .font(.footnote).foregroundStyle(.secondary)
                    Section {
                        LabeledContent("Version", value: Self.version)
                        Link("Privacy Policy", destination: URL(string: "https://rgiduthuri.github.io/rtsp-cams/privacy/")!)
                            .accessibilityIdentifier("RtspCams.privacyPolicy")
                        Link("Support", destination: URL(string: "https://rgiduthuri.github.io/rtsp-cams/support/")!)
                            .accessibilityIdentifier("RtspCams.support")
                        NavigationLink("Acknowledgements") { Acknowledgements() }
                            .accessibilityIdentifier("RtspCams.acknowledgements")
                    } header: { Text("About") } footer: { Text(Self.copyright) }
                }.listRowBackground(Theme.card) // navy rows, as in the camera list
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .onAppear { if !exporting { pendingCount = CaptureLibrary.pendingFiles.count } }
            .onReceive(NotificationCenter.default.publisher(for: CaptureLibrary.pendingChanged)) { _ in
                if !exporting { pendingCount = CaptureLibrary.pendingFiles.count }
            }
            .sheet(isPresented: $exportingOriginals) {
                CaptureFileExporter(files: CaptureLibrary.pendingFiles)
            }
            .confirmationDialog("Discard all pending captures?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { pendingCount = CaptureLibrary.discardPending() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Deletes unsaved captures in this app only. Items in Photos aren't affected.") }
            .alert("Photos", isPresented: Binding(get: { exportMessage != nil }, set: { if !$0 { exportMessage = nil } })) {
                Button("OK", role: .cancel) { exportMessage = nil }
            } message: { Text(exportMessage ?? "") }
    }

    private var pendingSection: some View {
        Section("Pending Captures") {
            Button("Retry saving to Photos (\(pendingCount))", action: retry)
                .disabled(exporting)
            Button("Export original captures to Files") { exportingOriginals = true }
                .disabled(exporting)
            Text("Exports copies of the pending files. Choose On My iPhone to keep them on this device.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Discard pending captures", role: .destructive) { confirmDiscard = true }
                .disabled(exporting)
            Text("Recordings without video frames can't be saved.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func retry() {
        CaptureLibrary.trace("Retry button tapped")
        exporting = true
        CaptureLibrary.retryPending { saved, remaining in
            pendingCount = remaining
            exporting = false
            exportMessage = "Saved \(saved) to Photos. \(remaining) pending."
        }
    }
}

// User chooses a Files destination; the app never uploads configuration.
struct CaptureFileExporter: UIViewControllerRepresentable {
    let files: [URL]
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: files, asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

/// Third-party notices: the licenses and copyright notices of MobileVLCKit and
/// the libraries inside it (bundled as Licenses/THIRD-PARTY-NOTICES.txt and
/// Licenses/LGPL-2.1.txt), with links to the exact source versions.
private struct Acknowledgements: View {
    var body: some View {
        List {
            Section {
                Text("RTSP Cams uses MobileVLCKit 3.7.5 by VideoLAN and the open-source libraries it contains, each under its own license.")
                NavigationLink("Third-Party Notices") { LicenseText(resource: "THIRD-PARTY-NOTICES", title: "Third-Party Notices") }
                    .accessibilityIdentifier("RtspCams.notices")
                NavigationLink("GNU LGPL 2.1") { LicenseText(resource: "LGPL-2.1", title: "GNU LGPL 2.1") }
                    .accessibilityIdentifier("RtspCams.license")
                Link("VLCKit 3.7.5 Source", destination: URL(string: "https://code.videolan.org/videolan/VLCKit/-/tree/3.7.5")!)
                Link("VLC 3.0.24 Source", destination: URL(string: "https://code.videolan.org/videolan/vlc/-/commit/6de05adcbaf2e8b85fe86aad4169393098628119")!)
            } header: { Text("MobileVLCKit") }
            .listRowBackground(Theme.card)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseText: View {
    let title: String
    private let paragraphs: [String] // so long notices render lazily

    init(resource: String, title: String) {
        self.title = title
        let text = Bundle.main.url(forResource: resource, withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        paragraphs = text.components(separatedBy: "\n\n")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .padding()
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
