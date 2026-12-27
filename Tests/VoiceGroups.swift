import AVFoundation
import Speech

@main struct VoiceGroupTest {
    static func checkWindows() {
        // Two temporally disjoint turns can reuse the same local slot.
        // Never collect samples from a previous finalized utterance.
        var frames = [Float](repeating:0,count:7*175)
        for i in 0..<175 { frames[i*7 + (i<60 ? 4 : 1)] = 1 }
        let mask = SpeechActivity.Window(frames:frames,samples:48_000)
        precondition(mask.overlap(tail:48_000).seconds > 1)
        precondition(mask.overlap(tail:16_000).seconds == 0)
        precondition(mask.dominant(ending:48_000) == 0)
        precondition(mask.dominant(ending:15_000) == nil)
        let pcm = Data(repeating:1,count:64_000)+Data(repeating:2,count:32_000)
        let clean = mask.isolated(pcm,speaker:0,fromSample:32_000)
        precondition(clean != nil && clean!.allSatisfy { $0==2 })
        precondition(mask.isolated(pcm,speaker:1,fromSample:0) == nil)
        print("PASS: no overlap or speaker carryover from older samples")
    }

    static func main() async throws {
        checkWindows()
        let detector = VoiceGroups()
        try await detector.start()
        let window = LanguageWindow()
        var total: Int64 = 0
        func check(_ name:String,face:Int?=nil) async throws -> Int? {
            let file = try AVAudioFile(forReading:URL(fileURLWithPath:"build/group-\(name).wav"),commonFormat:.pcmFormatInt16,interleaved:false)
            let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:UInt32(file.length))!
            try file.read(into:buffer)
            window.append(buffer)
            let range = CMTimeRange(start:CMTime(value:total,timescale:16000),duration:CMTime(value:file.length,timescale:16000))
            total += file.length
            let result = await detector.identify(window:window,range:range,final:true,face:face)
            print(name,result ?? -1)
            return result
        }
        var ids: [Int?] = []
        for item in ["a1","b1","c1","a2","b2","c2","quiet"] {
            ids.append(try await check(item))
        }
        await detector.stop()
        guard ids == [1,2,3,1,2,3,nil] else { throw Problem("unexpected labels \(ids)") }
        print("PASS: three voices, new phrases, returning voices and silence")
    }
}
