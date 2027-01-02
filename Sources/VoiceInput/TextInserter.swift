import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import VoiceInputCore

/// 把文字插入当前光标位置：写剪贴板 → 模拟 ⌘V → 确认成功后恢复原来的剪贴板。
@MainActor
final class TextInserter {
    enum Outcome: Equatable {
        /// 确认文字已经进入输入框，剪贴板已恢复。
        case inserted
        /// 已经发送 ⌘V，但无法确认结果。文字留在剪贴板。
        case attempted
        /// 没有粘贴，文字留在剪贴板。
        case copied(Reason)
        /// 远程控制中不模拟按键。文字已复制；`sent` 表示是否已通过 Screen Sharing 的菜单发到远程剪贴板。
        case copiedRemote(sent: Bool)
    }

    enum Reason: Equatable {
        case noTextField, secureField, noPermission, locked
        /// 只允许控制选定的程序，而当前程序不在其中，或者用户没有同意。
        case appNotAllowed(String)
    }

    /// 当前程序还没被允许，开始等用户授权。参数是程序名。
    var onAskingPermission: (String) -> Void = { _ in }

    private let reader = FocusReader()
    private var shouldStopWaiting = false
    /// 最多等这么久。
    static let askTimeout: TimeInterval = 15

    /// 不再等授权。用户动了键盘（例如手动粘贴了）、去了设置或开始说下一段时调用，免得之后又粘贴一遍。
    func stopWaiting() { shouldStopWaiting = true }

    func insert(_ text: String, mayPaste: Bool = true) async -> Outcome {
        let board = NSPasteboard.general
        func leaveOnClipboard(_ reason: Reason) -> Outcome {
            Self.write(text, to: board)
            return .copied(reason)
        }

        if !mayPaste || LoginSession.isLockedOrInactive { return leaveOnClipboard(.locked) }
        let access = ControlPermission.current
        guard access != .none else { return leaveOnClipboard(.noPermission) }
        // 有程序打开了安全输入，通常是密码框，或终端里正在输入密码。
        if IsSecureEventInputEnabled() { return leaveOnClipboard(.secureField) }

        await waitForModifiersReleased()

        let backup = PasteboardBackup(board)   // 必须在写入文字之前

        // 先弄清楚能不能控制当前程序，再去读它的输入框，否则系统会在读取时弹窗。
        let app = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        var route = PasteRoute.system
        if let app {
            let name = app.localizedName ?? "当前程序"
            let allowed = app.bundleIdentifier.map(ControlPermission.isAllowed(bundleID:)) ?? false
            route = PasteRoute.choose(access: access, targetAllowed: allowed)
            if route == .askForTarget {
                Self.write(text, to: board)   // 等待期间也随时可以手动粘贴
                guard await askAndWait(for: app, name: name) else { return .copied(.appNotAllowed(name)) }
                if LoginSession.isLockedOrInactive { return .copied(.locked) }
                if IsSecureEventInputEnabled() { return .copied(.secureField) }
                route = .targetProcess
            }
        }

        // 远程控制程序只把模拟按键当成普通按键转发，Command 会丢，变成输入一个 v。
        // 后台发给指定程序的按键也不携带它能转发的物理键码，所以不模拟粘贴，只走剪贴板。
        if let app, RemoteInput.isClipboardOnly(bundleID: app.bundleIdentifier) {
            return await copyForRemote(text, app: app, board: board)
        }

        let target = await findTarget()
        switch target.kind {
        case .secure: return leaveOnClipboard(.secureField)
        case .notEditable: return leaveOnClipboard(.noTextField)
        case .editable, .unknown: break
        }
        if target.accessDenied { return leaveOnClipboard(.appNotAllowed(app?.localizedName ?? "当前程序")) }

        let before = await snapshot(of: target)
        Self.write(text, to: board)
        let changeCount = board.changeCount
        if case .own = target.field {
            // 本程序自己的窗口，直接执行粘贴，不需要模拟按键。
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        } else {
            let pid = route == .targetProcess ? app?.processIdentifier : nil
            guard Self.postPasteShortcut(to: pid) else { return .copied(.noPermission) }
        }

        guard await waitForConfirmation(text: text, target: target, before: before) else { return .attempted }
        try? await Task.sleep(nanoseconds: 150_000_000)
        // 这期间用户自己复制了别的东西，就不要覆盖。
        if let backup, board.changeCount == changeCount { backup.restore(to: board) }
        return .inserted
    }

