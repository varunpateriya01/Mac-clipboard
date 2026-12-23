import ApplicationServices
import Carbon
import ClipShelfCore
import SwiftUI

@main
@MainActor
struct ClipShelfApp: App {
    @NSApplicationDelegateAdaptor(Agent.self) private var agent

    var body: some Scene {
        MenuBarExtra {
            ContentView(
                monitor: agent.monitor,
                ui: agent.ui,
                updater: agent.updater,
                onClose: { agent.closeAll() },
                onPaste: { agent.pasteIntoActiveApp() },
                onRequestAccessibility: { agent.requestAccessibilityPermission() },
                onRequestAllApps: { agent.requestAllAppsPermission() },
                onOpenLoginItems: { agent.openLoginItemsSettings() },
                onRevealApp: { agent.revealAppInFinder() }
            )
        } label: {
            MenuBarIcon(monitor: agent.monitor, updater: agent.updater)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarIcon: View {
    @ObservedObject var monitor: ClipboardMonitor
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Group {
            if updater.updateAvailable {
                Label("Update", systemImage: "arrow.down.circle.fill")
                    .labelStyle(.titleAndIcon)
            } else {
                Image(systemName: monitor.isPaused ? "pause.circle" : "doc.on.clipboard")
            }
        }
        .accessibilityLabel(updater.updateAvailable ? "ClipShelf (Update Available)" : "ClipShelf")
    }
}

final class Popup: NSPanel {
    var onHide: (() -> Void)?
    var allowKey = true
    var suppressHideCallback = false

    override var canBecomeKey: Bool { allowKey }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        if !suppressHideCallback {
            onHide?()
        }
    }
}

@MainActor
final class Agent: NSObject, NSApplicationDelegate {
    let monitor = ClipboardMonitor()
    let ui = MenuState()
    let updater = AppUpdater()
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var activationObserver: NSObjectProtocol?
    private var outsideClickMonitor: Any?
    private var lastExternalApp: NSRunningApplication?

    private lazy var panel: Popup = {
        let window = Popup(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 520),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 360, height: 420)
        window.maxSize = NSSize(width: 640, height: 780)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .floating
        window.becomesKeyOnlyIfNeeded = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onHide = { [weak self] in
            self?.removeOutsideClickMonitor()
            self?.ui.isVisible = false
            self?.monitor.setWindowVisible(false)
            self?.ui.dismissOverlays()
        }
        window.contentView = NSHostingView(
            rootView: ContentView(
                monitor: monitor,
                ui: ui,
                updater: updater,
                onClose: { [weak self] in self?.closeAll() },
                onPaste: { [weak self] in self?.pasteIntoActiveApp() ?? false },
                onRequestAccessibility: { [weak self] in self?.requestAccessibilityPermission() },
                onRequestAllApps: { [weak self] in self?.requestAllAppsPermission() },
                onOpenLoginItems: { [weak self] in self?.openLoginItemsSettings() },
                onRevealApp: { [weak self] in self?.revealAppInFinder() }
            )
        )
        return window
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        LoginStartup.configure()
        ui.syncSettings(to: monitor)
        rememberFrontmostExternalApp()

        updater.startAutoChecking()

