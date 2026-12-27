import AVFoundation
import Speech
import Translation

@main struct Bilingual {
    @MainActor static func main() async throws {
        let sentenceFirst = CommandLine.arguments.contains("--sentence")
        var preset = SpeechTranscriber.Preset.timeIndexedProgressiveTranscription
        preset.reportingOptions.insert(.fastResults)
        let en = SpeechTranscriber(locale:.init(identifier:"en_US"),preset:preset)
        let ja = SpeechTranscriber(locale:.init(identifier:"ja_JP"),preset:preset)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[en,ja])!
        print(format)
        let feed = Feed(format) { fatalError($0.localizedDescription) }
        let window = LanguageWindow()
        feed.languageWindow = window
        let detector = LanguageID()
        try await detector.start()
        let voices = VoiceGroups()
        try await voices.start()
        let batches = SpeechBatches()
        batches.receive(feed,locale:.init(identifier:"en_US"),language:"en",bilingual:true)
        feed.captionPauses(enabled:sentenceFirst)
        let start = Date()
        let reader = Task {
            var router = LanguageRouter()
            var sentences = SentenceGate()
            var tail = JapaneseTail()
            var outputs: [String] = []
            var turns: [String] = []
            var languages: [String] = []
            var labels:[Int] = []
            let enSession = TranslationSession(installedSource:.init(identifier:"en"),target:.init(identifier:"ko"))
            let jaSession = TranslationSession(installedSource:.init(identifier:"ja"),target:.init(identifier:"ko"))
            for try await batch in batches.stream.stream {
                let end = batch.map(\.end).max()!
                let hint = try await detector.detect(window.window(at:end))
                let values = router.route(batch,hint:hint)
                let ready = sentenceFirst ? values.flatMap { sentences.accept($0) } : values
                for item in ready {
                    if languages.last != item.language {
                        languages.append(item.language)
                        turns.append("")
                    }
                    turns[turns.count-1] += item.text.lowercased() + " "
                    let speaker = await voices.identify(window:window,range:item.range,final:item.final,face:nil)
                    if let speaker, labels.last != speaker { labels.append(speaker) }
                    let source = !sentenceFirst && item.language == "ja" ? tail.crop(item.text).text : item.text
                    if sentenceFirst { precondition(item.final) }
                    let output = try await (item.language == "ja" ? jaSession : enSession).translate(source)
                    let line = sentenceFirst ? CaptionGaps.clean(output.targetText) : output.targetText
                    if sentenceFirst && !line.contains(where:{ $0.isLetter || $0.isNumber }) { continue }
                    outputs.append(line)
                    print(String(format:"%.2f",Date().timeIntervalSince(start)), item.language,speaker ?? 0,source,line)
                }
            }
            precondition(outputs.contains { $0.contains("회의") } && outputs.contains { $0.contains("날씨") })
            if sentenceFirst {
                // Checking the combined transcript missed losses when the
                // same English sample occurred on both sides of Japanese.
                print("Speaker order",labels)
                precondition(labels == [1,2,1])
                precondition(turns.count == 3)
                for index in [0,2] {
                    let words = turns[index]
                    guard let weather = words.range(of:"weather"), let meeting = words.range(of:"meeting"),
                          weather.upperBound < meeting.lowerBound else { throw Problem("Missing English caption in turn \(index)") }
                }
                precondition(turns[1].contains("天気") && turns[1].contains("会議"))
            }
            print("Captions",outputs.count)
            return languages
        }
        let file = try AVAudioFile(forReading:URL(fileURLWithPath:"build/mixed.wav"))
        while file.framePosition < file.length {
            let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1600)!
            try file.read(into:pcm)
            feed.queue.sync { feed.push(pcm) }
            try await Task.sleep(for:.milliseconds(100))
        }
        feed.finishCaptions()
        let languages = try await reader.value
        await voices.stop()
        await detector.stop()
        batches.stop()
        print("Detected", languages)
        if languages != ["en","ja","en"] { exit(1) }
    }
}
