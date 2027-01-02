import Foundation

/// 判断当前焦点能不能输入文字。
public enum FocusKind: Equatable, Sendable {
    /// 确定是可输入的文字框。
    case editable
    /// 密码框。
    case secure
    /// 确定不能输入（按钮、列表等）。
    case notEditable
    /// 说不准。Electron、网页和自绘界面常见。
    case unknown

    /// 根据辅助功能信息归类。`settable` 表示选中文字或内容可以被修改。
    public static func classify(role: String?, subrole: String?, settable: Bool, enabled: Bool = true) -> FocusKind {
        if subrole == "AXSecureTextField" { return .secure }
        guard let role else { return .unknown }
        if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) {
            // 终端的文本区虽然不可直接修改，但能接收粘贴，所以不看 settable。
            return enabled ? .editable : .notEditable
        }
        if settable { return .editable }
        let fixed: Set<String> = [
            "AXButton", "AXCheckBox", "AXRadioButton", "AXRadioGroup", "AXPopUpButton", "AXMenuButton",
            "AXMenu", "AXMenuItem", "AXMenuBar", "AXMenuBarItem", "AXSlider", "AXIncrementor", "AXImage",
            "AXStaticText", "AXLink", "AXHeading", "AXToolbar", "AXTabGroup", "AXDisclosureTriangle",
            "AXOutline", "AXList", "AXRow", "AXBrowser", "AXScrollBar", "AXSplitter", "AXDockItem",
        ]
        return fixed.contains(role) ? .notEditable : .unknown
    }
}

/// 远程控制程序不能按普通程序的方式模拟粘贴。
public enum RemoteInput {
    private static let clipboardOnlyBundleIDs: Set<String> = ["com.apple.ScreenSharing"]

    /// 当前程序是不是只能通过剪贴板输入文字。
    ///
    /// Screen Sharing 只把模拟按键当成普通按键转发，Command 会丢，结果变成输入一个 `v`；
    /// 后台发给它的按键也不携带它能转发的物理键码。因此这类程序不模拟粘贴，只复制并提示手动按 ⌘V。
    public static func isClipboardOnly(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return clipboardOnlyBundleIDs.contains(bundleID)
    }
}

/// 粘贴前后从输入框读到的信息，全部以 UTF-16 计。
public struct FieldSnapshot: Equatable, Sendable {
    public var selection: NSRange?
    /// 输入框全文。太长时不读。
    public var value: String?

    public init(selection: NSRange?, value: String?) {
        self.selection = selection
        self.value = value
    }
}

public enum PasteVerifier {
    /// 只有明确看到文字进了输入框才返回 true；拿不准一律返回 false，由调用方保留剪贴板。
    ///
    /// `inserted` 是粘贴后从 `before.selection` 起、长度等于 `text` 的那段文字。
    public static func confirms(text: String, before: FieldSnapshot, after: FieldSnapshot, inserted: String?) -> Bool {
        let wanted = normalize(text)
        guard !wanted.isEmpty, before != after else { return false }

        // 光标处正好出现了这段文字，而且之前那里不是它。
        if let inserted, let start = before.selection, normalize(inserted) == wanted {
            let already = before.value.flatMap { substring($0, NSRange(location: start.location, length: text.utf16.count)) }
            if already.map({ normalize($0) != wanted }) ?? caretMoved(text: text, before: before, after: after) {
                return true
            }
        }
        // 全文里这段文字的出现次数变多了。
        if let old = before.value, let new = after.value,
           occurrences(of: wanted, in: normalize(new)) > occurrences(of: wanted, in: normalize(old)) {
            return true
        }
        return false
    }

    /// 光标正好向后移动了这段文字的长度。
    static func caretMoved(text: String, before: FieldSnapshot, after: FieldSnapshot) -> Bool {
        guard let old = before.selection, let new = after.selection else { return false }
        return new.length == 0 && new.location == old.location + text.utf16.count
    }

    static func substring(_ text: String, _ range: NSRange) -> String? {
        let source = text as NSString
        guard range.location >= 0, range.length >= 0, range.location + range.length <= source.length else { return nil }
        return source.substring(with: range)
    }

    static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    static func occurrences(of needle: String, in text: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var start = text.startIndex
        while let range = text.range(of: needle, range: start..<text.endIndex) {
            count += 1
            start = range.upperBound
        }
        return count
    }
}

/// 时长显示：`0:07`、`12:05`。
public enum DurationText {
    public static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let tail = total % 60
        return "\(total / 60):\(tail < 10 ? "0" : "")\(tail)"
    }
}
