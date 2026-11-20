// HFP AUDIO POC (experiment only, not part of Bridgey): can this Mac be the phone's Bluetooth
// hands-free unit, so a call's audio plays on the Mac speaker and uses the Mac microphone?
// Uses the public IOBluetoothHandsFreeDevice API (Mac = HFP Hands-Free, phone = Audio Gateway).
// No Bridgey code, protocol, pairing or crypto involved: the phone must already be paired with
// this Mac in System Settings -> Bluetooth.
//
// Build: swiftc -O -o hfp-poc experiments/hfp-audio-poc/HfpPoc.swift -framework IOBluetooth
// Run:   ./hfp-poc "Galaxy S23 Ultra"
// Keys:  a = accept call (audio to Mac), e = end call, m = audio to Mac, p = audio to phone,
//        s = open SCO, x = close SCO, q = quit

import Foundation
import IOBluetooth

func log(_ message: String) {
    let time = ISO8601DateFormatter().string(from: Date())
    print("\(time) \(message)")
    fflush(stdout)
}

final class Poc: NSObject, IOBluetoothHandsFreeDeviceDelegate {
    var handsFree: IOBluetoothHandsFreeDevice?

    func start(name: String) {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        log("paired devices: \(paired.map { $0.name ?? "?" })")
        guard let phone = paired.first(where: { $0.name == name }) else {
            log("no paired device named \(name)")
            exit(1)
        }
        guard let device = IOBluetoothHandsFreeDevice(device: phone, delegate: self) else {
            log("IOBluetoothHandsFreeDevice init failed")
            exit(1)
        }
        handsFree = device
        // IOBluetoothHandsFreeDeviceFeatures bits: EC/NR (1<<0), three-way (1<<1), CLI (1<<2),
        // remote volume (1<<4), enhanced call status (1<<5).
        device.supportedFeatures = (1 << 0) | (1 << 1) | (1 << 2) | (1 << 4) | (1 << 5)
        log("connecting service level (RFCOMM) to \(name)")
        device.connect()
    }

    func command(_ key: String) {
        guard let device = handsFree else { return }
        switch key {
        case "a": log("acceptCall"); device.acceptCall()
        case "e": log("endCall"); device.endCall()
        case "m": log("transferAudioToComputer"); device.transferAudioToComputer()
        case "p": log("transferAudioToPhone"); device.transferAudioToPhone()
        case "s": log("connectSCO"); device.connectSCO()
        case "x": log("disconnectSCO"); device.disconnectSCO()
        case "q": device.disconnect(); exit(0)
        default: break
        }
    }

    // MARK: IOBluetoothHandsFreeDelegate
    func handsFree(_ device: IOBluetoothHandsFree!, connected status: NSNumber!) {
        log("SLC connected status=\(status ?? -1) (0 = ok)")
    }
    func handsFree(_ device: IOBluetoothHandsFree!, disconnected status: NSNumber!) {
        log("SLC disconnected status=\(status ?? -1)")
    }
    func handsFree(_ device: IOBluetoothHandsFree!, scoConnectionOpened status: NSNumber!) {
        log("SCO opened status=\(status ?? -1) - call audio should now be on this Mac")
    }
    func handsFree(_ device: IOBluetoothHandsFree!, scoConnectionClosed status: NSNumber!) {
        log("SCO closed status=\(status ?? -1)")
    }

    // MARK: IOBluetoothHandsFreeDeviceDelegate
    func handsFree(_ device: IOBluetoothHandsFreeDevice!, isServiceAvailable available: NSNumber!) {
        log("service available=\(available ?? -1)")
    }
    func handsFree(_ device: IOBluetoothHandsFreeDevice!, isCallActive active: NSNumber!) {
        log("call active=\(active ?? -1)")
    }
    func handsFree(_ device: IOBluetoothHandsFreeDevice!, callSetupMode mode: NSNumber!) {
        log("call setup=\(mode ?? -1) (1 incoming, 2 outgoing, 3 alerting, 0 none)")
    }
    func handsFree(_ device: IOBluetoothHandsFreeDevice!, incomingCallFrom number: String!) {
        // Identity-free: only whether a number was reported.
        log("incoming call, number reported=\(!(number ?? "").isEmpty)")
    }
    func handsFree(_ device: IOBluetoothHandsFreeDevice!, ringAttempt: NSNumber!) {
        log("ring")
    }
    func handsFree(_ device: IOBluetoothHandsFreeDevice!, unhandledResultCode resultCode: String!) {
        log("unhandled result \(resultCode ?? "")")
    }
}

let name = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Galaxy S23 Ultra"
let poc = Poc()
poc.start(name: name)
let input = FileHandle.standardInput
input.readabilityHandler = { handle in
    guard let text = String(data: handle.availableData, encoding: .utf8) else { return }
    for key in text.split(whereSeparator: \.isNewline) {
        let command = String(key).trimmingCharacters(in: .whitespaces)
        DispatchQueue.main.async { poc.command(command) }
    }
}
RunLoop.main.run()
