import AVFoundation
import Speech

@main struct VoiceGroupTest {
    static func main() async throws {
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