    /// 等用户允许控制这个程序。设为 Ask First 的程序系统会弹窗询问；没选过的程序系统不一定弹窗，要去设置里添加。
    /// 得到允许、而且还停在原来的程序里，才返回 true。
    private func askAndWait(for app: NSRunningApplication, name: String) async -> Bool {
        guard let bundleID = app.bundleIdentifier else { return false }
        let changeCount = NSPasteboard.general.changeCount
        shouldStopWaiting = false
        onAskingPermission(name)
        ControlPermission.ask(bundleID: bundleID)

        let deadline = Date().addingTimeInterval(Self.askTimeout)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if shouldStopWaiting || NSPasteboard.general.changeCount != changeCount { return false }
            guard ControlPermission.isAllowed(bundleID: bundleID) else { continue }
            try? await Task.sleep(nanoseconds: 400_000_000)   // 等弹窗收起、焦点回到输入框
            return !shouldStopWaiting
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        }
        return false
    }

    // MARK: 远程控制

    /// 远程控制时只复制，绝不发送模拟按键。Screen Sharing 的「发送剪贴板」菜单可以把文字立即送到远程。
    private func copyForRemote(_ text: String, app: NSRunningApplication, board: NSPasteboard) async -> Outcome {
        // 和「历史记录 → 复制」用同一种写法，免得 Screen Sharing 不追踪带自定义标记的剪贴板内容。
        Self.writePlain(text, to: board)
        let sent = await ScreenSharingClipboard.send(to: app.processIdentifier)
        if sent { try? await Task.sleep(nanoseconds: 250_000_000) }
        // 不恢复剪贴板：用户还要在远程按 ⌘V。
        return .copiedRemote(sent: sent)
    }

    // MARK: 目标输入框

    private enum Field {
        case own(NSTextView)      // 本程序自己的窗口，例如引导里的「试一次」
        case external(AXElement)
        case none
    }

    private struct Target {
        var field: Field
        var kind: FocusKind
        var accessDenied = false
    }

    private func findTarget() async -> Target {
        if NSApp.isActive, let window = NSApp.keyWindow {
            guard let view = window.firstResponder as? NSTextView else { return Target(field: .none, kind: .notEditable) }
            if view.delegate is NSSecureTextField { return Target(field: .none, kind: .secure) }
            return Target(field: .own(view), kind: view.isEditable ? .editable : .notEditable)
        }

        let frontmost = NSWorkspace.shared.frontmostApplication
        let focus = await reader.focus(frontmostPID: frontmost?.processIdentifier)
        var target = Target(field: focus.element.map { .external($0) } ?? .none, kind: focus.kind,
                            accessDenied: focus.accessDenied)
        // 访达里除了重命名和搜索，没有能输入文字的地方。
        if target.kind == .unknown, frontmost?.bundleIdentifier == "com.apple.finder" { target.kind = .notEditable }
        return target
    }

    private func snapshot(of target: Target) async -> FieldSnapshot {
        switch target.field {
        case .own(let view): return FieldSnapshot(selection: view.selectedRange(), value: view.string)
        case .external(let element): return await reader.snapshot(element)
        case .none: return FieldSnapshot(selection: nil, value: nil)
        }
    }

    private func waitForConfirmation(text: String, target: Target, before: FieldSnapshot) async -> Bool {
        // 完全读不到输入框的信息，等也没用。
        if case .external = target.field, before.selection == nil, before.value == nil { return false }
        if case .none = target.field { return false }

        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 60_000_000)
            let after = await snapshot(of: target)
            var inserted: String?
            if case .external(let element) = target.field, let start = before.selection?.location {
                inserted = await reader.string(element, in: NSRange(location: start, length: text.utf16.count))
            }
            if PasteVerifier.confirms(text: text, before: before, after: after, inserted: inserted) { return true }
        }
        return false
    }

    // MARK: 剪贴板和按键

    private static func write(_ text: String, to board: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // 告诉剪贴板管理工具这是程序生成的内容，不必收录。
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        // 只留在本机，不通过通用剪贴板同步到其他设备。
        _ = board.prepareForNewContents(with: .currentHostOnly)
        board.writeObjects([item])
    }

    /// 普通字符串写入，和用户在历史记录里点「复制文字」完全一样。
    private static func writePlain(_ text: String, to board: NSPasteboard) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    private static func post(_ event: CGEvent, to pid: pid_t?) {
        if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
    }

    /// 用户还按着 ⇧ 之类的键时，⌘V 会变成别的快捷键，先等松开。
    private func waitForModifiersReleased() async {
        for _ in 0..<40 {
            let flags = CGEventSource.flagsState(.hidSystemState).rawValue
            guard ModifierFlags.hasAnyModifier(flags: flags) else { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    /// `pid` 为 nil 时和真实键盘一样发给系统，否则只发给这个程序。
    private static func postPasteShortcut(to pid: pid_t?) -> Bool {
        let source = CGEventSource(stateID: .privateState)
        let key = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: KeyMonitor.syntheticEventTag)
            post(event, to: pid)
        }
        return true
    }
}

