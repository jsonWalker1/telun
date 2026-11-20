// POC C driver (experiment only, not Bridgey): owns HFPilot's skywalk-hfp helper over its v3
// socket protocol and bridges call audio to this Mac's speaker and microphone.
//   hfp-driver pair KEY_DB HELPER LOG          -> phone pairs with "HFPilot", writes KEY_DB.addr
//   hfp-driver call KEY_DB HELPER LOG ADDRESS  -> connect, answer (a), hang up (h), quit (q)
// Commands come from stdin or from the FIFO KEY_DB.cmd. macOS Bluetooth must be OFF.

import AVFoundation
import Foundation

func log(_ text: String) {
    let time = ISO8601DateFormatter().string(from: Date())
    print("\(time) \(text)"); fflush(stdout)
}

func datagramPair() -> (Int32, Int32) {
    var fds: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else { log("socketpair failed"); exit(1) }
    var size: Int32 = 65536
    for fd in fds {
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    }
    return (fds[0], fds[1])
}

func spawn(_ args: [String], logPath: String, close parentEnds: [Int32]) -> pid_t {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o600)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)
    for fd in parentEnds { posix_spawn_file_actions_addclose(&actions, fd) }
    var pid: pid_t = 0
    let argv = args.map { strdup($0) } + [nil]
    let result = posix_spawn(&pid, args[0], &actions, nil, argv, environ)
    guard result == 0 else { log("spawn failed \(result)"); exit(1) }
    log("helper pid=\(pid)")
    return pid
}

func send(_ fd: Int32, _ text: String) {
    _ = text.withCString { Darwin.send(fd, $0, strlen($0), 0) }
}

func receiveLoop(_ fd: Int32, _ handler: @escaping (Data) -> Void) {
    Thread.detachNewThread {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { log("socket closed"); exit(0) }
            handler(Data(buffer[0..<n]))
        }
    }
}

func commandLoop(fifo: String, _ handler: @escaping (String) -> Void) {
    unlink(fifo); mkfifo(fifo, 0o600)
    Thread.detachNewThread {
        while let line = readLine() { handler(line.trimmingCharacters(in: .whitespaces)) }
    }
    Thread.detachNewThread {
        while true {
            // Opening a FIFO blocks until a writer appears; read until that writer closes.
            guard let handle = FileHandle(forReadingAtPath: fifo) else { sleep(1); continue }
            let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
            try? handle.close()
            for line in text.split(whereSeparator: \.isNewline) { handler(String(line).trimmingCharacters(in: .whitespaces)) }
        }
    }
}

func json(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

func waitForHelper(_ pid: pid_t) {
    DispatchQueue.global().async {
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        log("helper exited status=\(status)"); exit(0)
    }
}

// MARK: pair

func pair(keyDB: String, helper: String, logPath: String) {
    let (mine, child) = datagramPair()
    let pid = spawn([helper, "--pair", "180", "\(child)", keyDB], logPath: logPath, close: [mine])
    close(child); waitForHelper(pid)
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in send(mine, "ping") }
    receiveLoop(mine) { data in
        let event = json(data)
        switch event["event"] as? String {
        case "waiting": log("helper ready: on the phone open Bluetooth and pair with \"HFPilot\"")
        case "device": log("phone selected \(event["address"] ?? "?")")
        case "confirm":
            log("confirm: code \(event["code"] ?? "none") - compare with the phone and accept there")
            send(mine, "confirm \(event["id"] ?? 0)")
        case "connected":
            let address = event["address"] as? String ?? ""
            try? address.write(toFile: keyDB + ".addr", atomically: true, encoding: .utf8)
            log("PAIRED \(address)")
        default: log("event \(String(decoding: data, as: UTF8.self))")
        }
    }
    commandLoop(fifo: keyDB + ".cmd") { if $0 == "q" { send(mine, "cancel") } }
    RunLoop.main.run()
}

// MARK: call

final class Call {
    let control: Int32, audio: Int32
    let queue = DispatchQueue(label: "call")
    var serial = 0, state: [String: Any] = [:], rate = 0, pendingStart = false
    var epoch: UInt32 = 0, requested: UInt32 = 0, sent: UInt32 = 0
    var mic = Data(), rxPackets = 0
    var credits = 0, micBytes = 0, micPeak: Int16 = 0, txFrames = 0, lastStats = Date()
    let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    var playFormat: AVAudioFormat?

