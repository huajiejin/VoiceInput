/// 本程序能控制哪些其他程序。
///
/// macOS 27.3 起，「辅助功能」改成 System & App Protection Override，用户可以只允许控制选定的程序。
public enum ControlAccess: Equatable, Sendable {
    case none
    /// 只允许控制选定的程序（Choose Apps）。
    case chosenApps
    case allApps

    /// - Parameters:
    ///   - trusted: `AXIsProcessTrusted()`。27.3 起，只要允许了任何一个程序就返回 true。
    ///   - trustedForAll: 对「所有程序」的检查结果；旧系统没有这项检查，传 nil。
    public static func resolve(trusted: Bool, trustedForAll: Bool?) -> ControlAccess {
        guard let trustedForAll else { return trusted ? .allApps : .none }
        if trustedForAll { return .allApps }
        return trusted ? .chosenApps : .none
    }
}

/// 粘贴按键该怎么发。
public enum PasteRoute: Equatable, Sendable {
    /// 和真实键盘一样发给系统。
    case system
    /// 直接发给目标程序。只允许控制选定的程序时，系统会悄悄丢掉发给系统的按键，但接受发给已允许程序的。
    case targetProcess
    /// 目标程序还没被允许，需要先问用户。
    case askForTarget
    case denied

    public static func choose(access: ControlAccess, targetAllowed: Bool) -> PasteRoute {
        switch access {
        case .none: return .denied
        case .allApps: return .system
        case .chosenApps: return targetAllowed ? .targetProcess : .askForTarget
        }
    }
}
