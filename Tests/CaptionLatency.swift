import AppKit
import AVFoundation
import Speech
import Translation

// Synthetic audio only. Time the full path from the last voiced 20 ms buffer
// through recognition, speaker grouping, on-device translation and layout.
@main struct CaptionLatency {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let file = try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]),
                                   commonFormat:.pcmFormatInt16,interleaved:false)
        let long = CommandLine.arguments.contains("--long")
        let locale = Locale(identifier:"en_US")
        let en = SpeechTranscriber(locale:locale,preset:.progressiveTranscription)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[en])!
        let feed = Feed(format) { fatalError($0.localizedDescription) }
        let window = LanguageWindow()
        feed.languageWindow = window
        let voices = VoiceGroups()
        try await voices.start()
        let translator = TranslationSession(installedSource:locale.language,target:.init(identifier:"ko"))
        try await translator.prepareTranslation()
        let batches = SpeechBatches()
        batches.receive(feed,locale:locale,language:"en_US",bilingual:false)
        feed.captionPauses(enabled:true)
        let view = CaptionView(frame:NSRect(x:0,y:0,width:1100,height:768))
        view.setBubbles(true)
        let start = ProcessInfo.processInfo.systemUptime
        func now() -> Double { ProcessInfo.processInfo.systemUptime - start }
        let reader = Task {
            var gate = SentenceGate()
            var results:[(String,Double)] = []
            for try await batch in batches.stream.stream {
                for heard in batch {
                    if heard.final {
                        // Check the recognizer before any caption repair or cleanup.
                        precondition(!heard.text.contains("..") && !heard.text.contains("…") && !heard.text.contains("⋯"))
                    }
                    if heard.final || long { print(String(format:"%.3f",now()),heard.final ? "FINAL" : "PART",heard.text) }
                    for item in gate.accept(heard) {
                        _ = await voices.identify(window:window,range:item.range,final:item.final,face:nil)
                        let translated = CaptionGaps.clean(try await translator.translate(item.text).targetText)
                        guard translated.contains(where:{ $0.isLetter || $0.isNumber }) else { continue }
                        view.update(translated,size:22,revision:false)
                        view.follow(nil)
                        results.append((item.text,now()))
                        print(String(format:"%.3f",now()),"SHOW",item.text,"→",translated)
                    }
                }
            }
            return results
        }
        var quiet = MicPause(threshold:CaptionTurn.pauseLength)
        var lastVoice = 0.0
        var ends: [Double] = []
        while file.framePosition < file.length {
            let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:320)!
            try file.read(into:buffer)
            let time = Double(file.framePosition) / file.processingFormat.sampleRate
            let wait = time - now()
            if wait > 0 { try await Task.sleep(for:.seconds(wait)) }
            if quiet.boundary(buffer) { ends.append(lastVoice) }
            if quiet.quiet == 0 { lastVoice = time }
            feed.queue.sync { feed.push(buffer) }
        }
        feed.finishCaptions()
        let results = try await reader.value
        batches.stop()
        await voices.stop()
        print("Speech ends",ends,"captions",results.count)
        if long {
            precondition(!results.isEmpty && results[0].1 < lastVoice && results[0].0.lowercased().contains("schedule"))
            let text = results.map{$0.0}.joined(separator:" ").lowercased()
            precondition(text.contains("meeting") && text.contains("documents"))
        } else {
            let keys = ["weather","meeting","cannot","version","weather"]
            precondition(results.count == keys.count && ends.count == results.count)
            for (i,key) in keys.enumerated() {
                precondition(results[i].0.lowercased().contains(key))
            }
            print("End-to-caption (ms)",zip(results,ends).map { Int((($0.0.1 - $0.1)*1000).rounded()) })
        }
    }
}
