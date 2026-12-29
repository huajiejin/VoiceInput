import ApplicationServices
import Foundation
import VoiceInputCore

/// 查询和请求「控制其他程序」的权限。
///
/// macOS 27.3 新增的两个常量在运行时查找，这样用旧版 SDK 也能编译，在旧系统上则返回 nil。
enum ControlPermission {
    private static let targetKey = constant("kAXTrustedCheckOptionTargetBundleIdentifier")
    private static let allApplications = constant("kAXTrustedCheckTargetAllApplications")

    /// 系统是否支持只允许控制选定的程序（macOS 27.3 起）。
    static var supportsChosenApps: Bool { targetKey != nil && allApplications != nil }

    static var current: ControlAccess {
        ControlAccess.resolve(trusted: AXIsProcessTrusted(),
                              trustedForAll: supportsChosenApps ? check(target: allApplications) : nil)
    }

    static func isAllowed(bundleID: String) -> Bool { check(target: bundleID) }

    /// 请系统询问能不能控制这个程序，不等待用户回答。没选过的程序，系统不一定会弹窗。
    static func ask(bundleID: String) { _ = check(target: bundleID, prompt: true) }

    /// 没有任何授权时，让系统弹窗并把本程序加入列表。
    static func askForAny() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    private static func check(target: String?, prompt: Bool = false) -> Bool {
        guard let targetKey, let target else { return AXIsProcessTrusted() }
        let options: [String: Any] = [targetKey: target, "AXTrustedCheckOptionPrompt": prompt]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    private static func constant(_ name: String) -> String? {
        let anyLibrary = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let symbol = dlsym(anyLibrary, name) else { return nil }
        return symbol.load(as: CFString.self) as String
    }
}
