import Foundation
import AVFoundation

enum EnglishVoice: Int, CaseIterable {
    case heart = 3, bella = 2, michael = 16, fenrir = 14, samantha = -1
    var title: String {
        switch self {
        case .heart: return "Heart · 여성"
        case .bella: return "Bella · 여성"
        case .michael: return "Michael · 남성"
        case .fenrir: return "Fenrir · 남성"
        case .samantha: return "Samantha · macOS"
        }
    }
}

// Keep inference and blocking pipe I/O off the UI and the audio callback.
// Requests are serialized so two callers cannot consume each other's WAV.
actor Kokoro {
    static let shared = Kokoro()
    func reset() {
        try? input?.close()
        helper = nil
        input = nil
        output = nil
    }
    private var helper: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private let failure = Problem("Kokoro 합성 실패 · 다시 시도하세요.")

    func prepare() throws {
        if helper?.isRunning == true { return }
        let main = Bundle.main.bundleURL
        let kit = main.pathExtension == "app" ? main.appendingPathComponent("Contents")
            : URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("VoiceKit")
        let task = Process()
        task.executableURL = kit.appendingPathComponent("MacOS/Kokoro")
        task.currentDirectoryURL = kit.appendingPathComponent("Resources")
        let request = Pipe(), response = Pipe()
        task.standardInput = request
        task.standardOutput = response
        try task.run()
        helper = task
        input = request.fileHandleForWriting
        output = response.fileHandleForReading
        _ = fcntl(request.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }
    private func read(_ size: Int) throws -> Data {
        var result = Data()
        while result.count < size {
            guard let chunk = try output?.read(upToCount:size-result.count), !chunk.isEmpty else { throw failure }
            result.append(chunk)
        }
        return result
    }
    func render(_ text: String, voice: EnglishVoice, speed: Double) throws -> Data {
        try Task.checkCancellation()
        let line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !line.isEmpty, line.utf8.count < 32768 else { throw failure }
        try prepare()
        do {
            let selector = String(voice.rawValue)
            try input?.write(contentsOf: Data("\(selector) \(speed) \(line)\n".utf8))
            let header = try read(44)
            guard header.starts(with: "RIFF".utf8) else { throw failure }
            let length = header.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset:40,as:UInt32.self)) }
            guard length > 0, length < 64_000_000 else { throw failure }
            return try header + read(length)
        } catch {
            if let helper, helper.isRunning { helper.terminate() }
            reset()
            throw failure
        }
    }
}

@MainActor final class VoicePreview: ObservableObject {
    @Published var busy = false
    @Published var message: String?
    private let voice = Voice()
    private var task: Task<Void,Never>?
    func stop() {
        task?.cancel()
        voice.stop()
        busy = false
    }
    func play(language: String) {
        if busy { stop(); return }
        message = nil
        busy = true
        task = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                guard !Devices.outputIsLoop else { throw Problem("맥 출력을 스피커나 이어폰으로 바꾸세요.") }
                let sound = try await voice.render(language == "ja" ? "こんにちは。今日はとてもいい天気ですね。" : "Hello. The weather is really nice today.", language:language)
                try Task.checkCancellation()
                guard !Devices.outputIsLoop, sound.play() else { throw Problem("미리 듣기를 시작할 수 없어요.") }
                voice.player = sound
                while sound.isPlaying { try await Task.sleep(for:.milliseconds(80)) }
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}
