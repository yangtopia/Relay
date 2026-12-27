import AVFoundation
import Foundation
import Speech

// Generate once with the shipping sentence gate. Retain sample offsets only.
// Both versions then see identical utterance boundaries and no RTTM.
@main enum Captions {
    static func samples(_ t: CMTime) -> Int {
        max(0,min(480_000,Int((t.seconds*16000).rounded())))
    }
    @MainActor static func intervals(_ bytes:Data, format:AVAudioFormat) async throws -> [[Int]] {
        let locale=Locale(identifier:"en_US")
        let module=SpeechTranscriber(locale:locale,preset:.timeIndexedProgressiveTranscription)
        let analyzer=SpeechAnalyzer(modules:[module])
        let feed=AsyncStream<AnalyzerInput>.makeStream()
        let batches=SpeechBatches()
        batches.listen(module,language:"en",microphone:false)
        defer { batches.stop() }
        let reader=Task { @MainActor in
            var rows=[[Int]]()
            var gate=SentenceGate()
            for try await batch in batches.stream.stream {
                for h in batch {
                    for item in gate.accept(h) where item.replacing==0 {
                        let first=samples(item.range.start), last=samples(item.range.end)
                        guard last>first else { continue }
                        rows.append([first,last,item.final ? 1 : 0])
                    }
                }
            }
            return rows
        }
        for i in stride(from:0,to:480_000,by:1600) {
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1600)!
            buffer.frameLength=buffer.frameCapacity
            _ = bytes.copyBytes(to:UnsafeMutableRawBufferPointer(start:buffer.int16ChannelData![0],count:3200),
                                from:i*2..<i*2+3200)
            feed.continuation.yield(AnalyzerInput(buffer:buffer))
        }
        feed.continuation.finish()
        _ = try await analyzer.analyzeSequence(feed.stream)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await reader.value
    }
    static func replay(_ events:[[Int]], _ data:Data, format:AVAudioFormat) async throws -> [Int] {
        let groups=VoiceGroups(), window=LanguageWindow()
        try await groups.start()
        var cursor=0, answers=[Int]()
        for e in events {
            let size=e[1]-cursor
            if size>0 {
                let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(size))!
                buffer.frameLength=buffer.frameCapacity
                _ = data.copyBytes(to:UnsafeMutableRawBufferPointer(start:buffer.int16ChannelData![0],count:size*2),
                                   from:cursor*2..<e[1]*2)
                window.append(buffer)
                cursor=e[1]
            }
            let range=CMTimeRange(start:CMTime(value:Int64(e[0]),timescale:16000),
                                  end:CMTime(value:Int64(e[1]),timescale:16000))
            let id=await groups.identify(window:window,range:range,final:e[2]==1,face:nil)
            answers.append(id ?? 0)
        }
        await groups.stop()
        return answers
    }
    static func main() async throws {
        let format=AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
        let base=URL(fileURLWithPath:CommandLine.arguments[1])
        let output=CommandLine.arguments[2]
        for arg in CommandLine.arguments.dropFirst(3) {
            let url=URL(fileURLWithPath:arg)
            let file=url.deletingPathExtension().lastPathComponent+".json"
            let data=try Data(contentsOf:url)
            let target=base.appendingPathComponent(output+"/cues-"+file)
            if output=="timing" {
                let rows=try await intervals(data,format:format)
                try JSONEncoder().encode(rows).write(to:target,options:.atomic)
                print(file,rows.count)
            } else {
                let times=base.appendingPathComponent("timing/cues-"+file)
                let rows=try JSONDecoder().decode([[Int]].self,from:Data(contentsOf:times))
                let ids=try await replay(rows,data,format:format)
                try JSONEncoder().encode(ids).write(to:target,options:.atomic)
                print(file,ids.count)
            }
        }
    }
}
