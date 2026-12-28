// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import SwiftUI
import UIKit

@main struct RtspCamsApp: App {
    // Unfinished capture work from a previous run is never a usable file.
    init() {
        CaptureLibrary.cleanWorkFolder()
        PrivacyCover.shared.install()
    }
    var body: some Scene {
        WindowGroup { RootView().preferredColorScheme(.dark).tint(Theme.accent) }
    }
}

// Hides camera images in the app switcher and its saved snapshot: a plain
// window above everything while the app is inactive. Streaming, recording and
// background finalization are unaffected.
@MainActor final class PrivacyCover {
    static let shared = PrivacyCover()
    private var window: UIWindow?

    func install() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { note in
            let scene = note.object as? UIWindowScene
            MainActor.assumeIsolated { self.show(on: scene) }
        }
        center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.hide() }
        }
    }

    private func show(on scene: UIWindowScene?) {
        guard let scene, window == nil else { return }
        let controller = UIViewController()
        controller.view.backgroundColor = UIColor(Theme.bar)
        let icon = UIImageView(image: UIImage(systemName: "video.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .medium)))
        icon.tintColor = Theme.accentUI
        icon.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(icon)
        NSLayoutConstraint.activate([icon.centerXAnchor.constraint(equalTo: controller.view.centerXAnchor),
                                     icon.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor)])
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        cover.rootViewController = controller
        cover.accessibilityElementsHidden = true
        cover.isHidden = false
        window = cover
    }

    private func hide() {
        window?.isHidden = true
        window = nil
    }
}

enum Theme {
    // Brand colors (Assets.xcassets, docs/brand/README.md).
    static let accent = Color("BrandBlue")
    static let accentUI = UIColor(named: "BrandBlue") ?? .systemBlue
    static let card = Color(red: 0.11, green: 0.16, blue: 0.26)
    static let stroke = Color.white.opacity(0.08)
    static let bar = Color("BrandNavyDeep")
    static let background = LinearGradient(colors: [Color("BrandNavy"), Color("BrandNavyDeep")],
                                           startPoint: .top, endPoint: .bottom)
}

