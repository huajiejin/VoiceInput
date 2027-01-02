import Foundation
import Testing
@testable import VoiceInputCore

struct TranscriptionTests {
    private let model = "ggml-org/Qwen3-ASR-1.7B-GGUF:Q8_0"

    @Test func multipartBody() {
        let body = MultipartBody.make(boundary: "B", model: model, fileName: "a\"b.wav", wav: Data([1, 2, 13, 10]))
        var expected = Data("""
        --B\r
        Content-Disposition: form-data; name="model"\r
        \r
        \(model)\r
        --B\r
        Content-Disposition: form-data; name="response_format"\r
        \r
        json\r
        --B\r
        Content-Disposition: form-data; name="file"; filename="a%22b.wav"\r
        Content-Type: audio/wav\r
        \r

        """.utf8)
        expected.append(Data([1, 2, 13, 10]))
        expected.append(Data("\r\n--B--\r\n".utf8))
        #expect(body == expected)
    }

    @Test func requestHeaders() throws {
        var config = try TranscriptionConfig.make(baseURL: "http://127.0.0.1:9931/v1", model: model, apiKey: nil).get()
        var request = TranscriptionClient.makeRequest(config: config, boundary: "B", fileName: "a.wav", wav: Data())
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        #expect(request.timeoutInterval == 120)
        config.apiKey = "k"
        request = TranscriptionClient.makeRequest(config: config, boundary: "B", fileName: "a.wav", wav: Data())
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer k")
    }

    private func parse(_ status: Int, _ json: String) -> Result<String, TranscriptionError> {
        TranscriptionResponse.parse(status: status, body: Data(json.utf8), model: model)
    }

    @Test func successReadsOnlyTopLevelText() {
        #expect(parse(200, #"{"text":" 你好 world\n","usage":{"text":"no"},"error":null}"#) == .success("你好 world"))
        #expect(parse(200, #"{"text":""}"#) == .success(""))
        #expect(parse(200, #"{"result":{"text":"x"}}"#) == .failure(.unexpectedResponse))
        #expect(parse(200, "<html></html>") == .failure(.unexpectedResponse))
        #expect(parse(200, "") == .failure(.unexpectedResponse))
    }

    @Test func errorsAreDistinguished() {
        let cases: [(Int, String, TranscriptionError)] = [
            (401, #"{"error":{"message":"Incorrect API key"}}"#, .unauthorized(status: 401)),
            (403, "", .unauthorized(status: 403)),
            (404, #"{"error":{"message":"The model `x` does not exist","code":"model_not_found"}}"#, .modelNotFound(model: model)),
            (400, #"{"error":{"code":400,"message":"model 'x' not found","type":"invalid_request_error"}}"#, .modelNotFound(model: model)),
            (503, #"{"error":{"message":"Loading model","type":"unavailable_error","code":503}}"#, .modelLoading),
            (404, #"{"error":{"message":"File Not Found","type":"not_found_error","code":404}}"#, .wrongPath),
            (404, "404 page not found", .wrongPath),
            (413, "", .audioTooLarge),
            (429, #"{"error":{"message":"quota"}}"#, .rateLimited),
            (500, #"{"error":"boom\nline2"}"#, .server(status: 500, message: "boom line2")),
            (422, #"{"detail":"bad file"}"#, .server(status: 422, message: "bad file")),
            (422, #"{"detail":[{"msg":"x"}]}"#, .server(status: 422, message: nil)),
            (200, #"{"error":{"message":"Loading model"}}"#, .modelLoading),
            (302, "", .redirected),
            (502, "<html>", .server(status: 502, message: nil)),
        ]
        for (status, body, expected) in cases {
            #expect(parse(status, body) == .failure(expected), "\(status) \(body)")
        }
    }

    @Test func urlErrors() throws {
        let loopback = try Endpoint.parse("http://127.0.0.1:1/v1").get()
        let lan = try Endpoint.parse("http://192.168.1.2:1/v1").get()
        let remote = try Endpoint.parse("https://api.example.com/v1").get()
        #expect(TranscriptionError.from(urlErrorCode: NSURLErrorTimedOut, endpoint: remote) == .timedOut)
        #expect(TranscriptionError.from(urlErrorCode: NSURLErrorCannotConnectToHost, endpoint: loopback) == .cannotConnect(localNetwork: false))
        #expect(TranscriptionError.from(urlErrorCode: NSURLErrorNotConnectedToInternet, endpoint: lan) == .cannotConnect(localNetwork: true))
        #expect(TranscriptionError.from(urlErrorCode: NSURLErrorNotConnectedToInternet, endpoint: remote) == .offline)
        #expect(TranscriptionError.cannotConnect(localNetwork: true).fullMessage.contains("本地网络"))
    }
}
