import SwiftUI
import Carbon

@main
@MainActor
struct ClipShelfApp: App {
    @NSApplicationDelegateAdaptor(Agent.self) private var agent

    var body: some Scene {
        MenuBarExtra("ClipShelf", systemImage: "doc.on.clipboard") {
            ContentView(monitor: agent.monitor)
        }
        .menuBarExtraStyle(.window)
    }
}

private final class Popup: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    override func resignKey() {
        super.resignKey()
        orderOut(nil)
    }
}

@MainActor
final class Agent: NSObject, NSApplicationDelegate {
    let monitor = ClipboardMonitor()
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private lazy var panel: Popup = {
        let window = Popup(contentRect: NSRect(x: 0, y: 0, width: 370, height: 460),
                           styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                           backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = NSHostingView(rootView: ContentView(monitor: monitor))
        return window
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        LoginStartup.configure()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                nil, &key) == noErr, key.signature == 0x43534846, key.id == 1
            else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                Unmanaged<Agent>.fromOpaque(context).takeUnretainedValue().toggle()
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { monitor.shortcutUnavailable = true; return }
        monitor.shortcutUnavailable = RegisterEventHotKey(UInt32(kVK_ANSI_V),
            UInt32(cmdKey | optionKey), EventHotKeyID(signature: 0x43534846, id: 1),
            GetApplicationEventTarget(), 0, &hotKey) != noErr
    }

    private func toggle() {
        if panel.isVisible { panel.orderOut(nil); return }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2,
                                         y: frame.midY - panel.frame.height / 2))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        monitor.flush()
    }
}
