import Foundation

/// 把用户填写的 Base URL 整理成可用的形式。
public struct Endpoint: Equatable, Sendable {
    /// 整理后的 Base URL，末尾没有斜杠，例如 `http://127.0.0.1:9931/v1`。
    public let baseURL: String
    /// 实际请求的地址。
    public let transcriptionsURL: URL
    /// 用户误填了完整的 `/audio/transcriptions` 地址，已自动去掉。
    public let strippedFullPath: Bool

    public enum ParseError: Error, Equatable, Sendable {
        case empty
        case unsupportedScheme(String)
        case invalid

        public var message: String {
            switch self {
            case .empty:
                return "请填写接口地址"
            case .unsupportedScheme(let scheme):
                return "不支持 \(scheme):// 地址，请用 http:// 或 https://"
            case .invalid:
                return "地址格式不对，例如 http://127.0.0.1:9931/v1"
            }
        }
    }

    static let suffix = "/audio/transcriptions"

    public static func parse(_ raw: String) -> Result<Endpoint, ParseError> {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        guard !text.contains(where: { $0.isWhitespace }) else { return .failure(.invalid) }

        if !text.contains("://") {
            // 没写协议：本机和局域网用 http，其他用 https。
            let host = hostPart(ofSchemeless: text)
            text = (isLocalHost(host) ? "http://" : "https://") + text
        }

        guard var components = URLComponents(string: text) else { return .failure(.invalid) }
        let scheme = (components.scheme ?? "").lowercased()
        guard scheme == "http" || scheme == "https" else { return .failure(.unsupportedScheme(scheme)) }
        guard let host = components.host, !host.isEmpty else { return .failure(.invalid) }
        components.scheme = scheme
        components.query = nil
        components.fragment = nil

        var path = trimTrailingSlashes(components.path)
        var stripped = false
        if path.lowercased().hasSuffix(suffix) {
            path = trimTrailingSlashes(String(path.dropLast(suffix.count)))
            stripped = true
        }
        components.path = path

        guard let base = components.string, let url = URL(string: base + suffix) else {
            return .failure(.invalid)
        }
        return .success(Endpoint(baseURL: base, transcriptionsURL: url, strippedFullPath: stripped))
    }

    /// 是否是本机或局域网地址。这类地址不走系统代理，也可能受「本地网络」权限限制。
    public var isLocal: Bool { Endpoint.isLocalHost(transcriptionsURL.host ?? "") }

    /// 是否就是本机。
    public var isLoopback: Bool { Endpoint.isLoopbackHost(transcriptionsURL.host ?? "") }

    static func isLoopbackHost(_ rawHost: String) -> Bool {
        let host = bareHost(rawHost)
        return host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }

    static func isLocalHost(_ rawHost: String) -> Bool {
        let host = bareHost(rawHost)
        if isLoopbackHost(host) || host == "0.0.0.0" { return true }
        if host.hasSuffix(".local") || host.hasSuffix(".lan") { return true }
        if host.contains(":") {
            return host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        if parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil {
            return a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
        }
        return !host.isEmpty && !host.contains(".")   // 单个主机名，例如 http://nas:9931
    }

    private static func bareHost(_ host: String) -> String {
        host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    private static func hostPart(ofSchemeless text: String) -> String {
        let authority = String(text.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        if authority.hasPrefix("[") {
            return String(authority.dropFirst().prefix { $0 != "]" })
        }
        return String(authority.prefix { $0 != ":" })
    }

    private static func trimTrailingSlashes(_ path: String) -> String {
        var path = path
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
