import Foundation
import AVFoundation
import Speech
@main struct Smoke {
    static func recognize(_ locale: String, _ path: String, _ expected: String) async throws {
        let module = SpeechTranscriber(locale: Locale(identifier: locale), preset: locale == "ko_KR" ? .transcription : .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [module])
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module])!
        let feed = Feed(format) { fatalError($0.localizedDescription) }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath:path))
        let reader = Task {
            var result = ""
            for try await r in module.results where r.isFinal { result += String(r.text.characters) }
            return result
        }
        while file.framePosition < file.length {
            let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:2048)!
            try file.read(into:pcm)
            feed.push(pcm)
        }
        feed.pipe.continuation.finish()
        let end = try await analyzer.analyzeSequence(feed.pipe.stream)
        try await analyzer.finalizeAndFinish(through:end!)
        let result = try await reader.value
        print(locale,result)
        precondition(result.lowercased().contains(expected))
    }
    @MainActor static func main() async throws {
        let voice = Voice()
        let player = try await voice.render("This is a test of the English microphone.")
        precondition(player.duration > 1)
        print("TTS",player.duration,"BlackHole",Devices.loop ?? "unavailable")
        async let a: Void = recognize("en_US","build/test-en.aiff","weather")
        async let b: Void = recognize("ko_KR","build/test-ko.aiff","날씨")
        _ = try await (a,b)
    }
}
