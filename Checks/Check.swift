import AppKit
import Foundation

@main
struct Check {
    private static func makeSampleTIFF(width: Int = 320, height: Int = 240) -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let tiff = rep.tiffRepresentation else {
            fatalError("Could not build sample TIFF image")
        }
        return tiff
    }

    @MainActor
    static func main() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        // 1. Deduplication, 50-item limit, and promotion on re-copy
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Check1-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let monitor = ClipboardMonitor(board: board, startTimer: false, folder: folder)

            func put(_ text: String) {
                board.clearContents()
                precondition(board.setString(text, forType: .string))
                monitor.poll()
            }

            for i in 0...55 { put(String(i)) }
            put("55")
            monitor.flush()
            precondition(monitor.items.count == 50)
            precondition(monitor.items.first?.value.matches(.text("55")) == true)
            precondition(monitor.items.last?.value.matches(.text("6")) == true)

            let older = monitor.items[10]
            precondition(monitor.copy(older, promote: true))
            monitor.flush()
            precondition(monitor.items.first?.id == older.id)
        }

        // 2. Concealed & transient password-manager pasteboard filtering
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Check2-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let monitor = ClipboardMonitor(board: board, startTimer: false, folder: folder)

            board.clearContents()
            board.setString("secret_password", forType: .string)
            board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            monitor.poll()
            monitor.flush()
            precondition(monitor.items.isEmpty)

            board.clearContents()
            board.setString("transient_otp", forType: .string)
            board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            monitor.poll()
            monitor.flush()
            precondition(monitor.items.isEmpty)

            board.clearContents()
            board.setString("regular_text", forType: .string)
            monitor.poll()
            monitor.flush()
            precondition(monitor.items.count == 1)
        }

        // 3. Lazy image storage, reload, copy, and disk cleanup
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Check3-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let monitor = ClipboardMonitor(board: board, startTimer: false, folder: folder)

            board.clearContents()
            board.setData(makeSampleTIFF(), forType: .tiff)
            monitor.poll()
            monitor.flush()
            precondition(monitor.items.count == 1)
            guard let item = monitor.items.first, case .image(let pic) = item.value else { fatalError() }
            precondition(pic.width == 320 && pic.height == 240 && pic.thumbnail.size.width <= 160)

            let pngPath = folder.appendingPathComponent(item.id.uuidString + ".png")
            precondition(FileManager.default.fileExists(atPath: pngPath.path))

            let reloaded = ClipboardStore(folder: folder)
            try reloaded.load()
            precondition(reloaded.items.count == 1)
            precondition(reloaded.loadImageData(for: reloaded.items[0]) != nil)

            precondition(monitor.copy(item))
            precondition(board.data(forType: .png) != nil)

            monitor.delete(item)
            monitor.flush()
            precondition(!FileManager.default.fileExists(atPath: pngPath.path))
        }

        // 4. Pinning survives expiration, overflow, and unpinned Clear
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Check4-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = ClipboardStore(folder: folder)
            try store.insert(.text("pinned_snippet"), at: Date().addingTimeInterval(-90_000))
            let pinnedID = store.items[0].id
            try store.togglePin(pinnedID)

            for i in 0..<55 { try store.insert(.text("item_\(i)"), at: Date()) }
            try store.expire(now: Date())
            precondition(store.items.contains(where: { $0.id == pinnedID }))

            try store.remove(nil, includePinned: false)
            precondition(store.items.count == 1 && store.items.first?.id == pinnedID)

            try store.remove(nil, includePinned: true)
            precondition(store.items.isEmpty)
        }

        // 5. File URLs, plain-text path copy, links, and hex color detection
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Check5-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let demoFile = folder.appendingPathComponent("demo.txt")
            try "hello".write(to: demoFile, atomically: true, encoding: .utf8)

            let monitor = ClipboardMonitor(board: board, startTimer: false, folder: folder)
            board.clearContents()
            board.writeObjects([demoFile as NSURL])
            monitor.poll()
            monitor.flush()
            guard case .files(let urls) = monitor.items.first?.value else { fatalError() }
            precondition(urls.map(\.lastPathComponent) == ["demo.txt"])
            precondition(monitor.copy(monitor.items[0], asPlainText: true))
            precondition(board.string(forType: .string) == demoFile.path)

            precondition(ClipboardItem(date: Date(), value: .text("https://github.com/varunpateriya01/Mac-clipboard")).isLink)
            precondition(ClipboardItem(date: Date(), value: .text("#76F7B2")).hexColor != nil)
            precondition(ClipboardItem(date: Date(), value: .text("123456")).hexColor == nil)
        }

        // 6. Legacy SimpleClipboard -> ClipShelf folder migration
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Check6-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let legacy = root.appendingPathComponent("SimpleClipboard")
            let modern = root.appendingPathComponent("ClipShelf")

            let legacyStore = ClipboardStore(folder: legacy)
            try legacyStore.insert(.text("migrated_note"), at: Date())

            let modernStore = ClipboardStore(folder: modern)
            modernStore.migrateLegacyFolderIfNeeded(from: legacy)
            try modernStore.load()
            precondition(modernStore.items.count == 1 && modernStore.items[0].value.matches(.text("migrated_note")))
        }

        // 7. Pause monitoring stops timer cleanly
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Check7-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let monitor = ClipboardMonitor(board: board, startTimer: true, folder: folder)
            monitor.isPaused = true
            board.clearContents()
            board.setString("ignored_while_paused", forType: .string)
            monitor.poll()
            monitor.flush()
            precondition(monitor.items.isEmpty)
        }

        print("PASS (all 7 ClipShelf check suites passed)")
    }
}