    init(control: Int32, audio: Int32) { self.control = control; self.audio = audio }

    func request(_ command: String, _ argument: String? = nil) {
        serial += 1
        let generation = state["generation"] as? Int ?? 0
        let text = "\(serial) \(command) \(generation)" + (argument.map { " \($0)" } ?? "")
        if command != "status" { log("-> \(text)") }
        send(control, text)
    }

    func onControl(_ data: Data) {
        let event = json(data)
        switch event["event"] as? String {
        case "ready": log("helper ready \(event)")
        case "working": log("controller working -> connect"); request("connect")
        case "ack":
            let status = event["status"] as? Int ?? -1
            if status != 0 || pendingStart { log("ack \(event["id"] ?? "?") status=\(status)") }
            if pendingStart && status != 0 && rate == 16000 { rate = 8000; request("audio-start", "8000"); return }
            if pendingStart { pendingStart = false; if status == 0 { startAudio() } else { rate = 0 } }
        case "state": onState(event)
        default: log("event \(String(decoding: data, as: UTF8.self))")
        }
    }

    func onState(_ new: [String: Any]) {
        let keys = ["slc", "sco", "call", "setup", "held", "accepted", "generation", "streaming"]
        let changed = keys.contains { "\(new[$0] ?? "")" != "\(state[$0] ?? "")" }
        state = new
        if changed { log("state " + keys.map { "\($0)=\(new[$0] ?? "-")" }.joined(separator: " ")) }
        let int = { (k: String) in new[k] as? Int ?? 0 }
        if int("setup") == 1 && int("call") == 0 && changed { log("INCOMING CALL - press a to answer on the Mac") }
        if int("accepted") == 1 && int("call") == 1 && int("sco") == 1 && int("streaming") == 0 && rate == 0 && !pendingStart {
            rate = 16000; pendingStart = true; request("audio-start", "16000")
        }
        if int("call") == 0 && int("setup") == 0 && rate != 0 { stopAudio() }
        if changed, let rx = new["rx_samples"], let tx = new["tx_samples"] {
            log("audio rx_samples=\(rx) tx_samples=\(tx) tx_silence=\(new["tx_silence_bytes"] ?? "-") tx_dropped=\(new["tx_dropped_bytes"] ?? "-") startup_silence=\(new["tx_startup_silence_bytes"] ?? "-")")
        }
    }

