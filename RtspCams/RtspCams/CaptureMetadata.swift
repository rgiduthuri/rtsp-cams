// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import Foundation
import AVFoundation
import ImageIO

// Camera information embedded in saved captures. The address never includes
// the username or password (Photos can sync and share captures).
struct CaptureMetadata {
    let cameraName: String
    let address: String?

    init(cameraName: String, url: URL?) {
        self.cameraName = cameraName
        address = url.flatMap(StreamAddress.shareable)
    }

    // Camera information only (Photos shows Make/Model as the capture's camera);
    // no title, description or caption fields.
    var videoItems: [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
        var items = [item(.quickTimeMetadataMake, cameraName), item(.quickTimeMetadataSoftware, "RTSP Cams")]
        if let address {
            items.append(item(.quickTimeMetadataModel, address))
        }
        return items
    }

    var imageProperties: [CFString: Any] {
        var tiff: [CFString: Any] = [kCGImagePropertyTIFFMake: cameraName, kCGImagePropertyTIFFSoftware: "RTSP Cams"]
        if let address { tiff[kCGImagePropertyTIFFModel] = address }
        return [kCGImagePropertyTIFFDictionary: tiff]
    }
}