        // Event-driven tracking of the last active external app (0% polling energy).
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self, let app, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
                self.lastExternalApp = app
            }
        }

        var type = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &key
            ) == noErr, key.signature == 0x43534846, key.id == 1
            else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                Unmanaged<Agent>.fromOpaque(context).takeUnretainedValue().toggle()
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)

        guard status == noErr else {
            monitor.shortcutUnavailable = true
            return
        }
        monitor.shortcutUnavailable = RegisterEventHotKey(
            UInt32(kVK_ANSI_V),
            UInt32(cmdKey | optionKey),
            EventHotKeyID(signature: 0x43534846, id: 1),
            GetApplicationEventTarget(),
            0,
            &hotKey
        ) != noErr
    }

    private func rememberFrontmostExternalApp() {
        if let app = NSWorkspace.shared.frontmostApplication,
           app.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalApp = app
        }
    }

    func toggle() {
        if panel.isVisible {
            panel.orderOut(nil)
            return
        }
        rememberFrontmostExternalApp()
        monitor.poll()
        monitor.expireIfNeeded()
        updater.checkForUpdates()
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(
                x: frame.midX - panel.frame.width / 2,
                y: frame.midY - panel.frame.height / 2
            ))
        }
        ui.isVisible = true
        monitor.setWindowVisible(true)
        ui.focusRequest = UUID()
        panel.allowKey = true
        panel.makeKeyAndOrderFront(nil)
        installOutsideClickMonitor()
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                if !self.panel.frame.contains(NSEvent.mouseLocation) {
                    self.panel.orderOut(nil)
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    func closeAll() {
        ui.dismissOverlays()
        panel.orderOut(nil)
        for window in NSApp.windows where window !== panel && window.isVisible && window.level != .statusBar {
            if window.isKeyWindow || window.className.contains("MenuBarExtra") {
                window.orderOut(nil)
            }
        }
    }

    func canPostEvents(to targetApp: NSRunningApplication? = nil) -> Bool {
        PastePermission.canPostEvents(to: targetApp?.bundleIdentifier)
    }

    func pasteIntoActiveApp() -> Bool {
        if lastExternalApp == nil || lastExternalApp?.isTerminated == true {
            rememberFrontmostExternalApp()
        }
        let targetApp = lastExternalApp
        guard canPostEvents(to: targetApp) else {
            return false
        }
        let keepOpen = panel.isVisible && !ui.closeOnCopy

        if keepOpen {
            // Yield key-window status back to the message box without hiding/reopening the panel.
            panel.allowKey = false
            if panel.isKeyWindow {
                NSApp.activate(ignoringOtherApps: true)
                if let targetApp {
                    if #available(macOS 14.0, *) {
                        NSApp.yieldActivation(to: targetApp)
                    }
                    targetApp.activate()
                }
            } else if let targetApp, !targetApp.isActive {
                targetApp.activate()
            }
        } else {
            closeAll()
            if let targetApp {
                if NSApp.isActive {
                    if #available(macOS 14.0, *) {
                        NSApp.yieldActivation(to: targetApp)
                    }
                }
                targetApp.activate()
            }
        }

        dispatchPasteWhenActive(targetApp: targetApp, attemptsRemaining: 12)
        return true
    }

    private func dispatchPasteWhenActive(targetApp: NSRunningApplication?, attemptsRemaining: Int) {
        if (panel.isKeyWindow || (targetApp != nil && targetApp?.isActive == false)), attemptsRemaining > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                self?.dispatchPasteWhenActive(targetApp: targetApp, attemptsRemaining: attemptsRemaining - 1)
            }
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            // Private event source prevents physical modifier keys (e.g. Option from ⌥⌘V)
            // from leaking into the synthesized ⌘V keystroke.
            guard let source = CGEventSource(stateID: .privateState),
                  let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: true),
                  let vDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
                  let vUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false),
                  let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: false) else {
                return
            }
            vDown.flags = .maskCommand
            vUp.flags = .maskCommand
            cmdDown.post(tap: .cgSessionEventTap)
            vDown.post(tap: .cgSessionEventTap)
            vUp.post(tap: .cgSessionEventTap)
            cmdUp.post(tap: .cgSessionEventTap)
        }
    }

    func requestAllAppsPermission() {
        closeAll()
        let allowed = PastePermission.requestAllAppsAccess()
        if !allowed {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func requestAccessibilityPermission() {
        closeAll()
        _ = CGRequestPostEventAccess()
        // Note: on macOS 27.3+, Privacy_Accessibility opens "System & App Protection Override"
        // (whereas Privacy_AccessibilityApps opens the screen-reader-only Accessibility pane).
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openLoginItemsSettings() {
        closeAll()
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func revealAppInFinder() {
        closeAll()
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func applicationWillTerminate(_ notification: Notification) {
        updater.stopAutoChecking()
        removeOutsideClickMonitor()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        monitor.flush()
    }
}
