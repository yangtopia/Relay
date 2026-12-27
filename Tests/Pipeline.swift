import Foundation
import AVFoundation
import CoreAudio
import Translation

// Deterministic playback barrier. Only --silent-loop opens an audio device.
@MainActor private final class Signal {
    private var ready = false
    private var waiter: CheckedContinuation<Void,Never>?
    func wait() async {
        if !ready { await withCheckedContinuation { waiter = $0 } }
    }
    func release() {
        ready = true
        waiter?.resume()
        waiter = nil
    }
}

@main @MainActor struct PipelineTests {
    static func ordering() async throws {
        let queue = SpeechPipeline()
        let started = Signal(), prepared = Signal(), release = Signal()
        var events = [String]()
        var playing = false
        var busy = false
        queue.onBusy = { busy = $0 }
        let producer = Task {
            for id in 1...3 {
                try await queue.submit {
                    if id == 2 { await started.wait() }
                    events.append("prepare\(id)")
                    if id == 2 { prepared.release() }
                    return id
                } play: { index in
                    precondition(!playing)
                    playing = true
                    events.append("start\(index)")
                    if index == 1 {
                        started.release()
                        await release.wait()
                    }
                    events.append("end\(index)")
                    playing = false
                }
            }
            try await queue.finish()
        }
        await prepared.wait()
        precondition(busy && playing && events == ["prepare1","start1","prepare2"])
        release.release()
        try await producer.value
        precondition(events.filter { !$0.hasPrefix("prepare") } == ["start1","end1","start2","end2","start3","end3"])
        precondition(!busy && !playing && events.count == 9)
        print("PASS one sentence ahead, ordered, no overlap, drained",events)
    }

    static func cancellation() async throws {
        let queue = SpeechPipeline()
        let started = Signal(), prepared = Signal()
        var played = [Int]()
        queue.onFailure = { _ in preconditionFailure("Stopping playback is not a device failure") }
        let producer = Task {
            for id in 1...2 {
                try await queue.submit {
                    if id == 2 { await started.wait(); prepared.release() }
                    return id
                } play: { index in
                    played.append(index)
                    started.release()
                    try await Task.sleep(for:.seconds(5))
                }
            }
        }
        await prepared.wait()
        queue.stop()
        do { try await producer.value; preconditionFailure("queued sound survived stop") }
        catch is CancellationError {}
        precondition(played == [1])
        print("PASS stop cancels current and cached speech")
    }

    static func lostRoute() async throws {
        let queue = SpeechPipeline()
        var failures = 0
        queue.onFailure = { _ in failures += 1 }
        try await queue.submit { 1 } play: { _ in throw Problem("test route lost") }
        do { try await queue.finish(); preconditionFailure("swallowed failure") }
        catch is Problem {}
        do { try await queue.submit { 2 } play: { _ in preconditionFailure() }; preconditionFailure() }
        catch is CancellationError {}
        precondition(failures == 1)
        print("PASS loss of output route stops the queue without waiting for new speech")
    }

    // Use real translation and TTS. The optional route test plays silence.
    // Both utterances are ready at the start, modelling an existing backlog.
    static func synthesis(_ language:String, loop:Bool, serial:Bool = false) async throws {
        let voice = Voice()
        defer { voice.stop() }
        let reference = PlaybackReference()
        voice.reference = reference
        let session = TranslationSession(installedSource:.init(identifier:"ko"),target:.init(identifier:language))
        try await session.prepareTranslation()
        if loop {
            let sample = try await session.translate("준비되었습니다.").targetText
            _ = try await voice.render(sample,language:language)
        }
        let start = ProcessInfo.processInfo.systemUptime
        func now() -> Double { ProcessInfo.processInfo.systemUptime - start }
        var prepared = [Double](), starts = [Double](), ends = [Double]()
        var playerStarts = [Double]()
        for sentence in ["안녕하세요. 오늘은 날씨가 정말 좋습니다.","내일 회의는 몇 시에 시작합니까?"] {
            // Recreate the old serial schedule with the same models and player.
            if serial { try await voice.pipeline.finish() }
            try await voice.pipeline.submit {
                let translation = try await session.translate(sentence).targetText
                let sound = try await voice.render(translation,language:language)
                guard sound.duration > 0.3, let data = sound.data else { throw Problem("missing speech") }
                let copy = PlaybackReference()
                copy.appendPCM16Wave(data,rate:sound.format.sampleRate)
                // PlaybackReference compares against 16 kHz microphone frames,
                // not the native sample rate of the synthesized WAV.
                let rate = sound.format.sampleRate
                let pcm = data.withUnsafeBytes { bytes in
                    let samples = UnsafeRawBufferPointer(rebasing:bytes[44...]).bindMemory(to:Int16.self)
                    let count = Int(Double(samples.count)*16000/rate)
                    let mono = (0..<count).map { samples[Int(Double($0)*rate/16000)] }
                    return mono.withUnsafeBytes { Data($0) }
                }
                precondition(copy.matches(pcm),"control audio should match")
                precondition(!reference.matches(pcm),"unplayed audio became an echo")
                print(language,translation,sound.duration)
                prepared.append(now())
                if !loop { return sound }
                // Only the 44-byte WAV header reaches the route test. The PCM
                // is all zeros, even if another app opens the loopback device.
                var silent = Data(data.prefix(44))
                silent.append(Data(count:data.count-44))
                let muted = try AVAudioPlayer(data:silent)
                muted.volume = 0
                return muted
            } play: { sound in
                starts.append(now())
                if loop {
                    let probe = Task { @MainActor in
                        while sound.currentTime == 0 { try await Task.sleep(for:.milliseconds(3)) }
                        playerStarts.append(now() - sound.currentTime)
                    }
                    defer { probe.cancel() }
                    try await voice.play(sound)
                } else { try await Task.sleep(for:.seconds(sound.duration)) }
                ends.append(now())
            }
        }
        try await voice.pipeline.finish()
        precondition(starts.count == 2 && ends.count == 2 && starts[1] >= ends[0])
        print(language,"ready",prepared,loop ? "silent BlackHole requests" : "simulated starts",starts,"ends",ends)
        if loop {
            guard playerStarts.count == 2 else { throw Problem("unavailable player clock") }
            print(language,serial ? "serial" : "prefetch","estimated player gap (ms)",Int((playerStarts[1]-ends[0])*1000))
        }
    }

    static func main() async throws {
        try await ordering()
        try await cancellation()
        try await lostRoute()
        let loop = CommandLine.arguments.contains("--silent-loop")
        if loop {
            guard let id = Devices.loopID,
                  Devices.property(id,kAudioDevicePropertyDeviceIsRunningSomewhere,UInt32(1)) == 0 else {
                throw Problem("BlackHole 2ch is missing or in use")
            }
        }
        if loop || CommandLine.arguments.contains("--synthesis") {
            for lang in ["en","ja"] {
                if loop { try await synthesis(lang,loop:true,serial:true) }
                try await synthesis(lang,loop:loop)
            }
            await Kokoro.shared.reset()
        }
    }
}
