// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import Foundation
import CoreGraphics

// Pure pan/zoom geometry for a scene of any aspect ratio. The scene is the
// camera's display shape at a fixed logical height (see scene(for:)).
enum ViewportGeometry {
    // Synthetic test grid and fixtures; also the shape before a camera's size is known.
    static let placeholder = CGSize(width: 3840, height: 1080)
    static let sceneHeight: CGFloat = 1080

    // Logical scene for a display size (pixels after sample-aspect correction).
    static func scene(for display: CGSize) -> CGSize {
        guard display.width > 0, display.height > 0 else { return placeholder }
        return CGSize(width: (sceneHeight * display.width / display.height).rounded(), height: sceneHeight)
    }

    // Coded size corrected by the sample (pixel) aspect ratio; near-square ignored.
    static func display(coded: CGSize, sampleAspect num: CGFloat, _ den: CGFloat) -> CGSize {
        guard num > 0, den > 0, abs(num / den - 1) > 0.01 else { return coded }
        return CGSize(width: (coded.width * num / den).rounded(), height: coded.height)
    }

    static func sameShape(_ a: CGSize, _ b: CGSize) -> Bool {
        guard a.height > 0, b.height > 0 else { return false }
        return abs((a.width / a.height) / (b.width / b.height) - 1) < 0.005
    }

    // Drawable size in points: source pixels at the screen scale, keeping the
    // scene's display aspect, with both sides within the render-buffer limit.
    static func drawable(pixels: CGSize, scene: CGSize, screenScale: CGFloat, limit: CGFloat) -> CGSize {
        guard pixels.width > 0, scene.width > 0, scene.height > 0, screenScale > 0 else { return .zero }
        let width = pixels.width / screenScale
        let height = width * scene.height / scene.width
        let k = min(1, (limit / screenScale) / max(width, height))
        return CGSize(width: width * k, height: height * k)
    }

    // Navigator map: the scene's shape fitted inside a small box.
    static func navigator(scene: CGSize, box: CGSize = CGSize(width: 192, height: 96)) -> CGSize {
        guard scene.width > 0, scene.height > 0 else { return box }
        let k = min(box.width / scene.width, box.height / scene.height)
        return CGSize(width: (scene.width * k).rounded(), height: (scene.height * k).rounded())
    }

    static func scales(viewport: CGSize, scene: CGSize) -> (fit: CGFloat, fill: CGFloat) {
        let x = viewport.width / scene.width
        let y = viewport.height / scene.height
        return (min(x, y), max(x, y))
    }

    // Area Fit uses: the viewport minus the largest safe-area inset on each axis,
    // applied to both sides so content centered in the full viewport stays clear of
    // the Dynamic Island and home indicator. Fill and panning still use the full screen.
    static func fitViewport(_ size: CGSize, top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) -> CGSize {
        CGSize(width: max(1, size.width - 2 * max(left, right)),
               height: max(1, size.height - 2 * max(top, bottom)))
    }

    static func clampedOffset(_ proposed: CGFloat, length: CGFloat, span: CGFloat) -> CGFloat {
        max(0, min(max(0, length - span), proposed))
    }

    static func offset(focus: CGPoint, content: CGSize, viewport: CGSize) -> CGPoint {
        CGPoint(x: clampedOffset(focus.x * content.width - viewport.width / 2,
                                 length: content.width, span: viewport.width),
                y: clampedOffset(focus.y * content.height - viewport.height / 2,
                                 length: content.height, span: viewport.height))
    }

    // UIScrollView.zoom(to:) takes a rectangle in the unscaled zoom view.
    static func zoomRect(anchor: CGPoint, screen: CGPoint, viewport: CGSize, scene: CGSize, scale: CGFloat) -> CGRect {
        let span = CGSize(width: viewport.width / scale, height: viewport.height / scale)
        return CGRect(x: clampedOffset(anchor.x - screen.x / scale,
                                       length: scene.width, span: span.width),
                      y: clampedOffset(anchor.y - screen.y / scale,
                                       length: scene.height, span: span.height),
                      width: span.width, height: span.height)
    }
}
