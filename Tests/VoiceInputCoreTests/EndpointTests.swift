import XCTest
@testable import VoiceInputCore

final class EndpointTests: XCTestCase {
    private func parse(_ raw: String) throws -> Endpoint { try Endpoint.parse(raw).get() }

    func testNormalisesBaseURL() throws {
        let cases: [(String, String, Bool)] = [
            ("http://127.0.0.1:9931/v1", "http://127.0.0.1:9931/v1", false),
            ("  http://127.0.0.1:9931/v1/ \n", "http://127.0.0.1:9931/v1", false),
            ("http://127.0.0.1:9931/v1/audio/transcriptions", "http://127.0.0.1:9931/v1", true),
            ("http://127.0.0.1:9931/v1/audio/transcriptions/", "http://127.0.0.1:9931/v1", true),
            ("https://api.example.com/v1/Audio/Transcriptions?x=1", "https://api.example.com/v1", true),
            ("127.0.0.1:9931/v1", "http://127.0.0.1:9931/v1", false),
            ("localhost:9931", "http://localhost:9931", false),
            ("[::1]:9931/v1", "http://[::1]:9931/v1", false),
            ("192.168.1.20:9931/v1", "http://192.168.1.20:9931/v1", false),
            ("api.example.com/v1", "https://api.example.com/v1", false),
            ("HTTP://nas:80/v1", "http://nas:80/v1", false),
        ]
        for (raw, base, stripped) in cases {
            let endpoint = try parse(raw)
            XCTAssertEqual(endpoint.baseURL, base, raw)
            XCTAssertEqual(endpoint.strippedFullPath, stripped, raw)
            XCTAssertEqual(endpoint.transcriptionsURL.absoluteString, base + "/audio/transcriptions", raw)
        }
    }

    func testRejectsBadInput() {
        XCTAssertEqual(Endpoint.parse("  "), .failure(.empty))
        XCTAssertEqual(Endpoint.parse("ftp://a/v1"), .failure(.unsupportedScheme("ftp")))
        XCTAssertEqual(Endpoint.parse("http://"), .failure(.invalid))
        XCTAssertEqual(Endpoint.parse("http://a b/v1"), .failure(.invalid))
    }

    func testLocalHosts() {
        for host in ["127.0.0.1", "localhost", "::1", "[::1]", "10.0.0.3", "172.16.4.4", "192.168.0.2",
                     "169.254.1.1", "mac-mini.local", "nas", "fe80::1", "fd12::3"] {
            XCTAssertTrue(Endpoint.isLocalHost(host), host)
        }
        for host in ["api.openai.com", "8.8.8.8", "172.32.0.1", "2001:db8::1", ""] {
            XCTAssertFalse(Endpoint.isLocalHost(host), host)
        }
        XCTAssertFalse(Endpoint.isLoopbackHost("192.168.0.2"))
    }

    func testConfig() throws {
        let config = try TranscriptionConfig.make(baseURL: "http://127.0.0.1:1/v1", model: " m ", apiKey: "  ").get()
        XCTAssertEqual(config.model, "m")
        XCTAssertNil(config.apiKey)
        XCTAssertEqual(config.timeout, 120)
        XCTAssertEqual(TranscriptionConfig.make(baseURL: "", model: "m", apiKey: nil), .failure(.notConfigured("请填写接口地址")))
        XCTAssertEqual(TranscriptionConfig.make(baseURL: "http://a/v1", model: " ", apiKey: nil), .failure(.notConfigured("请填写模型名")))
    }
}
