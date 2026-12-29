import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 发送转写请求。只访问用户配置的地址，不缓存、不带 Cookie、不跟随跳转。
public final class TranscriptionClient: Sendable {
    public init() {}

    public static func makeRequest(config: TranscriptionConfig, boundary: String,
                                   fileName: String, wav: Data) -> URLRequest {
        var request = URLRequest(url: config.endpoint.transcriptionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeout
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key = config.apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = MultipartBody.make(boundary: boundary, model: config.model, fileName: fileName, wav: wav)
        return request
    }

    public func transcribe(wav: Data, fileName: String,
                           config: TranscriptionConfig) async -> Result<String, TranscriptionError> {
        let request = Self.makeRequest(config: config, boundary: "voiceinput-\(UUID().uuidString)",
                                       fileName: fileName, wav: wav)

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = config.timeout
        sessionConfig.timeoutIntervalForResource = max(config.timeout, 600)
        sessionConfig.httpShouldSetCookies = false
        sessionConfig.urlCache = nil
        if config.endpoint.isLocal {
            sessionConfig.connectionProxyDictionary = [:]   // 本机和局域网地址不经过系统代理
        }
        let session = URLSession(configuration: sessionConfig, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.unexpectedResponse) }
            return TranscriptionResponse.parse(status: http.statusCode, body: data, model: config.model)
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            let nsError = error as NSError
            guard nsError.domain == NSURLErrorDomain else { return .failure(.network(code: nsError.code)) }
            return .failure(TranscriptionError.from(urlErrorCode: nsError.code, endpoint: config.endpoint))
        }
    }
}

/// 不跟随任何跳转，避免把录音发到用户没有配置的地址。
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
