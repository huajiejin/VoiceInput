import Foundation
import Testing
@testable import VoiceInputCore

struct PasteTests {
    @Test func focusKind() {
        func kind(_ role: String?, _ subrole: String? = nil, settable: Bool = false) -> FocusKind {
            FocusKind.classify(role: role, subrole: subrole, settable: settable)
        }
        #expect(kind("AXTextArea") == .editable)
        #expect(kind("AXTextField", "AXSecureTextField", settable: true) == .secure)
        #expect(kind("AXGroup", settable: true) == .editable)
        #expect(kind("AXButton") == .notEditable)
        #expect(kind("AXOutline") == .notEditable)
        #expect(kind("AXWebArea") == .unknown)
        #expect(kind("AXCell") == .unknown)
        #expect(kind(nil) == .unknown)
    }

    private func snapshot(_ value: String?, _ location: Int?, _ length: Int = 0) -> FieldSnapshot {
        FieldSnapshot(selection: location.map { NSRange(location: $0, length: length) }, value: value)
    }

    @Test func confirmsWhenTextAppears() {
        let text = "你好 world"
        #expect(PasteVerifier.confirms(text: text, before: snapshot("ab", 1), after: snapshot("a你好 worldb", 9), inserted: text))
        #expect(PasteVerifier.confirms(text: text, before: snapshot("", 0), after: snapshot(text, 8), inserted: nil))
        #expect(PasteVerifier.confirms(text: text, before: snapshot(nil, 5), after: snapshot(nil, 13), inserted: text), "读不到全文，但光标和内容都对得上")
        #expect(PasteVerifier.confirms(text: "再来", before: snapshot("再来", 2), after: snapshot("再来再来", 4), inserted: "再来"))
        #expect(PasteVerifier.confirms(text: "a\nb", before: snapshot("", 0), after: snapshot("a\rb", 3), inserted: "a\rb"))
    }

    @Test func doesNotConfirmWhenUnsure() {
        let text = "你好"
        #expect(!PasteVerifier.confirms(text: text, before: snapshot(nil, nil), after: snapshot(nil, nil), inserted: nil))
        #expect(!PasteVerifier.confirms(text: text, before: snapshot("x", 1), after: snapshot("x", 1), inserted: nil))
        #expect(!PasteVerifier.confirms(text: text, before: snapshot("x", 1), after: snapshot("xy", 2), inserted: nil))
        #expect(!PasteVerifier.confirms(text: text, before: snapshot("你好", 0), after: snapshot("你好", 2), inserted: "你好"), "文字本来就在，只是光标动了")
        #expect(!PasteVerifier.confirms(text: text, before: snapshot(nil, 3), after: snapshot(nil, 9), inserted: "你好"))
        #expect(!PasteVerifier.confirms(text: "", before: snapshot("", 0), after: snapshot("a", 1), inserted: ""))
    }
}

struct RemoteInputTests {
    @Test func screenSharingUsesClipboardOnly() {
        #expect(RemoteInput.isClipboardOnly(bundleID: "com.apple.ScreenSharing"))
        #expect(!RemoteInput.isClipboardOnly(bundleID: "com.apple.Safari"))
        #expect(!RemoteInput.isClipboardOnly(bundleID: "com.apple.ScreenSharingHelper"))
        #expect(!RemoteInput.isClipboardOnly(bundleID: "COM.APPLE.SCREENSHARING"))
        #expect(!RemoteInput.isClipboardOnly(bundleID: nil))
    }
}

struct ControlAccessTests {
    @Test func resolve() {
        #expect(ControlAccess.resolve(trusted: true, trustedForAll: nil) == .allApps, "旧系统没有区分")
        #expect(ControlAccess.resolve(trusted: false, trustedForAll: nil) == .none)
        #expect(ControlAccess.resolve(trusted: true, trustedForAll: false) == .chosenApps)
        #expect(ControlAccess.resolve(trusted: true, trustedForAll: true) == .allApps)
        #expect(ControlAccess.resolve(trusted: false, trustedForAll: false) == .none)
    }

    @Test func route() {
        #expect(PasteRoute.choose(access: .allApps, targetAllowed: false) == .system)
        #expect(PasteRoute.choose(access: .chosenApps, targetAllowed: true) == .targetProcess)
        #expect(PasteRoute.choose(access: .chosenApps, targetAllowed: false) == .askForTarget)
        #expect(PasteRoute.choose(access: .none, targetAllowed: true) == .denied)
    }
}
