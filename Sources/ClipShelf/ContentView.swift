import ServiceManagement
import SwiftUI

@MainActor
struct ContentView: View {
    @ObservedObject var monitor: ClipboardMonitor
    @StateObject private var ui = MenuState()

    private var results: [ClipboardItem] {
        guard !ui.query.isEmpty else { return monitor.items }
        return monitor.items.filter {
            if case .text(let text) = $0.value {
                return text.localizedCaseInsensitiveContains(ui.query)
            }
            return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search clipboard", text: $ui.query).textFieldStyle(.plain)
                if !ui.query.isEmpty {
                    Button("Reset search", systemImage: "xmark.circle.fill") { ui.query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }.padding(14)
            Divider()
            if results.isEmpty {
                ContentUnavailableView(
                    ui.query.isEmpty ? "Clipboard history is empty" : "No matching text",
                    systemImage: ui.query.isEmpty ? "doc.on.clipboard" : "magnifyingglass",
                    description: Text(ui.query.isEmpty ? "Copy text or an image to get started." : "Try another search.")
                ).frame(maxHeight: .infinity)
            } else {
                TimelineView(.periodic(from: .now, by: 15)) { timeline in
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(results) { item in
                                card(item, now: timeline.date)
                            }
                        }.padding(8)
                    }
                }
            }
            Divider()
            if monitor.storageError {
                Text("History could not sync. Check storage or clear history to reset.").font(.caption).foregroundStyle(.orange)
            }
            if monitor.shortcutUnavailable {
                Text("⌥⌘V unavailable. Check shortcut conflicts.").font(.caption)
            }
            if !ui.notice.isEmpty { Text(ui.notice).font(.caption) }
            HStack {
                Toggle("Launch at Login", isOn: Binding(get: { ui.login }, set: { enabled in
                    Task { await ui.changeLogin(enabled) }
                })).toggleStyle(.checkbox).disabled(ui.busy)
                Spacer()
                Button("Clear All") { monitor.clear(); ui.query = ""; ui.feedback = "" }
                    .disabled(monitor.items.isEmpty && !monitor.storageError)
                Spacer()
                Text(ui.feedback).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { NSApp.keyWindow?.orderOut(nil) }
            }.padding(12)
        }
        .frame(width: 370, height: 460)
        .onAppear { ui.refresh() }
        .task(id: ui.event) {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { ui.feedback = "" }
        }
    }

    private func copyItem(_ item: ClipboardItem) {
        ui.feedback = monitor.copy(item) ? "Copied" : "Copy failed"
        ui.event = UUID()
    }

    private func card(_ item: ClipboardItem, now: Date) -> some View {
        HStack {
            Button {
                copyItem(item)
            } label: {
                HStack {
                    if case .image(let picture) = item.value {
                        Image(nsImage: picture.thumbnail).resizable().scaledToFit()
                            .frame(maxWidth: 80, maxHeight: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        switch item.value {
                        case .text(let text):
                            let preview = String(text.prefix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
                            HStack(alignment: .top) {
                                if let scheme = URL(string: preview)?.scheme?.lowercased(),
                                   ["http", "https"].contains(scheme) {
                                    Image(systemName: "link").foregroundStyle(.secondary)
                                }
                                Text(verbatim: preview.isEmpty ? "Whitespace" : preview)
                                    .lineLimit(3).multilineTextAlignment(.leading)
                            }
                        case .image(let picture):
                            Text(verbatim: "\(picture.width) × \(picture.height)")
                        }
                        Text(age(now.timeIntervalSince(item.date))).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.padding(10).contentShape(Rectangle())
            }
            Button("Copy") { copyItem(item) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("Copy this item to the clipboard")
            Button("Delete", systemImage: "trash") { monitor.delete(item) }
                .labelStyle(.iconOnly).padding(.trailing, 10)
                .opacity(ui.hovered == item.id ? 1 : 0)
                .allowsHitTesting(ui.hovered == item.id)
        }
        .buttonStyle(.plain)
        .background(.primary.opacity(ui.hovered == item.id ? 0.10 : 0.045), in: RoundedRectangle(cornerRadius: 9))
        .onHover { inside in
            if inside { ui.hovered = item.id }
            else if ui.hovered == item.id { ui.hovered = nil }
        }
        .contextMenu { Button("Delete", role: .destructive) { monitor.delete(item) } }
    }

    private func age(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "Just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        if minutes < 1440 { return "\(minutes / 60)h ago" }
        return "\(minutes / 1440)d ago"
    }
}

@MainActor
private final class MenuState: ObservableObject {
    @Published var login = false
    @Published var busy = false
    @Published var notice = ""

    func refresh() {
        let status = SMAppService.mainApp.status
        login = status == .enabled || status == .requiresApproval
        notice = status == .requiresApproval ? "Approve ClipShelf in System Settings → Login Items." : (LoginStartup.failure ?? "")
    }

    func changeLogin(_ enabled: Bool) async {
        busy = true
        defer { busy = false }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try await SMAppService.mainApp.unregister() }
            UserDefaults.standard.set(true, forKey: LoginStartup.key)
            LoginStartup.failure = nil
            refresh()
        } catch {
            refresh()
            notice = error.localizedDescription
        }
    }

    @Published var query = ""
    @Published var hovered: UUID?
    @Published var feedback = ""
    @Published var event = UUID()

}
