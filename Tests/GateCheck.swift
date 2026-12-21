import AVFoundation
import Speech

// Measure the PCM actually passed to Speech, independently of recognition
// accuracy. Replay at mic tap granularity without opening any audio device.
enum GateCheck {
    static func file(_ name: String, korean: Bool, returned:Bool = false) async throws {
        let file = try AVAudioFile(forReading:URL(fileURLWithPath:"build/\(name).aiff"))
        let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:UInt32(file.length))!
        try file.read(into:pcm)
        try await check(name,[pcm],korean:korean,returned:returned)
    }

    static func fenrir() async throws {
        let wav = try await Kokoro.shared.render("Could you send me the link to Google Meet?",voice:.fenrir,speed:1.04)
        await Kokoro.shared.reset()
        let rate = try AVAudioPlayer(data:wav).format.sampleRate
        let reference = PlaybackReference()
        reference.appendPCM16Wave(wav,rate:rate)
        let format = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1)!
        let pcm = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:UInt32((wav.count-44)/2))!
        pcm.frameLength = pcm.frameCapacity
        wav.withUnsafeBytes { bytes in
            let samples = UnsafeRawBufferPointer(rebasing:bytes[44...]).bindMemory(to:Int16.self)
            for i in samples.indices { pcm.floatChannelData![0][i] = Float(samples[i])/32768 }
        }
        try await check("Fenrir playback",[pcm],korean:false,returned:true,playback:reference)
        let speech = try AVAudioFile(forReading:URL(fileURLWithPath:"build/repeat1.aiff"))
        let reply = AVAudioPCMBuffer(pcmFormat:speech.processingFormat,frameCapacity:UInt32(speech.length))!
        try speech.read(into:reply)
        try await check("Korean reply after playback",[reply],korean:true,playback:reference)
    }

    static func check(_ name: String, _ audio:[AVAudioPCMBuffer], korean:Bool, returned:Bool = false, playback:PlaybackReference? = nil) async throws {
        let format = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
        let source = Feed(format) { fatalError($0.localizedDescription) }
        for buffer in audio { source.push(buffer) }
        source.pipe.continuation.finish()
        var input = [Int16](repeating:0,count:8000)
        for await value in source.pipe.stream {
            let pcm = value.buffer
            let samples = UnsafeBufferPointer(start:pcm.int16ChannelData![0],count:Int(pcm.frameLength))
            input += samples.map { $0 / 4 }
        }
        input += [Int16](repeating:0,count:16000)
        let reference = playback ?? PlaybackReference()
        if returned {
            if playback == nil { for buffer in audio { reference.append(buffer) } }
            // Non-aligned start, quieter sound and a delayed reflection.
            input.insert(contentsOf:repeatElement(0,count:57),at:0)
            for i in (272..<input.count).reversed() { input[i] += input[i-272] / 4 }
            let first = input[6000..<min(input.count,38000)].withUnsafeBytes { Data($0) }
            guard reference.matches(first) else { throw Problem("Missed playback match for \(name)") }
        }
        let detector = LanguageID()
        try await detector.start()
        let result = AsyncStream<AnalyzerInput>.makeStream()
        var gate = MicGate(detector:detector,format:format,output:result.continuation,reference:reference,replies:BriefReplies())
        do {
            for offset in stride(from:0,to:input.count,by:640) {
                let length = min(input.count-offset,640)
                let pcm = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:UInt32(length))!
                pcm.frameLength = pcm.frameCapacity
                input.withUnsafeBufferPointer {
                    pcm.int16ChannelData![0].update(from:$0.baseAddress!+offset,count:length)
                }
                _ = try await gate.append(pcm)
            }
            try await gate.finish()
        } catch {
            await detector.stop()
            throw error
        }
        await detector.stop()
        result.continuation.finish()
        var output: [Int16] = []
        for await value in result.stream {
            let pcm = value.buffer
            output += UnsafeBufferPointer(start:pcm.int16ChannelData![0],count:Int(pcm.frameLength))
        }
        func energy(_ samples: [Int16]) -> Double {
            samples.reduce(0) { $0 + Double($1) * Double($1) }
        }
        let ratio = energy(output)/energy(input)
        print(name,"audio passed to ASR",String(format:"%.3f%%",ratio*100))
        guard input.count == output.count, korean ? ratio > 0.98 : ratio == 0 else {
            throw Problem("Unexpected microphone gate result for \(name)")
        }
    }
}
