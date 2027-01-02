import Foundation
import Testing
@testable import VoiceInputCore

private enum MockServerError: Error {
    case notConfigured
}

/// 需要先运行 `scripts/mock_server.py`，并设置 `VOICEINPUT_MOCK=http://127.0.0.1:端口`；否则跳过。
struct ClientTests {
    private static let mockConfigured = ProcessInfo.processInfo.environment["VOICEINPUT_MOCK"] != nil

    private func call(_ path: String, model: String = "good", key: String? = nil, timeout: TimeInterval = 5) async throws -> Result<String, TranscriptionError> {
        guard let base = ProcessInfo.processInfo.environment["VOICEINPUT_MOCK"] else { throw MockServerError.notConfigured }
        let endpoint = try Endpoint.parse(base + path).get()
        let config = TranscriptionConfig(endpoint: endpoint, model: model, apiKey: key, timeout: timeout)
        let wav = WAVFormat.header(dataSize: 3200) + Data(count: 3200)
        return await TranscriptionClient().transcribe(wav: wav, fileName: "test.wav", config: config)
    }

    @Test(.enabled(if: mockConfigured))
    func againstMockServer() async throws {
        let ok = try await call("/v1")
        #expect(ok == .success("你好 world 3244 noauth"))
        let withKey = try await call("/v1", key: "secret")
        #expect(withKey == .success("你好 world 3244 auth"))
        let wrongKey = try await call("/v1", key: "bad")
        #expect(wrongKey == .failure(.unauthorized(status: 401)))
        let missing = try await call("/v1", model: "missing")
        #expect(missing == .failure(.modelNotFound(model: "missing")))
        let loading = try await call("/v1", model: "loading")
        #expect(loading == .failure(.modelLoading))
        let wrongPath = try await call("/nope")
        #expect(wrongPath == .failure(.wrongPath))
        let redirected = try await call("/v1", model: "redirect")
        #expect(redirected == .failure(.redirected))
    }

    @Test(.enabled(if: mockConfigured))
    func timeoutAndRefusedConnection() async throws {
        let slow = try await call("/v1", model: "slow", timeout: 1)
        #expect(slow == .failure(.timedOut))
        let endpoint = try Endpoint.parse("http://127.0.0.1:9/v1").get()
        let refused = await TranscriptionClient().transcribe(wav: Data(), fileName: "a.wav",
                                                             config: TranscriptionConfig(endpoint: endpoint, model: "m", timeout: 5))
        #expect(refused == .failure(.cannotConnect(localNetwork: false)))
    }
}
