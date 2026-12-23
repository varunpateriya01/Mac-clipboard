import Foundation

// Confined to the monitor's serial queue. Images are persisted atomically
// before updating history.json; unreferenced PNGs are cleaned up afterward.
public final class ClipboardStore: @unchecked Sendable {
    public struct Record: Codable {
        public let id: UUID
        public let date: Date
        public let text: String?
        public let image: String?
        public let files: [String]?
        public let isPinned: Bool?
        public let sourceApp: String?
        public let imageWidth: Int?
        public let imageHeight: Int?
        public let imageBytes: Int?
        public let imageHash: String?
    }

    public static let defaultMaxItems = 50
    public static let defaultLifetime: TimeInterval = 24 * 60 * 60

    public let folder: URL
    public var maxItems: Int = defaultMaxItems
    public var lifetime: TimeInterval? = defaultLifetime

    private let fm = FileManager.default
    private var index: URL { folder.appendingPathComponent("history.json") }
    private var saved = Set<UUID>()
    public private(set) var items = [ClipboardItem]()
    private var readFailure: Error?

    public init(folder: URL) { self.folder = folder }

    public func migrateLegacyFolderIfNeeded(from legacyFolder: URL) {
        guard !fm.fileExists(atPath: index.path),
              fm.fileExists(atPath: legacyFolder.appendingPathComponent("history.json").path) else { return }
        do {
            try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: legacyFolder, to: folder)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        } catch {
            // Non-fatal: ClipShelf starts fresh if migration fails.
        }
    }

    private func isExpired(_ item: ClipboardItem, now: Date) -> Bool {
        guard !item.isPinned, let lifetime else { return false }
        return now.timeIntervalSince(item.date) >= lifetime
    }

    public func expire(now: Date = Date()) throws {
        let count = items.count
        items.removeAll { isExpired($0, now: now) }
        if items.count != count { try save() }
    }

    public func load(now: Date = Date()) throws {
        guard fm.fileExists(atPath: index.path) else { return }
        let records: [Record]
        do {
            records = try JSONDecoder().decode([Record].self, from: Data(contentsOf: index))
        } catch {
            readFailure = error
            throw error
        }

        var seen = Set<UUID>()
        var dirty = false
        for record in records {
            guard seen.insert(record.id).inserted else { dirty = true; continue }
            let pinned = record.isPinned ?? false
            if !pinned, let lifetime, now.timeIntervalSince(record.date) >= lifetime {
                dirty = true
                continue
            }
            if !pinned && unpinnedCount() >= maxItems {
                dirty = true
                continue
            }

            let value: ClipboardItem.Value
            if let text = record.text {
                value = .text(text)
            } else if let filePaths = record.files, !filePaths.isEmpty {
                value = .files(filePaths.map { URL(fileURLWithPath: $0) })
            } else {
                let name = record.id.uuidString + ".png"
                let fileURL = folder.appendingPathComponent(name)
                guard record.image == name,
                      let picture = Picture(
                          fileURL: fileURL,
                          width: record.imageWidth,
                          height: record.imageHeight,
                          byteCount: record.imageBytes,
                          contentHash: record.imageHash
                      ) else {
                    dirty = true
                    continue
                }
                saved.insert(record.id)
                value = .image(picture)
            }
            items.append(ClipboardItem(
                id: record.id,
                date: record.date,
                isPinned: pinned,
                sourceApp: record.sourceApp,
                value: value
            ))
        }
        // Only write back on load if expired/corrupt entries were pruned (saves disk I/O & energy).
        if dirty { try save() }
    }

    private func unpinnedCount() -> Int {
        items.reduce(0) { $0 + ($1.isPinned ? 0 : 1) }
    }

    public func insert(_ value: ClipboardItem.Value, at date: Date, sourceApp: String? = nil) throws {
        let countBeforeExpiry = items.count
        items.removeAll { isExpired($0, now: date) }
        if let existingIndex = items.firstIndex(where: { $0.value.matches(value) }) {
            if existingIndex == 0 {
                if items.count != countBeforeExpiry { try save() }
                return
            }
            var existing = items.remove(at: existingIndex)
            existing.date = date
            if let sourceApp { existing.sourceApp = sourceApp }
            insertOrdered(existing)
            try save()
            return
        }

        let newItem = ClipboardItem(date: date, isPinned: false, sourceApp: sourceApp, value: value)
        insertOrdered(newItem)
        trimOverflow()
        try save()
    }

    private func insertOrdered(_ item: ClipboardItem) {
        if item.isPinned {
            items.insert(item, at: 0)
        } else {
            let firstUnpinned = items.firstIndex(where: { !$0.isPinned }) ?? items.endIndex
            items.insert(item, at: firstUnpinned)
        }
    }

    private func trimOverflow() {
        while unpinnedCount() > maxItems {
            if let lastUnpinned = items.lastIndex(where: { !$0.isPinned }) {
                items.remove(at: lastUnpinned)
            } else {
                break
            }
        }
    }

    public func setLimits(maxItems: Int, lifetime: TimeInterval?) throws {
        self.maxItems = max(10, maxItems)
        self.lifetime = lifetime
        let before = items.count
        let now = Date()
        items.removeAll { isExpired($0, now: now) }
        trimOverflow()
        if items.count != before { try save() }
    }

    public func togglePin(_ id: UUID) throws {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: idx)
        item.isPinned.toggle()
        insertOrdered(item)
        trimOverflow()
        try save()
    }

    public func promote(_ id: UUID, now: Date = Date()) throws {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: idx)
        item.date = now
        insertOrdered(item)
        try save()
    }

    public func remove(_ id: UUID?, includePinned: Bool = false) throws {
        if let id {
            items.removeAll { $0.id == id }
        } else if includePinned {
            items.removeAll()
            readFailure = nil
        } else {
            items.removeAll { !$0.isPinned }
            readFailure = nil
        }
        try save()
    }

    public func loadImageData(for item: ClipboardItem) -> Data? {
        guard case .image(let picture) = item.value else { return nil }
        return picture.loadPNG(from: folder, id: item.id)
    }

    private func save() throws {
        if let readFailure { throw readFailure }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        var active = Set<UUID>()
        var updatedItems = [ClipboardItem]()
        updatedItems.reserveCapacity(items.count)

        let records = try items.map { item -> Record in
            switch item.value {
            case .text(let text):
                updatedItems.append(item)
                return Record(
                    id: item.id, date: item.date, text: text, image: nil, files: nil,
                    isPinned: item.isPinned, sourceApp: item.sourceApp,
                    imageWidth: nil, imageHeight: nil, imageBytes: nil, imageHash: nil
                )
            case .files(let urls):
                updatedItems.append(item)
                return Record(
                    id: item.id, date: item.date, text: nil, image: nil, files: urls.map(\.path),
                    isPinned: item.isPinned, sourceApp: item.sourceApp,
                    imageWidth: nil, imageHeight: nil, imageBytes: nil, imageHash: nil
                )
            case .image(let picture):
                let name = item.id.uuidString + ".png"
                let url = folder.appendingPathComponent(name)
                if !saved.contains(item.id) || !fm.fileExists(atPath: url.path) {
                    if let data = picture.loadPNG(from: folder, id: item.id) {
                        try data.write(to: url, options: .atomic)
                        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    }
                }
                active.insert(item.id)
                updatedItems.append(ClipboardItem(
                    id: item.id,
                    date: item.date,
                    isPinned: item.isPinned,
                    sourceApp: item.sourceApp,
                    value: .image(picture.materializedWithoutPending())
                ))
                return Record(
                    id: item.id, date: item.date, text: nil, image: name, files: nil,
                    isPinned: item.isPinned, sourceApp: item.sourceApp,
                    imageWidth: picture.width, imageHeight: picture.height,
                    imageBytes: picture.byteCount, imageHash: picture.contentHash
                )
            }
        }
        let encoded = try JSONEncoder().encode(records)
        try encoded.write(to: index, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
        items = updatedItems
        saved = active

        for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where url.pathExtension == "png" {
            if let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
               !active.contains(id) {
                try? fm.removeItem(at: url)
            }
        }
    }
}
