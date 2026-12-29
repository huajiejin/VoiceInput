import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation
import VoiceInputCore

/// 一次录音。每次按键新建一个，用完即弃，所以总是使用当时的默认麦克风。
///
/// 流程：`start` 开始采集并存在内存里 → `confirm` 按够时间，开始写文件 → `finish` 或 `cancel`。
/// 会话的启动和停止会阻塞，放在 `sessionQueue`；声音数据和文件只在 `audioQueue` 上碰。
final class Recorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Failure: Error, Equatable {
        case noMicrophone
        case microphoneUnavailable
        case unexpectedFormat
        case noAudio
        case cannotSave

        var message: String {
            switch self {
            case .noMicrophone: return "没有找到麦克风"
            case .microphoneUnavailable: return "麦克风打不开，可能正被占用"
            case .unexpectedFormat: return "麦克风的声音格式无法识别"
            case .noAudio: return "没有录到声音，请检查麦克风"
            case .cannotSave: return "录音保存失败，请检查磁盘空间"
            }
        }
    }

    let id = UUID()
    let createdAt = Date()

    private let fileURL: URL
    private let onLevel: @MainActor (Float) -> Void
    private let onProblem: @MainActor () -> Void

    private let sessionQueue = DispatchQueue(label: "voiceinput.session", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "voiceinput.audio", qos: .userInteractive)
    private let session = AVCaptureSession()
    private var observers: [NSObjectProtocol] = []

    // 只在 audioQueue 上访问。
    private var pending = Data()        // 还没写进文件的声音
    private var writer: WAVFileWriter?
    private var failure: Failure?
    private var isClosed = false
    private var hasCheckedFormat = false

    /// 松手后再多录一小会儿，免得最后一个字被切掉。
    private static let tail: TimeInterval = 0.15
    /// 每 50 毫秒算一次音量、写一次文件。
    private static let chunkBytes = WAVFormat.sampleRate * WAVFormat.bytesPerSample / 20

    /// `onLevel` 每收到一段声音就调用，`onProblem` 在麦克风断开等情况下调用，都在主线程上。
    init(fileURL: (UUID) -> URL, onLevel: @escaping @MainActor (Float) -> Void, onProblem: @escaping @MainActor () -> Void) {
        self.fileURL = fileURL(id)
        self.onLevel = onLevel
        self.onProblem = onProblem
        super.init()
    }

    deinit { removeObservers() }

    // MARK: 控制（主线程调用）

    func start() {
        sessionQueue.async { [self] in
            do {
                try configure()
                session.startRunning()
                if !session.isRunning { throw Failure.microphoneUnavailable }
            } catch {
                report((error as? Failure) ?? .microphoneUnavailable)
            }
        }
    }

    func confirm() {
        audioQueue.async { [self] in
            guard !isClosed, writer == nil else { return }
            guard failure == nil else { return reportProblem() }   // 启动时就失败了，现在才需要告诉用户
            do {
                writer = try WAVFileWriter(url: fileURL)
            } catch {
                setFailure(.cannotSave)
            }
        }
    }

    func cancel() {
        audioQueue.async { [self] in
            isClosed = true
            pending = Data()
            let existed = writer != nil
            writer = nil
            if existed { try? FileManager.default.removeItem(at: fileURL) }
        }
        sessionQueue.async { [self] in stopSession() }
    }

    /// 停止并把文件写完整。成功时返回时长，文件已经落盘。
    func finish(_ completion: @escaping @MainActor (Result<TimeInterval, Failure>) -> Void) {
        sessionQueue.asyncAfter(deadline: .now() + Self.tail) { [self] in
            stopSession()
            // 停止之前送来的声音都排在这个任务前面。
            audioQueue.async { [self] in
                let result = closeFile()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { completion(result) }
                }
            }
        }
    }

    // MARK: sessionQueue

    private func configure() throws {
        guard let device = AVCaptureDevice.default(for: .audio) else { throw Failure.noMicrophone }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw Failure.microphoneUnavailable
        }

        let output = AVCaptureAudioDataOutput()
        // 让系统直接转换成需要的格式，不必自己重采样。
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: WAVFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        output.setSampleBufferDelegate(self, queue: audioQueue)

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input), session.canAddOutput(output) else { throw Failure.microphoneUnavailable }
        session.addInput(input)
        session.addOutput(output)

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: Notification.Name("AVCaptureSessionRuntimeErrorNotification"),
                                            object: session, queue: nil) { [weak self] _ in
            self?.reportProblem()
        })
        observers.append(center.addObserver(forName: Notification.Name("AVCaptureDeviceWasDisconnectedNotification"),
                                            object: device, queue: nil) { [weak self] _ in
            self?.reportProblem()
        })
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    private func stopSession() {
        removeObservers()
        if session.isRunning { session.stopRunning() }
    }

    private func report(_ failure: Failure) {
        audioQueue.async { [self] in setFailure(failure) }
    }

    private func reportProblem() {
        let callback = onProblem
        DispatchQueue.main.async { MainActor.assumeIsolated { callback() } }
    }

    // MARK: audioQueue

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !isClosed, failure == nil else { return }
        if !hasCheckedFormat {
            guard Self.isExpectedFormat(sampleBuffer) else { return setFailure(.unexpectedFormat) }
            hasCheckedFormat = true
        }
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return }
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == noErr else { return }
        pending.append(contentsOf: bytes)

        // 确认之前全部留在内存里；确认之后攒够一段就写文件。
        guard pending.count >= Self.chunkBytes else { return }
        let level = AudioLevel.normalized(pcm16: Data(pending.suffix(Self.chunkBytes)))
        if writer != nil { flush() }
        let callback = onLevel
        DispatchQueue.main.async { MainActor.assumeIsolated { callback(level) } }
    }

    private static func isExpectedFormat(_ buffer: CMSampleBuffer) -> Bool {
        guard let description = CMSampleBufferGetFormatDescription(buffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return false }
        return format.mFormatID == kAudioFormatLinearPCM
            && Int(format.mSampleRate) == WAVFormat.sampleRate
            && format.mChannelsPerFrame == 1
            && format.mBitsPerChannel == 16
            && format.mFormatFlags & kAudioFormatFlagIsFloat == 0
    }

    private func flush() {
        guard let writer else { return }
        do {
            try writer.append(pending)
            pending = Data()
        } catch {
            setFailure(.cannotSave)
        }
    }

    private func setFailure(_ value: Failure) {
        guard !isClosed, failure == nil else { return }
        failure = value
        reportProblem()
    }

    private func closeFile() -> Result<TimeInterval, Failure> {
        defer { isClosed = true }
        guard let writer, !isClosed else { return .failure(failure ?? .noAudio) }
        flush()
        do {
            try writer.finish()
        } catch {
            return .failure(.cannotSave)
        }
        guard writer.dataSize > 0 else {
            self.writer = nil
            try? FileManager.default.removeItem(at: fileURL)
            return .failure(failure ?? .noAudio)
        }
        // 中途出过错但已经录到一部分时，保留这一部分。
        return .success(WAVFormat.duration(dataSize: writer.dataSize))
    }
}
