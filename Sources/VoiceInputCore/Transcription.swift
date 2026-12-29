import Foundation

/// 一次转写请求需要的配置。
public struct TranscriptionConfig: Equatable, Sendable {
    public var endpoint: Endpoint
    public var model: String
    public var apiKey: String?
    public var timeout: TimeInterval

    public static let defaultTimeout: TimeInterval = 120

    public init(endpoint: Endpoint, model: String, apiKey: String? = nil,
                timeout: TimeInterval = TranscriptionConfig.defaultTimeout) {
        self.endpoint = endpoint
        self.model = model
        self.apiKey = apiKey
        self.timeout = timeout
    }

    /// 从用户填写的原始文字生成配置。
    public static func make(baseURL: String, model: String, apiKey: String?) -> Result<TranscriptionConfig, TranscriptionError> {
        switch Endpoint.parse(baseURL) {
        case .failure(let error):
            return .failure(.notConfigured(error.message))
        case .success(let endpoint):
            let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return .failure(.notConfigured("请填写模型名")) }
            let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(TranscriptionConfig(endpoint: endpoint, model: name,
                                                apiKey: (key?.isEmpty ?? true) ? nil : key))
        }
    }
}

public enum MultipartBody {
    /// 拼出 `multipart/form-data` 请求体。字段顺序固定：model、response_format、file。
    public static func make(boundary: String, model: String, fileName: String, wav: Data) -> Data {
        var body = Data()
        body.reserveCapacity(wav.count + 1024)
        func append(_ text: String) { body.append(contentsOf: Array(text.utf8)) }
        func field(_ name: String, _ value: String) {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
        }
        field("model", model)
        field("response_format", "json")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(escape(fileName))\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(wav)
        append("\r\n--\(boundary)--\r\n")
        return body
    }

    static func escape(_ name: String) -> String {
        name.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }
}

public enum TranscriptionResponse {
    /// 解析响应。成功时只看顶层的 `text`，其他字段一律忽略。
    public static func parse(status: Int, body: Data, model: String) -> Result<String, TranscriptionError> {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]

        if (200..<300).contains(status) {
            if let text = object?["text"] as? String {
                return .success(text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            // 有些服务出错时也返回 200。
            if let object, object["error"] != nil {
                return .failure(classify(status: status, info: errorInfo(object), model: model))
            }
            return .failure(.unexpectedResponse)
        }
        if (300..<400).contains(status) { return .failure(.redirected) }
        return .failure(classify(status: status, info: object.map(errorInfo) ?? ErrorInfo(), model: model))
    }

    struct ErrorInfo {
        var message: String?
        var code: String?
        var type: String?
    }

    static func errorInfo(_ object: [String: Any]) -> ErrorInfo {
        var info = ErrorInfo()
        if let error = object["error"] as? [String: Any] {
            info.message = error["message"] as? String
            info.code = (error["code"] as? String) ?? (error["code"] as? NSNumber)?.stringValue
            info.type = error["type"] as? String
        } else if let error = object["error"] as? String {
            info.message = error
        }
        if info.message == nil {
            info.message = (object["message"] as? String) ?? (object["detail"] as? String)
        }
        return info
    }

    static func classify(status: Int, info: ErrorInfo, model: String) -> TranscriptionError {
        if status == 401 || status == 403 { return .unauthorized(status: status) }

        let message = (info.message ?? "").lowercased()
        let code = (info.code ?? "").lowercased()

        // 「正在加载」要先判断，它的说明里也常带 model 这个词。
        let loadingWords = ["loading model", "model is loading", "is currently loading", "still loading",
                            "正在加载", "加载中"]
        if loadingWords.contains(where: { message.contains($0) }) || code == "model_loading" {
            return .modelLoading
        }

        if code == "model_not_found" { return .modelNotFound(model: model) }
        let missingWords = ["not found", "does not exist", "doesn't exist", "not exist", "unknown model",
                            "no such model", "invalid model", "not supported model", "模型不存在", "找不到模型"]
        let mentionsModel = message.contains("model") || message.contains("模型")
        if mentionsModel, missingWords.contains(where: { message.contains($0) }) {
            return .modelNotFound(model: model)
        }

        switch status {
        case 404, 405: return .wrongPath
        case 408, 504: return .timedOut
        case 413: return .audioTooLarge
        case 429: return .rateLimited
        default: return .server(status: status, message: shorten(info.message))
        }
    }

    static func shorten(_ message: String?) -> String? {
        guard let message else { return nil }
        let oneLine = message.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !oneLine.isEmpty else { return nil }
        return oneLine.count > 200 ? String(oneLine.prefix(200)) + "…" : oneLine
    }
}
