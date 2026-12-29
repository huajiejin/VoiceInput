import XCTest
@testable import VoiceInputCore

final class PasteTests: XCTestCase {
    func testFocusKind() {
        func kind(_ role: String?, _ subrole: String? = nil, settable: Bool = false) -> FocusKind {
            FocusKind.classify(role: role, subrole: subrole, settable: settable)
        }
        XCTAssertEqual(kind("AXTextArea"), .editable)
        XCTAssertEqual(kind("AXTextField", "AXSecureTextField", settable: true), .secure)
        XCTAssertEqual(kind("AXGroup", settable: true), .editable)
        XCTAssertEqual(kind("AXButton"), .notEditable)
        XCTAssertEqual(kind("AXOutline"), .notEditable)
        XCTAssertEqual(kind("AXWebArea"), .unknown)
        XCTAssertEqual(kind("AXCell"), .unknown)
        XCTAssertEqual(kind(nil), .unknown)
    }

    private func snapshot(_ value: String?, _ location: Int?, _ length: Int = 0) -> FieldSnapshot {
        FieldSnapshot(selection: location.map { NSRange(location: $0, length: length) }, value: value)
    }

    func testConfirmsWhenTextAppears() {
        let text = "你好 world"
        XCTAssertTrue(PasteVerifier.confirms(text: text, before: snapshot("ab", 1), after: snapshot("a你好 worldb", 9), inserted: text))
        XCTAssertTrue(PasteVerifier.confirms(text: text, before: snapshot("", 0), after: snapshot(text, 8), inserted: nil))
        XCTAssertTrue(PasteVerifier.confirms(text: text, before: snapshot(nil, 5), after: snapshot(nil, 13), inserted: text), "读不到全文，但光标和内容都对得上")
        XCTAssertTrue(PasteVerifier.confirms(text: "再来", before: snapshot("再来", 2), after: snapshot("再来再来", 4), inserted: "再来"))
        XCTAssertTrue(PasteVerifier.confirms(text: "a\nb", before: snapshot("", 0), after: snapshot("a\rb", 3), inserted: "a\rb"))
    }

    func testDoesNotConfirmWhenUnsure() {
        let text = "你好"
        XCTAssertFalse(PasteVerifier.confirms(text: text, before: snapshot(nil, nil), after: snapshot(nil, nil), inserted: nil))
        XCTAssertFalse(PasteVerifier.confirms(text: text, before: snapshot("x", 1), after: snapshot("x", 1), inserted: nil))
        XCTAssertFalse(PasteVerifier.confirms(text: text, before: snapshot("x", 1), after: snapshot("xy", 2), inserted: nil))
        XCTAssertFalse(PasteVerifier.confirms(text: text, before: snapshot("你好", 0), after: snapshot("你好", 2), inserted: "你好"), "文字本来就在，只是光标动了")
        XCTAssertFalse(PasteVerifier.confirms(text: text, before: snapshot(nil, 3), after: snapshot(nil, 9), inserted: "你好"))
        XCTAssertFalse(PasteVerifier.confirms(text: "", before: snapshot("", 0), after: snapshot("a", 1), inserted: ""))
    }
}

final class ControlAccessTests: XCTestCase {
    func testResolve() {
        XCTAssertEqual(ControlAccess.resolve(trusted: true, trustedForAll: nil), .allApps, "旧系统没有区分")
        XCTAssertEqual(ControlAccess.resolve(trusted: false, trustedForAll: nil), .none)
        XCTAssertEqual(ControlAccess.resolve(trusted: true, trustedForAll: false), .chosenApps)
        XCTAssertEqual(ControlAccess.resolve(trusted: true, trustedForAll: true), .allApps)
        XCTAssertEqual(ControlAccess.resolve(trusted: false, trustedForAll: false), .none)
    }

    func testRoute() {
        XCTAssertEqual(PasteRoute.choose(access: .allApps, targetAllowed: false), .system)
        XCTAssertEqual(PasteRoute.choose(access: .chosenApps, targetAllowed: true), .targetProcess)
        XCTAssertEqual(PasteRoute.choose(access: .chosenApps, targetAllowed: false), .askForTarget)
        XCTAssertEqual(PasteRoute.choose(access: .none, targetAllowed: true), .denied)
    }
}
