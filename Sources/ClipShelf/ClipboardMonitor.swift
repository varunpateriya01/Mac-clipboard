import AppKit
import Combine

@MainActor
final class ClipboardMonitor: ObservableObject {
    @Published private(set) var items: [ClipboardItem] = []
    private let board: NSPasteboard
    private var lastCount: Int
    private var timer: Timer?
    private let processing = DispatchQueue(label: "ClipShelf.images", qos: .userInitiated)
    private let store: ClipboardStore
    @Published private(set) var storageError = false
    @Published var shortcutUnavailable = false

    private func update(_ operation: @escaping (ClipboardStore) throws -> Void) {
        processing.async { [weak self, store] in
            autoreleasepool {
                let failed: Bool
                do { try operation(store); failed = false }
                catch { failed = true }
                let snapshot = store.items
                DispatchQueue.main.async { [weak self] in
                    self?.items = snapshot
                    self?.storageError = failed
                }
            }
        }
    }

    func flush() { processing.sync {} }

    init(board: NSPasteboard = .general, startTimer: Bool = true,
         folder: URL = URL.applicationSupportDirectory.appendingPathComponent("SimpleClipboard")) {
        store = ClipboardStore(folder: folder)
        self.board = board
        lastCount = board.changeCount
        update { try $0.load() }
        guard startTimer else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    deinit { timer?.invalidate() }

    func poll() {
        let now = Date()
        if items.contains(where: { now.timeIntervalSince($0.date) >= ClipboardStore.lifetime }) {
            update { try $0.expire() }
        }
        let count = board.changeCount
        guard count != lastCount else { return }
        let types = board.types ?? []
        let png = types.contains(.png) ? board.data(forType: .png) : nil
        let tiff = png == nil && types.contains(.tiff) ? board.data(forType: .tiff) : nil
        let string = types.contains(.fileURL) ? nil :
            (board.string(forType: .string) ?? board.string(forType: .URL))
        guard count == board.changeCount else { return }
        lastCount = count

        // Queue text too so conversion time cannot reorder the history.
        update { [date = Date()] store in
            if let bytes = png ?? tiff, let picture = Picture(data: bytes) {
                try store.insert(.image(picture), at: date)
            } else if let string, !string.isEmpty {
                try store.insert(.text(string), at: date)
            }
        }
    }

    func copy(_ item: ClipboardItem) -> Bool {
        poll()
        board.clearContents()
        let success: Bool
        switch item.value {
        case .text(let text): success = board.setString(text, forType: .string)
        case .image(let picture): success = board.setData(picture.png, forType: .png)
        }
        lastCount = board.changeCount
        return success
    }

    func delete(_ item: ClipboardItem) {
        update { try $0.remove(item.id) }
    }

    func clear() {
        lastCount = board.changeCount
        update { try $0.remove(nil) }
    }
}
