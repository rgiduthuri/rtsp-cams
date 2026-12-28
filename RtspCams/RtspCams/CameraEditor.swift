// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import SwiftUI
import UIKit

struct CameraEditor: View {
    @Environment(\.dismiss) private var dismiss
    let camera: CameraConfiguration?
    let cameras: [CameraConfiguration]
    let persist: ([CameraConfiguration]) throws -> Void
    @State private var name: String
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var transport: RTSPTransport
    @State private var captureAudio: Bool
    @State private var keyframeInterval: Double? // nil: Automatic
    @State private var allowUntrusted: Bool
    @State private var error: String?
    @State private var confirmDelete = false

    init(camera: CameraConfiguration?, cameras: [CameraConfiguration], persist: @escaping ([CameraConfiguration]) throws -> Void) {
        self.camera = camera
        self.cameras = cameras
        self.persist = persist
        _name = State(initialValue: camera?.name ?? "")
        // Show the saved address (without credentials) and username; the
        // password is masked until revealed.
        if let camera, var parts = URLComponents(url: camera.url, resolvingAgainstBaseURL: false) {
            _username = State(initialValue: parts.user ?? "")
            _password = State(initialValue: parts.password ?? "")
            parts.user = nil; parts.password = nil
            _address = State(initialValue: parts.string ?? "")
        }
        _transport = State(initialValue: camera?.transport ?? .automatic)
        _captureAudio = State(initialValue: camera?.captureAudio ?? false)
        _keyframeInterval = State(initialValue: camera?.keyframeInterval)
        _allowUntrusted = State(initialValue: camera?.allowUntrustedCertificate ?? false)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name).accessibilityIdentifier("RtspCams.cameraName")
                    TextField("rtsp:// or rtsps://…", text: $address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL).accessibilityIdentifier("RtspCams.cameraAddress")
                        .privacySensitive()
                        .onChange(of: address) { _, typed in
                            // Pasted rtsp://user:password@… moves into the masked fields.
                            guard let split = StreamAddress.extractCredentials(typed) else { return }
                            address = split.address
                            if let user = split.user { username = user }
                            if let secret = split.password { password = secret }
                        }
                } header: {
                    Text("Camera")
                }
                Section("Login (Optional)") {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .privacySensitive()
                        .accessibilityIdentifier("RtspCams.cameraUsername")
                    HStack {
                        Group {
                            if showPassword {
                                TextField("Password", text: $password)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                            } else {
                                SecureField("Password", text: $password)
                            }
                        }
                        .privacySensitive()
                        .accessibilityIdentifier("RtspCams.cameraPassword")
                        Button { showPassword.toggle() } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showPassword ? "Hide Password" : "Show Password")
                        .accessibilityIdentifier("RtspCams.showPassword")
                    }
                    if !isSecure, !password.isEmpty, let base = StreamAddress.parse(address), !StreamAddress.isLocal(base) {
                        Text("Plain RTSP can send this password unencrypted. Use RTSPS outside your network.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Recording") {
                    Toggle("Capture Audio", isOn: $captureAudio)
                        .accessibilityIdentifier("RtspCams.captureAudio")
                    Text("Records AAC camera audio. Follow local recording and consent laws.").font(.footnote).foregroundStyle(.secondary)
                    Picker("Time Between Keyframes", selection: $keyframeInterval) {
                        Text("Automatic").tag(Double?.none)
                        ForEach(KeyframeTiming.choices, id: \.self) { Text("\(Int($0)) s").tag(Double?.some($0)) }
                    }
                    .accessibilityIdentifier("RtspCams.keyframeInterval")
                    Text("Recording starts at the next keyframe and ends one interval after Stop. Match the camera's I-frame interval.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Connection") {
                    Picker("Transport", selection: $transport) {
                        ForEach(RTSPTransport.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("RtspCams.transport")
                    Text(isSecure ? "RTSPS always uses TCP."
                         : "Automatic uses TCP, then tries UDP on reconnects. UDP can lower latency but may corrupt video.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if isSecure {
                        Toggle("Allow Self-Signed Certificate", isOn: $allowUntrusted)
                            .accessibilityIdentifier("RtspCams.allowUntrusted")
                        Text("Keeps video encrypted; trusts the first certificate seen and refuses a changed one. Use on trusted networks.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if camera != nil {
                    Section { Button("Delete Camera", role: .destructive) { confirmDelete = true } }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(camera == nil ? "Add Camera" : "Edit Camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .alert("Camera Not Saved", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
            .confirmationDialog("Delete Camera?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
                Button("Cancel", role: .cancel) {}
            } message: { Text("Removes its address, credentials and preview from this iPhone.") }
        }
    }

    private var isSecure: Bool {
        address.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("rtsps://")
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 60 else { error = "Enter a name of 1–60 characters."; return }
        guard !cameras.contains(where: { $0.id != camera?.id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            error = "A camera with this name already exists."; return
        }
        guard let base = StreamAddress.parse(address),
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            error = StreamAddress.invalidAddress; return
        }
        let user = username.isEmpty ? nil : username
        let secret = password.isEmpty ? nil : password
        guard secret == nil || user != nil else { error = "Enter a username for this password."; return }
        StreamAddress.setCredentials(&parts, user: user, password: secret)
        guard let resolved = parts.url?.absoluteString else { error = StreamAddress.invalidAddress; return }
        guard let updated = CameraConfiguration(id: camera?.id ?? UUID(), name: trimmed, address: resolved, transport: transport, captureAudio: captureAudio,
                                                keyframeInterval: keyframeInterval,
                                                allowUntrustedCertificate: StreamAddress.isSecure(base) && allowUntrusted) else {
            error = StreamAddress.invalidAddress; return
        }
        var list = cameras
        if let index = list.firstIndex(where: { $0.id == updated.id }) { list[index] = updated }
        else { list.append(updated) }
        do {
            try persist(list)
            // Saving again accepts the camera's current certificate (e.g. replaced).
            if let old = camera?.url { CertificatePins.forget(old) }
            CertificatePins.forget(base)
            address = ""; username = ""; password = ""; dismiss()
        }
        catch { self.error = "Couldn't save. Reopen Settings to check your cameras." }
    }

    private func delete() {
        guard let camera else { return }
        do { try persist(cameras.filter { $0.id != camera.id }); CertificatePins.forget(camera.url); dismiss() }
        catch { self.error = "Couldn't delete. Reopen Settings to check your cameras." }
    }
}
