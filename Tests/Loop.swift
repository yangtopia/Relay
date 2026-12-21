import AVFoundation
import Speech
@main struct TestLoop {
    @MainActor static func main() async throws {
        if CommandLine.arguments.count == 1 {
            try await Voice().send("The weather is beautiful today.")
            print("Sent")
            return
        }
        let module = SpeechTranscriber(locale: Locale(identifier:CommandLine.arguments.contains("--ja") ? "ja_JP" : "en_US"), preset:.transcription)
        let analyzer = SpeechAnalyzer(modules:[module])
        let reader = Task {
            for try await r in module.results { print(String(r.text.characters)) }
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath:CommandLine.arguments[1]))
        if let end = try await analyzer.analyzeSequence(from:file) {
            try await analyzer.finalizeAndFinish(through:end)
        } else { await analyzer.cancelAndFinishNow() }
        try await reader.value
    }
}