    func onAudio(_ data: Data) {
        let bytes = [UInt8](data)
        guard let kind = bytes.first else { return }
        if kind == 1, bytes.count > 9, let format = playFormat {
            let count = (bytes.count - 9) / 2
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            let out = buffer.floatChannelData![0]
            for i in 0..<count {
                let sample = Int16(bitPattern: UInt16(bytes[9 + 2 * i]) | UInt16(bytes[10 + 2 * i]) << 8)
                out[i] = Float(sample) / 32768
            }
            player.scheduleBuffer(buffer)
            rxPackets += 1
            if rxPackets == 1 || rxPackets % 500 == 0 { log("rx audio packets=\(rxPackets)") }
        } else if kind == 3, bytes.count == 9 {
            let newEpoch = bytes[1..<5].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }
            let total = bytes[5..<9].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }
            if newEpoch != epoch { epoch = newEpoch; sent = 0 }
            requested = total
            credits += 1
            if credits == 1 { log("first tx credits epoch=\(epoch) requested=\(total)") }
            pump()
        }
    }

    // Sends whole 20 ms mic frames while the helper has granted credits.
    func pump() {
        guard rate != 0 else { return }
        let frameBytes = rate / 25
        while sent < requested && mic.count >= frameBytes {
            var packet = Data()
            withUnsafeBytes(of: epoch.littleEndian) { packet.append(contentsOf: $0) }
            packet.append(mic.prefix(frameBytes)); mic.removeFirst(frameBytes)
            _ = packet.withUnsafeBytes { Darwin.send(audio, $0.baseAddress, packet.count, 0) }
            sent += 1; txFrames += 1
        }
    }

    func startAudio() {
        log("STREAMING at \(rate) Hz: call audio -> Mac speaker, Mac mic -> call")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false)!
        playFormat = format
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let voiceProcessing = ProcessInfo.processInfo.environment["NOVP"] == nil
        do { try engine.inputNode.setVoiceProcessingEnabled(voiceProcessing) } catch { log("voice processing toggle failed: \(error)") }
        let input = engine.inputNode.outputFormat(forBus: 0)
        log("mic format \(input) voiceProcessing=\(voiceProcessing) permission=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) (3 = granted)")
        // The voice-processing input can be multichannel; take one channel by hand instead of
        // letting the converter downmix (that produced pure silence on this Mac).
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.sampleRate, channels: 1, interleaved: false)!
        let micFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: true)!
        guard let converter = AVAudioConverter(from: mono, to: micFormat) else { log("no mic converter for \(input)"); return }
        var channelPeaks = [Float](repeating: 0, count: Int(input.channelCount)), lastPeakLog = Date()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: input) { [weak self] buffer, _ in
            guard let self, let channels = buffer.floatChannelData,
                  let single = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength) else { return }
            let frames = Int(buffer.frameLength)
            for c in 0..<channelPeaks.count { for i in 0..<frames { channelPeaks[c] = max(channelPeaks[c], abs(channels[c][i])) } }
            if Date().timeIntervalSince(lastPeakLog) > 2 {
                log("mic channel peaks " + channelPeaks.map { String(format: "%.3f", $0) }.joined(separator: " "))
                channelPeaks = channelPeaks.map { _ in 0 }; lastPeakLog = Date()
            }
            let pick = Int(ProcessInfo.processInfo.environment["MICCH"] ?? "0") ?? 0
            single.frameLength = buffer.frameLength
            single.floatChannelData![0].update(from: channels[min(pick, channelPeaks.count - 1)], count: frames)
            let capacity = AVAudioFrameCount(Double(frames) * micFormat.sampleRate / input.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: capacity) else { return }
            var fed = false
            converter.convert(to: out, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true; status.pointee = .haveData; return single
            }
            let data = Data(bytes: out.int16ChannelData![0], count: Int(out.frameLength) * 2)
            self.queue.async {
                self.mic.append(data); self.micBytes += data.count
                data.withUnsafeBytes { raw in for v in raw.bindMemory(to: Int16.self) { self.micPeak = max(self.micPeak, v == Int16.min ? Int16.max : abs(v)) } }
                if Date().timeIntervalSince(self.lastStats) > 2 {
                    log("mic bytes=\(self.micBytes) peak=\(self.micPeak) credits=\(self.credits) requested=\(self.requested) sent=\(self.sent) txFrames=\(self.txFrames) queued=\(self.mic.count)")
                    self.lastStats = Date(); self.micPeak = 0
                }
                let limit = self.rate / 5 * 2 // keep at most 200 ms of mic latency
                if self.mic.count > limit { self.mic.removeFirst(self.mic.count - limit) }
                self.pump()
            }
        }
        do { try engine.start(); player.play() } catch { log("audio engine failed: \(error)") }
    }

    func stopAudio() {
        log("call ended, audio stopped")
        engine.inputNode.removeTap(onBus: 0); player.stop(); engine.stop()
        rate = 0; mic.removeAll(); rxPackets = 0
    }

    func command(_ key: String) {
        switch key {
        case "a": request("answer")
        case "h": request("hangup")
        case "s": log("state \(state.filter { !$0.key.hasPrefix("caller_") })")
        case "q": request("quit")
        default: break
        }
    }
}

func call(keyDB: String, helper: String, logPath: String, address: String) {
    let (control, childControl) = datagramPair()
    let (audio, childAudio) = datagramPair()
    let pid = spawn([helper, "--agent", "0", address, "\(childControl)", "\(childAudio)", keyDB, "v3", "auto"],
                    logPath: logPath, close: [control, audio])
    close(childControl); close(childAudio); waitForHelper(pid)
    let call = Call(control: control, audio: audio)
    receiveLoop(control) { data in call.queue.async { call.onControl(data) } }
    receiveLoop(audio) { data in call.queue.async { call.onAudio(data) } }
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in call.queue.async { call.request("status") } }
    commandLoop(fifo: keyDB + ".cmd") { key in call.queue.async { call.command(key) } }
    signal(SIGINT) { _ in exit(0) }
    RunLoop.main.run()
}

let args = CommandLine.arguments
switch (args.count > 1 ? args[1] : "", args.count) {
case ("pair", 5): pair(keyDB: args[2], helper: args[3], logPath: args[4])
case ("call", 6): call(keyDB: args[2], helper: args[3], logPath: args[4], address: args[5])
default: print("usage: hfp-driver pair KEY_DB HELPER LOG | call KEY_DB HELPER LOG ADDRESS"); exit(2)
}
