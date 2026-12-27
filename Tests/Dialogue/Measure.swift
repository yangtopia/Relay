import AVFoundation
import Accelerate
import Foundation

// Blind replay. No annotations, speaker names, number of speakers or overlap
// boundaries are available to the two production components being evaluated.
@main enum Dialogue {
    struct Result: Encodable {
        var track = [Int]()
        var split = [Bool]()
        var probe = false
        var gainDB = 0.0
        var blockMS = [Double]()
    }
    static func voices(_ pcm:[Int16]) async throws -> [Int] {
        let groups = VoiceGroups()
        let window = LanguageWindow()
        let format = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
        try await groups.start()
        var trace = [Int]()
        for i in stride(from:0,to:480_000,by:8_000) {
            let block = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:8_000)!
            block.frameLength = block.frameCapacity
            pcm.withUnsafeBufferPointer { block.int16ChannelData![0].update(from:$0.baseAddress!+i,count:8_000) }
            window.append(block)
            let end = i + 8_000
            let range = CMTimeRange(start:CMTime(value:Int64(max(end-24_000,0)),timescale:16_000),
                                    end:CMTime(value:Int64(end),timescale:16_000))
            let speaker = await groups.identify(window:window,range:range,final:false,face:nil)
            trace.append(speaker ?? 0)
        }
        await groups.stop()
        return trace
    }

    static func score(_ x:[Float],_ y:[Float]) -> Double {
        let dot = Double(vDSP.dot(x,y))
        let power = Double(vDSP.dot(x,x))*Double(vDSP.dot(y,y))
        let r2 = min(0.999999,max(1e-6,dot*dot/max(1e-12,power)))
        return 10*log10(r2/(1-r2))
    }
    static func run(_ path:URL, output:URL) async throws {
        let data = try Data(contentsOf:path)
        guard data.count == 1_120_000 else { throw Problem("Expected one conversation and two references") }
        let pcm = data.withUnsafeBytes { Array($0.bindMemory(to:Int16.self)) }
        var result = Result()
        result.track = try await voices(pcm)
        let net = SpeechSeparator()
        try await net.start()
        var separated = Data()
        for start in stride(from:0,to:480_000,by:40_000) {
            let input = Array(pcm[start..<start+40_000])
            let t = ProcessInfo.processInfo.systemUptime
            let pair = try await net.separate(input)
            result.blockMS.append(1000*(ProcessInfo.processInfo.systemUptime-t))
            guard pair.first.count==40_000, pair.second.count==40_000 else { throw Problem("lost clock") }
            if !pair.overlap {
                let zero = [Int16](repeating:0,count:40_000)
                guard (pair.first==input && pair.second==zero) || (pair.second==input && pair.first==zero)
                    else { throw Problem("changed a bypassed sample") }
            }
            result.split.append(pair.overlap)
            for lane in [pair.first,pair.second] {
                separated.append(lane.withUnsafeBytes { Data($0) })
            }
        }
        await net.stop()
        // Separate positive control with known references. Never feed this
        // mixture to the tracker or use it to initialize the real replay.
        func normalized(_ start:Int) -> [Float] {
            let x = vDSP.integerToFloatingPoint(Array(pcm[start..<start+40_000]),floatingPointType:Float.self)
            return vDSP.divide(x,max(1,vDSP.rootMeanSquare(x)))
        }
        let a = normalized(480_000), b = normalized(520_000)
        let mix = vDSP.add(a,b)
        let scale = min(3000,30500/max(1,vDSP.maximumMagnitude(mix)))
        let input = vDSP.floatingPointToInteger(vDSP.multiply(scale,mix),integerType:Int16.self,rounding:.towardNearestInteger)
        let fresh = SpeechSeparator()
        try await fresh.start()
        let pair = try await fresh.separate(input)
        await fresh.stop()
        result.probe = pair.overlap
        let x = vDSP.integerToFloatingPoint(pair.first,floatingPointType:Float.self)
        let y = vDSP.integerToFloatingPoint(pair.second,floatingPointType:Float.self)
        result.gainDB = (max(score(a,x)+score(b,y),score(a,y)+score(b,x))-score(a,mix)-score(b,mix))/2
        let base = output.appendingPathComponent(path.deletingPathExtension().lastPathComponent)
        try separated.write(to:base.appendingPathExtension("pcm"),options:.atomic)
        try JSONEncoder().encode(result).write(to:base.appendingPathExtension("json"),options:.atomic)
    }
    static func main() async throws {
        let out = URL(fileURLWithPath:CommandLine.arguments[1])
        for arg in CommandLine.arguments.dropFirst(2) {
            try await run(URL(fileURLWithPath:arg),output:out)
            print("done",arg)
        }
    }
}
