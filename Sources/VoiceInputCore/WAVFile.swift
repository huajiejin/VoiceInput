import Foundation

/// 16 kHz 单声道 16-bit PCM 的 WAV 文件。
public enum WAVFormat {
    public static let sampleRate = 16_000
    public static let bytesPerSample = 2
    public static let headerSize = 44

    public static func header(dataSize: Int) -> Data {
        let size = UInt32(clamping: dataSize)
        var data = Data()
        data.reserveCapacity(headerSize)
        func text(_ value: String) { data.append(contentsOf: Array(value.utf8)) }
        func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(size > UInt32.max - 36 ? UInt32.max : size + 36); text("WAVE")
        text("fmt "); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * bytesPerSample))
        u16(UInt16(bytesPerSample)); u16(16)
        text("data"); u32(size)
        return data
    }

    public static func duration(dataSize: Int) -> TimeInterval {
        Double(dataSize / bytesPerSample) / Double(sampleRate)
    }
}

/// 边录边写的 WAV 文件。每隔约一秒更新一次文件头，程序中途崩溃时文件仍可播放。
/// 不是线程安全的，只在一个队列上使用。
public final class WAVFileWriter {
    public let url: URL
    public private(set) var dataSize = 0
    private var handle: FileHandle?
    private var sizeInHeader = 0
    private let headerInterval = WAVFormat.sampleRate * WAVFormat.bytesPerSample

    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try WAVFormat.header(dataSize: 0).write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        self.handle = handle
    }

    deinit { try? handle?.close() }

    public func append(_ pcm: Data) throws {
        guard let handle, !pcm.isEmpty else { return }
        try handle.write(contentsOf: pcm)
        dataSize += pcm.count
        if dataSize - sizeInHeader >= headerInterval { try updateHeader(handle) }
    }

    /// 写好最终文件头并落盘。
    public func finish() throws {
        guard let handle else { return }
        try updateHeader(handle)
        try handle.synchronize()
        try handle.close()
        self.handle = nil
    }

    private func updateHeader(_ handle: FileHandle) throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: WAVFormat.header(dataSize: dataSize))
        try handle.seekToEnd()
        sizeInHeader = dataSize
    }

    /// 修复中途崩溃留下的文件：按实际大小重写文件头。
    /// 返回时长；内容为空，或者不是本程序写的格式时返回 nil，并且不改动文件。
    public static func repair(at url: URL) throws -> TimeInterval? {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: WAVFormat.headerSize) ?? Data()
        guard isOwnHeader(head) else { return nil }
        let end = try handle.seekToEnd()
        var size = Int(end) - WAVFormat.headerSize
        size -= size % WAVFormat.bytesPerSample
        guard size > 0 else { return nil }

        let correct = WAVFormat.header(dataSize: size)
        if head != correct {
            try handle.truncate(atOffset: UInt64(WAVFormat.headerSize + size))
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: correct)
            try handle.synchronize()
        }
        return WAVFormat.duration(dataSize: size)
    }

    /// 除了两处长度，其他字节都和本程序写的文件头一致。
    static func isOwnHeader(_ head: Data) -> Bool {
        let bytes = [UInt8](head), reference = [UInt8](WAVFormat.header(dataSize: 0))
        guard bytes.count == WAVFormat.headerSize else { return false }
        return bytes[0..<4] == reference[0..<4] && bytes[8..<40] == reference[8..<40]
    }
}

/// 音量计算，用于悬浮窗的波形。
public enum AudioLevel {
    /// 把 16-bit PCM 的音量换算到 0...1，静音为 0，正常说话约 0.4 到 0.9。
    public static func normalized(pcm16 data: Data) -> Float {
        let count = data.count / 2
        guard count > 0 else { return 0 }
        var sum = 0.0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for index in 0..<count {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                let value = Double(sample) / 32768
                sum += value * value
            }
        }
        let rms = (sum / Double(count)).squareRoot()
        guard rms > 0 else { return 0 }
        let decibels = 20 * log10(rms)
        let floor = -55.0, ceiling = -12.0
        return Float(min(1, max(0, (decibels - floor) / (ceiling - floor))))
    }
}
