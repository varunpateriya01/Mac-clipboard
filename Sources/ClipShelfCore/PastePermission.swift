import ApplicationServices
import Darwin
import Foundation

public enum PastePermission {
    private static func loadCFString(_ symbol: String) -> CFString? {
        guard let handle = dlsym(UnsafeMutableRawPointer(bitPattern: -2), symbol) else { return nil }
        return Unmanaged<CFString>.fromOpaque(handle.load(as: UnsafeRawPointer.self)).takeUnretainedValue()
    }

    private static let targetBundleKey: CFString? = loadCFString("kAXTrustedCheckOptionTargetBundleIdentifier")
    private static let allAppsTarget: CFString? = loadCFString("kAXTrustedCheckTargetAllApplications")

    public static var supportsPerTargetControl: Bool {
        targetBundleKey != nil && allAppsTarget != nil
    }

    public static func isAllAppsAllowed() -> Bool {
        if let key = targetBundleKey, let all = allAppsTarget {
            return AXIsProcessTrustedWithOptions([key: all] as CFDictionary)
        }
        return CGPreflightPostEventAccess() || AXIsProcessTrusted()
    }

    public static func canPostEvents(to bundleIdentifier: String? = nil) -> Bool {
        if let key = targetBundleKey, let bundleIdentifier, !bundleIdentifier.isEmpty {
            return AXIsProcessTrustedWithOptions([key: bundleIdentifier] as CFDictionary)
        }
        return CGPreflightPostEventAccess() || AXIsProcessTrusted()
    }

    public static func isAnyPasteAllowed() -> Bool {
        CGPreflightPostEventAccess() || AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestAllAppsAccess() -> Bool {
        let postAllowed = CGRequestPostEventAccess()
        if let key = targetBundleKey, let all = allAppsTarget {
            let options: [CFString: Any] = [
                kAXTrustedCheckOptionPrompt.takeUnretainedValue(): kCFBooleanTrue as Any,
                key: all,
            ]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return postAllowed || AXIsProcessTrusted()
    }
}
