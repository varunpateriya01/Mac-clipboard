import Foundation

// Confined to the monitor's serial queue. Commit images before publishing
// the index, and unlink unreferenced files only after the atomic replacement.
final class ClipboardStore: @unchecked Sendable {
    struct Record: Codable {
        let id: UUID
        let date: Date
        let text: String?
        let image: String?
    }

    let folder: URL
    private let fm = FileManager.default
    private var index: URL { folder.appendingPathComponent("history.json") }
    private var saved = Set<UUID>()
    private(set) var items = [ClipboardItem]()
    private var readFailure: Error?

    init(folder: URL) { self.folder = folder }

    static let lifetime: TimeInterval = 24 * 60 * 60

    func expire(now: Date = Date()) throws {
        let count = items.count
        items.removeAll { now.timeIntervalSince($0.date) >= Self.lifetime }
        if items.count != count { try save() }
    }

    func load(now: Date = Date()) throws {
        guard fm.fileExists(atPath: index.path) else { return }
        let records: [Record]
        do {
            records = try JSONDecoder().decode([Record].self, from: Data(contentsOf: index))
        } catch {
            readFailure = error
            throw error
        }
        var seen = Set<UUID>()
        for record in records where items.count < 50 && seen.insert(record.id).inserted {
            guard now.timeIntervalSince(record.date) < Self.lifetime else { continue }
            let value: ClipboardItem.Value
            if let text = record.text {
                value = .text(text)
            } else {
                let name = record.id.uuidString + ".png"
                guard record.image == name,
                      let data = try? Data(contentsOf: folder.appendingPathComponent(name), options: .mappedIfSafe),
                      let picture = Picture(data: data) else { continue }
                saved.insert(record.id)
                value = .image(picture)
            }
            items.append(ClipboardItem(id: record.id, date: record.date, value: value))
        }
        try save()
    }

    func insert(_ value: ClipboardItem.Value, at date: Date) throws {
        try expire(now: date)
        guard items.first?.value.matches(value) != true else { return }
        items.insert(ClipboardItem(date: date, value: value), at: 0)
        if items.count > 50 { items.removeLast() }
        try save()
    }

    func remove(_ id: UUID?) throws {
        if let id { items.removeAll { $0.id == id } }
        else { items.removeAll(); readFailure = nil }
        try save()
    }

    private func save() throws {
        if let readFailure { throw readFailure }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        var active = Set<UUID>()
        let records = try items.map { item -> Record in
            switch item.value {
            case .text(let text):
                return Record(id: item.id, date: item.date, text: text, image: nil)
            case .image(let picture):
                let name = item.id.uuidString + ".png"
                let url = folder.appendingPathComponent(name)
                if !saved.contains(item.id) || !fm.fileExists(atPath: url.path) {
                    try picture.png.write(to: url, options: .atomic)
                }
                active.insert(item.id)
                return Record(id: item.id, date: item.date, text: nil, image: name)
            }
        }
        try JSONEncoder().encode(records).write(to: index, options: .atomic)
        saved = active
        for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where url.pathExtension == "png" {
            if let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
               !active.contains(id) { try fm.removeItem(at: url) }
        }
    }
}
