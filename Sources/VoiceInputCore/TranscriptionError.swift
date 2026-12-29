import Foundation

/// 转写失败的原因，附带给用户看的中文提示。
public enum TranscriptionError: Error, Equatable, Sendable {
    case notConfigured(String)
    /// 连不上服务（服务没开、端口不对、找不到主机）。
    case cannotConnect(localNetwork: Bool)
    case offline
    case timedOut
    case insecureConnection
    /// 401 / 403。
    case unauthorized(status: Int)
    case modelNotFound(model: String)
    case modelLoading
    /// 404，但不像是模型的问题。
    case wrongPath
    case audioTooLarge
    case rateLimited
    case server(status: Int, message: String?)
    case unexpectedResponse
    case redirected
    case audioFileMissing
    case audioUnreadable
    case cancelled
    case network(code: Int)

    /// 一句话说明发生了什么。
    public var title: String {
        switch self {
        case .notConfigured(let reason): return reason
        case .cannotConnect: return "连不上转写服务"
        case .offline: return "没有网络连接"
        case .timedOut: return "转写超时"
        case .insecureConnection: return "安全连接失败"
        case .unauthorized(let status): return "没有权限（\(status)）"
        case .modelNotFound: return "找不到模型"
        case .modelLoading: return "模型还在加载"
        case .wrongPath: return "接口地址不对（404）"
        case .audioTooLarge: return "录音太大，服务不接受"
        case .rateLimited: return "请求太频繁或额度用完"
        case .server(let status, _): return "服务出错（\(status)）"
        case .unexpectedResponse: return "看不懂服务返回的内容"
        case .redirected: return "服务要求跳转到别的地址"
        case .audioFileMissing: return "录音文件不在了"
        case .audioUnreadable: return "录音文件读不出来"
        case .cancelled: return "已取消"
        case .network(let code): return "网络错误（\(code)）"
        }
    }

    /// 用户接下来可以做什么。
    public var advice: String {
        switch self {
        case .notConfigured:
            return "请在设置里填写接口地址和模型名。"
        case .cannotConnect(let localNetwork):
            if localNetwork {
                return "请确认服务已启动、地址和端口正确。局域网地址还要在「系统设置 → 隐私与安全性 → 本地网络」里允许本程序。"
            }
            return "请确认服务已启动，并检查地址和端口。"
        case .offline:
            return "请检查网络后重试。"
        case .timedOut:
            return "本地模型第一次加载可能较慢，稍后再试一次。"
        case .insecureConnection:
            return "证书有问题，或者服务其实只支持 http://。"
        case .unauthorized:
            return "请检查 API Key 是否正确、是否有权使用这个模型。"
        case .modelNotFound(let model):
            return "服务里没有「\(model)」，请检查模型名是否完全一致。"
        case .modelLoading:
            return "等模型加载完再重试。"
        case .wrongPath:
            return "请检查 Base URL，通常以 /v1 结尾。"
        case .audioTooLarge:
            return "请缩短单次录音。"
        case .rateLimited:
            return "请稍后重试，或检查账户额度。"
        case .server(_, let message):
            if let message, !message.isEmpty { return "服务的说明：\(message)" }
            return "请查看转写服务的日志。"
        case .unexpectedResponse:
            return "请确认这个地址兼容 OpenAI 的转写接口。"
        case .redirected:
            return "为了不把录音发到别处，程序没有跟随跳转。请直接填写最终地址。"
        case .audioFileMissing:
            return "文件可能已在 Finder 里移走或删除，无法重新转写。"
        case .audioUnreadable:
            return "请在 Finder 里检查这个文件。"
        case .cancelled:
            return ""
        case .network:
            return "请检查网络和接口地址。"
        }
    }

    public var fullMessage: String { advice.isEmpty ? title : "\(title)。\(advice)" }
}

extension TranscriptionError {
    /// 把 URLSession 的错误翻译成上面的类型。
    public static func from(urlErrorCode code: Int, endpoint: Endpoint) -> TranscriptionError {
        let lan = endpoint.isLocal && !endpoint.isLoopback
        switch code {
        case NSURLErrorTimedOut:
            return .timedOut
        case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
             NSURLErrorNetworkConnectionLost:
            return .cannotConnect(localNetwork: lan)
        case NSURLErrorNotConnectedToInternet:
            // 本地网络权限被拒绝时，系统也会报这个错误。
            return endpoint.isLocal ? .cannotConnect(localNetwork: lan) : .offline
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired:
            return .insecureConnection
        case NSURLErrorCancelled:
            return .cancelled
        default:
            return .network(code: code)
        }
    }
}
