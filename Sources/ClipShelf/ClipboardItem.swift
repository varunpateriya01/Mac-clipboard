import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ClipboardItem: Identifiable {
    var id: UUID = UUID()
    let date: Date
    let value: Value

    enum Value {
        case text(String)
        case image(Picture)

        func matches(_ other: Value) -> Bool {
            switch (self, other) {
            case let (.text(a), .text(b)): return a.utf8.elementsEqual(b.utf8)
            case let (.image(a), .image(b)): return a.png == b.png
            default: return false
            }
        }
    }
}

struct Picture {
    let png: Data
    let thumbnail: NSImage
    let width: Int
    let height: Int

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 160
              ] as CFDictionary) else { return nil }

        if CGImageSourceGetType(source) == UTType.png.identifier as CFString {
            png = data
        } else {
            let buffer = NSMutableData()
            guard let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let destination = CGImageDestinationCreateWithData(
                    buffer, UTType.png.identifier as CFString, 1, nil
                  ) else { return nil }
            CGImageDestinationAddImage(destination, pixels, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            png = buffer as Data
        }
        width = w
        height = h
        thumbnail = NSImage(cgImage: preview, size: .zero)
    }
}
