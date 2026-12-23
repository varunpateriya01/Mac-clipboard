import AppKit
import ApplicationServices
import ClipShelfCore
import ServiceManagement
import SwiftUI

@MainActor
struct ContentView: View {
    @ObservedObject var monitor: ClipboardMonitor
    @ObservedObject var ui: MenuState
    @ObservedObject var updater: AppUpdater
    var onClose: () -> Void = { NSApp.keyWindow?.orderOut(nil) }
    var onPaste: () -> Bool = { false }
    var onRequestAccessibility: () -> Void = {}
    var onRequestAllApps: () -> Void = {}
    var onOpenLoginItems: () -> Void = {}
    var onRevealApp: () -> Void = {}

    private var results: [ClipboardItem] {
        let filteredByKind = monitor.items.filter { $0.matchesFilter(ui.filter) }
        let query = ui.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return filteredByKind }
        return filteredByKind.filter { item in
            if let source = item.sourceApp, source.localizedCaseInsensitiveContains(query) {
                return true
            }
            switch item.value {
            case .text(let text):
                return text.localizedCaseInsensitiveContains(query)
            case .image(let picture):
                return "image screenshot png \(picture.width)x\(picture.height)"
                    .localizedCaseInsensitiveContains(query)
            case .files(let urls):
                return urls.contains {
                    $0.lastPathComponent.localizedCaseInsensitiveContains(query) ||
                    $0.path.localizedCaseInsensitiveContains(query)
                }
            }
        }
    }

    private var selectedItem: ClipboardItem? {
        if let selectedID = ui.selectedID, let match = results.first(where: { $0.id == selectedID }) {
            return match
        }
        return results.first
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                headerBar
                Divider()
                if !ui.hasCompletedSetup {
                    firstRunOnboardingView
                } else if let previewItem = ui.previewItem {
                    inlinePreviewView(for: previewItem)
                } else if ui.showSettings {
                    inlineSettingsView
                } else {
                    searchAndFilterBar
                    Divider()
                    contentList
                    Divider()
                    statusBanners
                    footerBar
                }
            }

            if ui.showClearConfirm {
                clearConfirmationOverlay
            }

            if !ui.feedback.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(ui.feedback)
                        .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                .padding(.bottom, 52)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(false)
            }
        }
        .frame(minWidth: 360, idealWidth: 410, maxWidth: 640, minHeight: 420, idealHeight: 520, maxHeight: 780)
        .background(.ultraThinMaterial)
        .animation(.easeOut(duration: 0.14), value: ui.feedback)
        .onAppear {
            ui.isVisible = true
            monitor.setWindowVisible(true)
            ui.refresh()
            ui.syncSettings(to: monitor)
            monitor.expireIfNeeded()
            updater.checkForUpdates()
            if ui.pastePermissionGranted {
                ui.needsAccessibilityPrompt = false
                if ui.notice.contains("Accessibility") { ui.notice = "" }
            }
            if ui.selectedID == nil { ui.selectedID = results.first?.id }
            ui.focusRequest = UUID()
            installKeyMonitor()
        }
        .onDisappear {
            ui.isVisible = false
            monitor.setWindowVisible(false)
            ui.dismissOverlays()
            removeKeyMonitor()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            ui.refresh()
            if ui.pastePermissionGranted {
                ui.needsAccessibilityPrompt = false
            }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.accessibility.api"))) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                ui.refresh()
                if ui.pastePermissionGranted {
                    ui.needsAccessibilityPrompt = false
                }
            }
        }
        .onChange(of: ui.focusRequest) { _, _ in
            ui.isVisible = true
            monitor.setWindowVisible(true)
            ui.refresh()
            if ui.pastePermissionGranted {
                ui.needsAccessibilityPrompt = false
                if ui.notice.contains("Accessibility") { ui.notice = "" }
            }
            installKeyMonitor()
            if ui.selectedID == nil { ui.selectedID = results.first?.id }
        }
        .onChange(of: results.map(\.id)) { _, ids in
            if let current = ui.selectedID, ids.contains(current) { return }
            ui.selectedID = ids.first
        }
        .task(id: ui.event) {
            guard !ui.feedback.isEmpty else { return }
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { ui.feedback = "" }
        }
    }

    private func installKeyMonitor() {
        ui.installKeyMonitor { event in
            guard ui.isVisible else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // Esc closes overlays first, then clears search, then closes popup.
            if event.keyCode == 53 {
                if ui.showClearConfirm {
                    ui.showClearConfirm = false
                    return nil
                }
                if ui.previewItem != nil {
                    ui.closePreview()
                    return nil
                }
                if ui.showSettings {
                    ui.showSettings = false
                    return nil
                }
                if !ui.query.isEmpty {
                    ui.query = ""
                    return nil
                }
                onClose()
                return nil
            }

            // Skip list shortcuts while onboarding, settings, or confirm overlay is open.
            if !ui.hasCompletedSetup || ui.showSettings || ui.showClearConfirm {
                return event
            }

            if ui.previewItem != nil {
                if event.keyCode == 36, let item = ui.previewItem {
                    activateItem(item)
                    return nil
                }
                return event
            }

            // ⌘1 - ⌘9 quick paste
            if mods == .command, let chars = event.charactersIgnoringModifiers,
               let digit = Int(chars), digit >= 1 && digit <= results.count {
                activateItem(results[digit - 1])
                return nil
            }

            // ⌘P pin/unpin selected item
            if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "p",
               let item = selectedItem {
                monitor.togglePin(item)
                return nil
            }

            // ⌘⌫ delete selected item
            if mods == .command, event.keyCode == 51, let item = selectedItem {
                monitor.delete(item)
                return nil
            }

            // ↑ / ↓ / Return when focus is not already handled by SearchTextField
            if event.keyCode == 126 {
                moveSelection(by: -1)
                return nil
            }
            if event.keyCode == 125 {
                moveSelection(by: 1)
                return nil
            }
            if event.keyCode == 36, let item = selectedItem {
                activateItem(item)
                return nil
            }

            return event
        }
    }

    private func removeKeyMonitor() {
        ui.removeKeyMonitor()
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                Text("ClipShelf")
                    .font(.headline)
                Text("\(monitor.items.count)/\(ui.maxItems) saved · \(ui.retentionLabel)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if updater.updateAvailable {
                Button {
                    updater.installUpdate()
                } label: {
                    Label(updater.isUpdating ? "Updating..." : "Update", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(updater.isUpdating)
                .help("Pull latest code from GitHub and relaunch ClipShelf")
            }

            if ui.hasCompletedSetup {
                Button {
                    if !ui.autoPaste {
                        ui.refresh()
                        if ui.pastePermissionGranted {
                            ui.autoPaste = true
                            ui.needsAccessibilityPrompt = false
                            ui.feedback = "Auto-Paste ON ✓"
                            ui.event = UUID()
                        } else {
                            ui.showSettings = false
                            ui.hasCompletedSetup = false
                        }
                    } else if !ui.pastePermissionGranted {
                        ui.needsAccessibilityPrompt = true
                    } else {
                        ui.showSettings.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 6, height: 6)
                        Text(statusPillLabel)
                            .font(.caption2.weight(.medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(!ui.autoPaste ? "Click to enable Auto-Paste" : "Paste mode status")
            }

            Button {
                if ui.previewItem != nil {
                    ui.closePreview()
                }
                ui.showSettings.toggle()
            } label: {
                Image(systemName: ui.showSettings ? "xmark" : "gearshape")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!ui.hasCompletedSetup)
            .help(ui.showSettings ? "Close settings" : "ClipShelf settings")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var statusDotColor: Color {
        if !ui.autoPaste { return .secondary }
        return ui.pastePermissionGranted ? .green : .orange
    }

    private var statusPillLabel: String {
        if !ui.autoPaste { return "Copy Only" }
        return ui.pastePermissionGranted ? "Auto-Paste" : "Setup Paste"
    }

    private var searchAndFilterBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                SearchTextField(
                    text: $ui.query,
                    placeholder: "Search text, links, files, or app...",
                    focusTrigger: ui.focusRequest
                )
                .frame(height: 20)
                if !ui.query.isEmpty {
                    Button("Reset search", systemImage: "xmark.circle.fill") { ui.query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ClipboardItem.Kind.allCases, id: \.self) { kind in
                        let active = ui.filter == kind
                        Button {
                            ui.filter = kind
                        } label: {
                            Text(kind.rawValue)
                                .font(.caption.weight(active ? .semibold : .regular))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    active ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.05),
                                    in: Capsule()
                                )
                                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var contentList: some View {
        if results.isEmpty {
            ContentUnavailableView(
                emptyTitle,
                systemImage: emptyIcon,
                description: Text(emptyDescription)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if ui.isVisible {
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                listScrollView(now: timeline.date)
            }
        } else {
            listScrollView(now: Date())
        }
    }

    private func listScrollView(now: Date) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                        card(item, index: index, now: now)
                            .id(item.id)
                    }
                    if results.count <= 3 && ui.query.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Quick Tips")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text("• Click an item (or press ↩ / ⌘1–9) to paste repeatedly; press Esc or click outside to close.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text("• Click 👁 to preview full text/images, or 📌 (⌘P) to pin items.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.top, 4)
                    }
                }
                .padding(8)
            }
            .onChange(of: ui.selectedID) { _, id in
                if let id {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var statusBanners: some View {
        if !updater.errorMessage.isEmpty {
            Text(updater.errorMessage)
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.horizontal, 12)
                .padding(.top, 4)
        }
        if !updater.statusMessage.isEmpty && updater.isUpdating {
            Text(updater.statusMessage)
                .font(.caption)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 12)
                .padding(.top, 4)
        } else if updater.updateAvailable && updater.errorMessage.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("New update ready (\(String(updater.remoteCommit.prefix(7)))).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Update Now") {
                    updater.installUpdate()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
        if monitor.storageError {
            Text("History could not sync. Check storage or clear history to reset.")
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.horizontal, 12)
                .padding(.top, 6)
        }
        if monitor.shortcutUnavailable {
            Text("⌥⌘V unavailable. Check shortcut conflicts.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 4)
        }
        if ui.needsAccessibilityPrompt {
            VStack(alignment: .leading, spacing: 6) {
                Text("Copied! Allow ClipShelf to auto-paste:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(PastePermission.supportsPerTargetControl
                     ? "Click Open Settings -> ClipShelf -> (+) -> Override System Protections (for all apps), or set this app to Always."
                     : "1. Click Open Settings -> turn ClipShelf ON.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if PastePermission.supportsPerTargetControl && !ui.allAppsPasteAllowed {
                        Button("Allow All Apps") { onRequestAllApps() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        Button("Open Settings") { onRequestAccessibility() }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    } else {
                        Button("Open Settings") { onRequestAccessibility() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                    Button("Show App") { onRevealApp() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Spacer()
                    Button("Copy Only") {
                        ui.autoPaste = false
                        ui.needsAccessibilityPrompt = false
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.orange.opacity(0.25), lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.top, 6)
        } else if !ui.notice.isEmpty {
            Text(ui.notice)
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.horizontal, 12)
                .padding(.top, 4)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text("↑↓ · ↩ paste · ⌘1–9 · ⌘P pin")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            Button("Clear") { ui.showClearConfirm = true }
                .disabled(monitor.items.isEmpty && !monitor.storageError)

            Button("Close") { onClose() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func inlinePreviewView(for initialItem: ClipboardItem) -> some View {
        let item = monitor.items.first(where: { $0.id == initialItem.id }) ?? initialItem

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    ui.closePreview()
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text(item.sourceApp ?? "Preview")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Spacer()

                Button {
                    monitor.togglePin(item)
                } label: {
                    Label(item.isPinned ? "Unpin" : "Pin", systemImage: item.isPinned ? "pin.fill" : "pin")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            Divider()

            ScrollView {
                switch item.value {
                case .text(let text):
                    Text(verbatim: text)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                case .image(let picture):
                    VStack(spacing: 10) {
                        if let fullImage = ui.previewImage ?? picture.thumbnail as NSImage? {
                            Image(nsImage: fullImage)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 310)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(picture.byteCount), countStyle: .file)
                        Text("\(picture.width) × \(picture.height) · \(sizeStr)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity)
                case .files(let urls):
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(urls, id: \.path) { url in
                            Text(verbatim: url.path)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
            }

            Divider()

            HStack {
                if case .files = item.value {
                    Button("Copy Paths") {
                        copyItem(item, asPlainText: true)
                        ui.closePreview()
                    }
                    .buttonStyle(.bordered)
                }
                Button("Copy") {
                    copyItem(item)
                    ui.closePreview()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Paste into App") {
                    activateItem(item)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var inlineSettingsView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("ClipShelf Preferences")
                    .font(.headline)
                Spacer()
                Button("Done") { ui.showSettings = false }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }

            Form {
                Picker("History limit", selection: $ui.maxItems) {
                    Text("50 items").tag(50)
                    Text("100 items").tag(100)
                    Text("250 items").tag(250)
                }

                Picker("Auto-expire", selection: $ui.retentionHours) {
                    Text("24 hours").tag(24)
                    Text("7 days").tag(168)
                    Text("Never").tag(0)
                }

                Toggle("Paste directly on click", isOn: $ui.autoPaste)
                Toggle("Close popup after copy / paste", isOn: $ui.closeOnCopy)
                Toggle("Move copied item to top", isOn: $ui.promoteOnCopy)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            if ui.autoPaste {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(ui.allAppsPasteAllowed
                             ? "Auto-paste: Ready (All Apps)"
                             : (ui.pastePermissionGranted ? "Auto-paste: Per-App" : "Auto-paste permission needed"))
                            .font(.caption)
                            .foregroundStyle(ui.allAppsPasteAllowed ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
                        Spacer()
                        if PastePermission.supportsPerTargetControl && !ui.allAppsPasteAllowed {
                            Button("Allow All Apps") { onRequestAllApps() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }
                        Button(ui.pastePermissionGranted ? "Manage Apps" : "Open Settings") { onRequestAccessibility() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        if !ui.pastePermissionGranted {
                            Button("Show App") { onRevealApp() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    Text(PastePermission.supportsPerTargetControl
                         ? "In System & App Protection Override -> ClipShelf: click (+) -> Override System Protections for all apps, or change apps from Ask First to Always."
                         : "Opens Accessibility settings. Toggle ClipShelf ON to enable click-to-paste.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if updater.isConfigured {
                Divider()
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(updater.installedCommit.isEmpty ? "Updates" : "Build \(String(updater.installedCommit.prefix(7)))")
                            .font(.caption.weight(.medium))
                        if !updater.errorMessage.isEmpty {
                            Text(updater.errorMessage)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        } else if !updater.statusMessage.isEmpty {
                            Text(updater.statusMessage)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if updater.updateAvailable {
                        Button(updater.isUpdating ? "Updating..." : "Update Now") {
                            updater.installUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(updater.isUpdating)
                    } else {
                        Button(updater.isChecking ? "Checking..." : "Check Updates") {
                            updater.checkForUpdates(force: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(updater.isChecking || updater.isUpdating)
                    }
                }
            }

            HStack {
                Button("Reopen Setup Guide") {
                    ui.showSettings = false
                    ui.hasCompletedSetup = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
            }

            Text("Shortcuts: ↑↓ select · ↩ paste · ⌘1–9 quick paste · ⌘P pin · ⌘⌫ delete · Esc back")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: ui.maxItems) { _, _ in ui.syncSettings(to: monitor) }
        .onChange(of: ui.retentionHours) { _, _ in ui.syncSettings(to: monitor) }
    }

    private var firstRunOnboardingView: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Welcome to ClipShelf")
                    .font(.title3.weight(.bold))
                Text("Enable these once so ⌥⌘V and click-to-paste work smoothly.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                // 1. Auto-Paste Permission (System & App Protection Override / Accessibility)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: ui.allAppsPasteAllowed ? "checkmark.circle.fill" : "hand.raised.circle.fill")
                        .font(.title3)
                        .foregroundStyle(ui.allAppsPasteAllowed ? .green : (ui.pastePermissionGranted ? Color.accentColor : .orange))
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("1. Auto-Paste Permission")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(ui.allAppsPasteAllowed
                                 ? "Allowed (All Apps)"
                                 : (ui.pastePermissionGranted ? "Partial (Per-App)" : "Required"))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(ui.allAppsPasteAllowed ? .green : (ui.pastePermissionGranted ? Color.accentColor : .orange))
                        }
                        if PastePermission.supportsPerTargetControl {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("1. Click Open Settings (or Allow All Apps) below.")
                                Text("2. Click ClipShelf in System & App Protection Override.")
                                Text("3. For all apps: click (+) -> Override System Protections. Or change specific apps from Ask First to Always -> Done.")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        } else {
                            Text("Click Open Settings below and turn ClipShelf ON in Accessibility.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            if PastePermission.supportsPerTargetControl && !ui.allAppsPasteAllowed {
                                Button("Allow All Apps") { onRequestAllApps() }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                Button("Open Settings") { onRequestAccessibility() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            } else {
                                Button("Open Settings") { onRequestAccessibility() }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                            }
                            Button("Show App") { onRevealApp() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
                .padding(10)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

                // 2. Launch at Login (only if approval is needed)
                if ui.loginNeedsApproval {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "power.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("2. Launch at Login")
                                .font(.subheadline.weight(.semibold))
                            Text("1. Click Open Login Items below.\n2. Find ClipShelf under Allow in the Background and toggle it ON.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Button("Open Login Items") { onOpenLoginItems() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                }
            }

            Spacer()

            HStack {
                if !ui.pastePermissionGranted {
                    Button("Use Copy-Only") {
                        ui.autoPaste = false
                        ui.hasCompletedSetup = true
                        ui.focusRequest = UUID()
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
                Button(ui.pastePermissionGranted ? "Continue to Clipboard" : "Continue Anyway") {
                    if ui.pastePermissionGranted {
                        ui.autoPaste = true
                        ui.needsAccessibilityPrompt = false
                    }
                    ui.hasCompletedSetup = true
                    ui.focusRequest = UUID()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var clearConfirmationOverlay: some View {
        let pinnedCount = monitor.items.filter(\.isPinned).count
        return ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { ui.showClearConfirm = false }

            VStack(alignment: .leading, spacing: 10) {
                Text("Clear clipboard history?")
                    .font(.headline)
                Text(pinnedCount > 0 ? "\(pinnedCount) pinned item(s) can be preserved." : "This removes all saved items.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Cancel") { ui.showClearConfirm = false }
                    Spacer()
                    if pinnedCount > 0 {
                        Button("Clear Unpinned") {
                            monitor.clear(includePinned: false)
                            ui.query = ""
                            ui.showClearConfirm = false
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Clear All", role: .destructive) {
                            monitor.clear(includePinned: true)
                            ui.query = ""
                            ui.showClearConfirm = false
                        }
                    } else {
                        Button("Clear All", role: .destructive) {
                            monitor.clear(includePinned: true)
                            ui.query = ""
                            ui.showClearConfirm = false
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(16)
            .frame(width: 290)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.15), lineWidth: 1))
            .shadow(radius: 16)
        }
    }

    private var emptyTitle: String {
        if !ui.query.isEmpty { return "No matches for “\(ui.query)”" }
        if ui.filter == .pinned { return "No pinned items yet" }
        return "Clipboard history is empty"
    }

    private var emptyIcon: String {
        if !ui.query.isEmpty { return "magnifyingglass" }
        if ui.filter == .pinned { return "pin" }
        return "doc.on.clipboard"
    }

    private var emptyDescription: String {
        if !ui.query.isEmpty { return "Try another keyword or clear filters." }
        if ui.filter == .pinned { return "Pin important snippets so they never expire." }
        return "Copy text, links, files, or screenshots to get started."
    }

    private func moveSelection(by delta: Int) {
        guard !results.isEmpty else { return }
        guard let currentID = ui.selectedID,
              let index = results.firstIndex(where: { $0.id == currentID }) else {
            ui.selectedID = results.first?.id
            return
        }
        let next = min(max(0, index + delta), results.count - 1)
        ui.selectedID = results[next].id
    }

    private func openPreview(_ item: ClipboardItem) {
        ui.showSettings = false
        ui.previewImage = monitor.fullImage(for: item)
        ui.previewItem = item
    }

    private func activateItem(_ item: ClipboardItem, asPlainText: Bool = false) {
        let ok = monitor.copy(item, asPlainText: asPlainText, promote: ui.promoteOnCopy)
        guard ok else {
            ui.feedback = "Copy failed"
            ui.event = UUID()
            return
        }
        if ui.autoPaste {
            let pasted = onPaste()
            if pasted {
                ui.feedback = "Pasted ✓"
                ui.event = UUID()
                return
            }
            ui.needsAccessibilityPrompt = true
        }
        ui.feedback = "Copied ✓"
        ui.event = UUID()
        if ui.closeOnCopy { onClose() }
    }

    private func copyItem(_ item: ClipboardItem, asPlainText: Bool = false) {
        let ok = monitor.copy(item, asPlainText: asPlainText, promote: ui.promoteOnCopy)
        ui.feedback = ok ? "Copied ✓" : "Copy failed"
        ui.event = UUID()
        if ok && ui.closeOnCopy {
            onClose()
        }
    }

    private func card(_ item: ClipboardItem, index: Int, now: Date) -> some View {
        let isHovered = ui.hovered == item.id
        let isSelected = ui.selectedID == item.id

        return HStack(spacing: 8) {
            Button {
                ui.selectedID = item.id
                activateItem(item)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    itemLeadingIcon(item)
                    VStack(alignment: .leading, spacing: 4) {
                        itemSummary(item)
                        HStack(spacing: 6) {
                            if item.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                            if let app = item.sourceApp {
                                Text(app)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(.secondary)
                            }
                            Text(age(now.timeIntervalSince(item.date)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if index < 9 {
                                Text("⌘\(index + 1)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                .padding(.leading, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 4) {
                if isHovered || isSelected || item.isPinned {
                    Button {
                        monitor.togglePin(item)
                    } label: {
                        Image(systemName: item.isPinned ? "pin.fill" : "pin")
                            .foregroundStyle(item.isPinned ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(item.isPinned ? "Unpin item" : "Pin item")
                }

                if isHovered || isSelected {
                    Button {
                        openPreview(item)
                    } label: {
                        Image(systemName: "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Preview full item")
                }

                Button("Copy") { copyItem(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Copy to clipboard without pasting")

                if isHovered || isSelected {
                    Button("Delete", systemImage: "trash") { monitor.delete(item) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Delete item")
                }
            }
            .padding(.trailing, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(isHovered ? 0.08 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : .clear, lineWidth: 1)
        )
        .onHover { inside in
            if inside { ui.hovered = item.id }
            else if ui.hovered == item.id { ui.hovered = nil }
        }
        .contextMenu {
            Button("Paste into App") { activateItem(item) }
            Button("Copy") { copyItem(item) }
            if case .files = item.value {
                Button("Copy File Path as Text") { copyItem(item, asPlainText: true) }
            }
            Button("Preview") { openPreview(item) }
            Button(item.isPinned ? "Unpin" : "Pin") { monitor.togglePin(item) }
            Divider()
            Button("Delete", role: .destructive) { monitor.delete(item) }
        }
    }

    @ViewBuilder
    private func itemLeadingIcon(_ item: ClipboardItem) -> some View {
        switch item.value {
        case .image(let picture):
            Image(nsImage: picture.thumbnail)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 68, maxHeight: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        case .files:
            Image(systemName: "doc.on.doc.fill")
                .font(.title3)
                .foregroundStyle(.blue)
                .frame(width: 24, height: 24)
        case .text:
            if let color = item.hexColor {
                Circle()
                    .fill(Color(nsColor: color))
                    .overlay(Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 1))
                    .frame(width: 20, height: 20)
            } else if item.isLink {
                Image(systemName: "link")
                    .font(.callout)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20, height: 20)
            }
        }
    }

    @ViewBuilder
    private func itemSummary(_ item: ClipboardItem) -> some View {
        switch item.value {
        case .text(let text):
            let preview = String(text.prefix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
            Text(verbatim: preview.isEmpty ? "Whitespace" : preview)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .font(.system(.callout))
        case .image(let picture):
            let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(picture.byteCount), countStyle: .file)
            Text(verbatim: "Image · \(picture.width) × \(picture.height) · \(sizeStr)")
                .font(.callout.weight(.medium))
        case .files(let urls):
            let label = urls.count == 1
                ? urls[0].lastPathComponent
                : "\(urls.count) files · \(urls[0].lastPathComponent)"
            Text(verbatim: label)
                .lineLimit(2)
                .font(.callout.weight(.medium))
        }
    }

    private func age(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "Just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        if minutes < 1440 { return "\(minutes / 60)h ago" }
        return "\(minutes / 1440)d ago"
    }
}

private final class ClickableSearchField: NSTextField {
    override func mouseDown(with event: NSEvent) {
        if let popup = window as? Popup {
            popup.allowKey = true
            popup.makeKeyAndOrderFront(nil)
            popup.makeFirstResponder(self)
        }
        super.mouseDown(with: event)
    }
}

private struct SearchTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusTrigger: UUID

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = ClickableSearchField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchTextField
        var lastFocusTrigger = UUID()

        init(_ parent: SearchTextField) { self.parent = parent }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }
    }
}

@MainActor
final class MenuState: ObservableObject {
    private static let maxItemsKey = "ClipShelfMaxItems"
    private static let retentionKey = "ClipShelfRetentionHours"
    private static let autoPasteKey = "ClipShelfAutoPaste"
    private static let closeOnCopyKey = "ClipShelfCloseAfterAction"
    private static let promoteOnCopyKey = "ClipShelfPromoteOnCopy"
    private static let setupCompletedKey = "ClipShelfDidCompleteSetup"

    @Published var login = false
    @Published var loginNeedsApproval = false
    @Published var pastePermissionGranted = false
    @Published var allAppsPasteAllowed = false
    @Published var busy = false
    @Published var notice = ""
    @Published var needsAccessibilityPrompt = false
    @Published var query = ""
    @Published var filter: ClipboardItem.Kind = .all
    @Published var hovered: UUID?
    @Published var selectedID: UUID?
    @Published var feedback = ""
    @Published var event = UUID()
    @Published var focusRequest = UUID()
    @Published var isVisible = false
    @Published var showSettings = false
    @Published var showClearConfirm = false
    @Published var previewItem: ClipboardItem?
    @Published var previewImage: NSImage?

    private var keyMonitor: Any?

    @Published var hasCompletedSetup: Bool {
        didSet { UserDefaults.standard.set(hasCompletedSetup, forKey: Self.setupCompletedKey) }
    }

    @Published var maxItems: Int {
        didSet { UserDefaults.standard.set(maxItems, forKey: Self.maxItemsKey) }
    }
    @Published var retentionHours: Int {
        didSet { UserDefaults.standard.set(retentionHours, forKey: Self.retentionKey) }
    }
    @Published var autoPaste: Bool {
        didSet { UserDefaults.standard.set(autoPaste, forKey: Self.autoPasteKey) }
    }
    @Published var closeOnCopy: Bool {
        didSet { UserDefaults.standard.set(closeOnCopy, forKey: Self.closeOnCopyKey) }
    }
    @Published var promoteOnCopy: Bool {
        didSet { UserDefaults.standard.set(promoteOnCopy, forKey: Self.promoteOnCopyKey) }
    }

    var retentionLabel: String {
        switch retentionHours {
        case 0: return "never expires"
        case 24: return "24h retention"
        case 168: return "7d retention"
        default: return "\(retentionHours)h retention"
        }
    }

    init() {
        let defaults = UserDefaults.standard
        hasCompletedSetup = defaults.bool(forKey: Self.setupCompletedKey)
        let storedMax = defaults.integer(forKey: Self.maxItemsKey)
        maxItems = storedMax > 0 ? storedMax : ClipboardStore.defaultMaxItems
        retentionHours = defaults.object(forKey: Self.retentionKey) != nil ? defaults.integer(forKey: Self.retentionKey) : 24
        autoPaste = defaults.object(forKey: Self.autoPasteKey) != nil ? defaults.bool(forKey: Self.autoPasteKey) : true
        closeOnCopy = defaults.object(forKey: Self.closeOnCopyKey) != nil ? defaults.bool(forKey: Self.closeOnCopyKey) : false
        promoteOnCopy = defaults.object(forKey: Self.promoteOnCopyKey) != nil ? defaults.bool(forKey: Self.promoteOnCopyKey) : true
    }

    func closePreview() {
        previewItem = nil
        previewImage = nil
    }

    func dismissOverlays() {
        closePreview()
        showSettings = false
        showClearConfirm = false
    }

    func installKeyMonitor(_ handler: @escaping (NSEvent) -> NSEvent?) {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: handler)
    }

    func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    func syncSettings(to monitor: ClipboardMonitor) {
        let lifetime: TimeInterval? = retentionHours > 0 ? TimeInterval(retentionHours) * 3600 : nil
        monitor.applySettings(maxItems: maxItems, lifetime: lifetime)
    }

    func refresh() {
        pastePermissionGranted = PastePermission.isAnyPasteAllowed()
        allAppsPasteAllowed = PastePermission.isAllAppsAllowed()
        let status = SMAppService.mainApp.status
        login = status == .enabled || status == .requiresApproval
        loginNeedsApproval = (status == .requiresApproval)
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
}
