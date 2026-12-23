import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

public struct ClipboardItem: Identifiable {
    public var id: UUID
    public var date: Date
    public var isPinned: Bool
    public var sourceApp: String?
    public let value: Value

    public init(id: UUID = UUID(), date: Date, isPinned: Bool = false, sourceApp: String? = nil, value: Value) {
        self.id = id
        self.date = date
        self.isPinned = isPinned
        self.sourceApp = sourceApp
        self.value = value
    }

    public enum Kind: String, CaseIterable {
        case all = "All"
        case pinned = "Pinned"
        case text = "Text"
        case links = "Links"
        case images = "Images"
        case files = "Files"
    }

    public var matchesFilter: (Kind) -> Bool {
        { kind in
            switch kind {
            case .all: return true
            case .pinned: return isPinned
            case .text:
                if case .text = value { return !isLink }
                return false
            case .links: return isLink
            case .images:
                if case .image = value { return true }
                return false
            case .files:
                if case .files = value { return true }
                return false
            }
        }
    }

    public var isLink: Bool {
        guard case .text(let raw) = value else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else { return false }
        return true
    }

    public var hexColor: NSColor? {
        guard case .text(let raw) = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let hex = String(trimmed.dropFirst())
        guard hex.count == 6, let val = UInt32(hex, radix: 16) else { return nil }
        return NSColor(
            srgbRed: CGFloat((val >> 16) & 0xFF) / 255.0,
            green: CGFloat((val >> 8) & 0xFF) / 255.0,
            blue: CGFloat(val & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    public enum Value {
        case text(String)
        case image(Picture)
        case files([URL])

        public func matches(_ other: Value) -> Bool {
            switch (self, other) {
            case let (.text(a), .text(b)):
                return a.utf8.elementsEqual(b.utf8)
            case let (.image(a), .image(b)):
                return a.contentHash == b.contentHash && a.byteCount == b.byteCount
            case let (.files(a), .files(b)):
                return a.map(\.path) == b.map(\.path)
            default:
                return false
            }
        }
    }
}

/// Lightweight image representation: stores only metadata, SHA-256 hash,
/// and a small thumbnail in memory. Full PNG bytes are written once to disk
/// and read lazily only when the user copies or opens a full preview.
public struct Picture {
    public let width: Int
    public let height: Int
    public let byteCount: Int
    public let contentHash: String
    public let thumbnail: NSImage
    private let pendingPNG: Data?

    public init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 160,
                  kCGImageSourceShouldCache: false
              ] as CFDictionary) else { return nil }

        let encodedPNG: Data
        if CGImageSourceGetType(source) == UTType.png.identifier as CFString {
            encodedPNG = data
        } else {
            let buffer = NSMutableData()
            guard let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let destination = CGImageDestinationCreateWithData(
                      buffer, UTType.png.identifier as CFString, 1, nil
                  ) else { return nil }
            CGImageDestinationAddImage(destination, pixels, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            encodedPNG = buffer as Data
        }

        width = w
        height = h
        byteCount = encodedPNG.count
        contentHash = Self.sha256(encodedPNG)
        thumbnail = NSImage(cgImage: preview, size: .zero)
        pendingPNG = encodedPNG
    }

    public init?(fileURL: URL, width: Int? = nil, height: Int? = nil, byteCount: Int? = nil, contentHash: String? = nil) {
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = width ?? (properties[kCGImagePropertyPixelWidth] as? Int),
              let h = height ?? (properties[kCGImagePropertyPixelHeight] as? Int),
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 160,
                  kCGImageSourceShouldCache: false
              ] as CFDictionary) else { return nil }

        let resolvedBytes: Int
        let resolvedHash: String
        if let byteCount, let contentHash {
            resolvedBytes = byteCount
            resolvedHash = contentHash
        } else if let mapped = try? Data(contentsOf: fileURL, options: .mappedIfSafe) {
            resolvedBytes = mapped.count
            resolvedHash = Self.sha256(mapped)
        } else {
            return nil
        }

        self.width = w
        self.height = h
        self.byteCount = resolvedBytes
        self.contentHash = resolvedHash
        self.thumbnail = NSImage(cgImage: preview, size: .zero)
        self.pendingPNG = nil
    }

    public func loadPNG(from folder: URL, id: UUID) -> Data? {
        if let pendingPNG { return pendingPNG }
        let fileURL = folder.appendingPathComponent(id.uuidString + ".png")
        return try? Data(contentsOf: fileURL, options: .mappedIfSafe)
    }

    public func materializedWithoutPending() -> Picture {
        Picture(width: width, height: height, byteCount: byteCount, contentHash: contentHash, thumbnail: thumbnail)
    }

    private init(width: Int, height: Int, byteCount: Int, contentHash: String, thumbnail: NSImage) {
        self.width = width
        self.height = height
        self.byteCount = byteCount
        self.contentHash = contentHash
        self.thumbnail = thumbnail
        self.pendingPNG = nil
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
