# RTSP Cams brand kit

The master artwork is the app icon: a white dome camera with a blue lens under two signal arcs, on a dark navy gradient. Every brand image is a crop or scale of that artwork. Don't redraw it.

## Name

- Write the name as **RTSP Cams**: "RTSP" in capitals, a space, then "Cams" with a capital C.
- Don't write it as "RTSPCams", "Rtsp Cams", "RTSP Cam" or "RTSP-Cams". "RTSPCams" is acceptable only in file names.
- On the home screen the full name fits, so don't abbreviate it.

## Files

| File | Use |
|---|---|
| `RtspCams/Assets.xcassets/AppIcon.appiconset/AppIcon.png` | Master app icon. 1024×1024, opaque sRGB, no alpha, square corners. Also the App Store icon. |
| `RtspCams/Assets.xcassets/AppIcon.appiconset/AppIcon-Dark.png` | iOS 18 dark appearance: the mark on a transparent background. |
| `RtspCams/Assets.xcassets/AppIcon.appiconset/AppIcon-Tinted.png` | iOS 18 tinted appearance: a grayscale mark on a transparent background. |
| `docs/brand/RTSPCams-Mark-360.png` | The mark on a transparent background, for docs and web. In the app, use the `BrandMark` image set. |

## Colors

The values are sampled from the artwork. They are also color sets in `Assets.xcassets`, so Swift can use `Color("BrandNavy")`.

| Name | Hex | RGB | Role |
|---|---|---|---|
| BrandNavy | `#182840` | 24, 40, 64 | Top of the background gradient. Use for cards and bars. |
| BrandNavyDeep | `#0A1121` | 10, 17, 33 | Bottom of the background gradient. Use for the deepest backgrounds. |
| BrandBlue | `#3AB4EE` | 58, 180, 238 | Lens ring and inner arc. Use as the accent and tint. |
| BrandBlueLight | `#5BD1F9` | 91, 209, 249 | Highlight on the blue elements. Use for gradients and emphasis. |
| BrandWhite | `#F7F9FB` | 247, 249, 251 | Camera body and outer arc. Use for primary text on navy. |
| BrandPupil | `#040B16` | 4, 11, 22 | Lens pupil. Use rarely, for deep shadows only. |

The background gradient runs vertically from BrandNavy at the top to BrandNavyDeep at the bottom. BrandBlue on BrandNavy has a contrast ratio of about 6.3:1. BrandWhite on BrandNavy is about 14:1.

## Typography

Use the system font: SF Pro, through SwiftUI's `.font(.title)`, `.headline` and the other text styles. Support Dynamic Type. Don't add a custom typeface. To show the name next to the mark, set it in SF Pro Semibold or Bold.

## Icon do's and don'ts

Do:
- Supply the full-bleed square 1024 artwork. iOS applies the corner mask itself.
- Keep the mark centered. It covers about 57% of the icon's width.
- Use the opaque master wherever a background is required, such as App Store Connect and press kits.

Don't:
- Add rounded corners, borders, drop shadows, transparency or text to the app icon.
- Recolor, rotate, stretch or rearrange the camera and arcs, or separate the arcs from the camera.
- Put the transparent mark on a busy photo or a mid-blue background. Use navy, black or a dark neutral.
- Use the mark as a status indicator in the UI. Use SF Symbols for that.

## Clear space and minimum size

- Around the mark, leave clear space at least equal to the height of the inner blue arc's gap, which is about 1/6 of the mark's height. Keep text and other graphics out of that space.
- The smallest in-app size for the mark is 32 pt. Below that, use an SF Symbol such as `video` or `web.camera`.
- At 40 px the icon still shows the arcs and the lens. Check small sizes after any change to the artwork.