/// 剪贴板的完整备份，包括图片、文件和富文本。
@MainActor
private struct PasteboardBackup {
    private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

    /// 剪贴板里有东西却读不出来时返回 nil，这种情况不能恢复，否则会变成清空。
    init?(_ board: NSPasteboard) {
        let source = board.pasteboardItems ?? []
        items = source.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type: type, data: $0) } }
        }
        if !source.isEmpty, items.allSatisfy({ $0.isEmpty }) { return nil }
        if source.isEmpty, !(board.types ?? []).isEmpty { return nil }
    }

    func restore(to board: NSPasteboard) {
        let restored: [NSPasteboardItem] = items.filter { !$0.isEmpty }.map { entries in
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: entry.type) }
            return item
        }
        _ = board.prepareForNewContents(with: .currentHostOnly)
        if !restored.isEmpty { board.writeObjects(restored) }
    }
}

/// 通过辅助功能点 Screen Sharing 的「发送剪贴板」菜单，把本地剪贴板立即送到远程。
private enum ScreenSharingClipboard {
    private static let editTitles: Set<String> = ["编辑", "edit"]
    private static let sendTitles: Set<String> = ["发送剪贴板", "send clipboard"]
    private static let queue = DispatchQueue(label: "voiceinput.screen-sharing-clipboard", qos: .userInitiated)

    static func send(to pid: pid_t) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: press(pid)) }
        }
    }

    private static func press(_ pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return false }
        for barItem in children(bar as! AXUIElement) where editTitles.contains(title(barItem).lowercased()) {
            for menu in children(barItem) {
                for item in children(menu) where sendTitles.contains(title(item).lowercased()) {
                    if let enabled = attribute(item, kAXEnabledAttribute) as? Bool, !enabled { continue }
                    return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func title(_ element: AXUIElement) -> String {
        attribute(element, kAXTitleAttribute) as? String ?? ""
    }
}

/// 可以跨队列传递的辅助功能元素。
struct AXElement: @unchecked Sendable {
    let raw: AXUIElement
}

/// 通过辅助功能接口读取其他程序的输入框。对方程序没反应时调用会阻塞，所以放在后台队列。
private final class FocusReader: @unchecked Sendable {
    struct Focus: Sendable {
        var element: AXElement?
        var kind: FocusKind
        var accessDenied = false
    }

    private let queue = DispatchQueue(label: "voiceinput.accessibility", qos: .userInitiated)
    private static let timeout: Float = 0.4
    /// 全文超过这个长度就不读了，例如很长的终端输出。
    private static let maxValueLength = 100_000

    private func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    func focus(frontmostPID: pid_t?) async -> Focus {
        await run {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, Self.timeout)
            var (element, error) = Self.element(system, kAXFocusedUIElementAttribute)
            if element == nil, let frontmostPID {
                let app = AXUIElementCreateApplication(frontmostPID)
                AXUIElementSetMessagingTimeout(app, Self.timeout)
                (element, error) = Self.element(app, kAXFocusedUIElementAttribute)
            }
            guard let element else {
                return Focus(element: nil, kind: .unknown, accessDenied: error == .apiDisabled)
            }
            AXUIElementSetMessagingTimeout(element, Self.timeout)
            var settable = DarwinBoolean(false)
            _ = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
            let kind = FocusKind.classify(role: Self.value(element, kAXRoleAttribute) as? String,
                                          subrole: Self.value(element, kAXSubroleAttribute) as? String,
                                          settable: settable.boolValue)
            return Focus(element: AXElement(raw: element), kind: kind)
        }
    }

    func snapshot(_ element: AXElement) async -> FieldSnapshot {
        await run {
            var selection: NSRange?
            if let value = Self.value(element.raw, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
                var range = CFRange()
                if AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 {
                    selection = NSRange(location: range.location, length: range.length)
                }
            }
            let count = Self.value(element.raw, kAXNumberOfCharactersAttribute) as? Int
            let text = (count ?? 0) <= Self.maxValueLength ? Self.value(element.raw, kAXValueAttribute) as? String : nil
            return FieldSnapshot(selection: selection, value: text)
        }
    }

    func string(_ element: AXElement, in range: NSRange) async -> String? {
        await run {
            var range = CFRange(location: range.location, length: range.length)
            guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
            var result: CFTypeRef?
            let error = AXUIElementCopyParameterizedAttributeValue(
                element.raw, kAXStringForRangeParameterizedAttribute as CFString, parameter, &result)
            return error == .success ? result as? String : nil
        }
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }

    private static func element(_ parent: AXUIElement, _ attribute: String) -> (AXUIElement?, AXError) {
        var result: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(parent, attribute as CFString, &result)
        guard error == .success, let result, CFGetTypeID(result) == AXUIElementGetTypeID() else { return (nil, error) }
        return ((result as! AXUIElement), error)
    }
}
