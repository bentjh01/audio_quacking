#!/usr/bin/env swift
// duck-test.swift: experiment bridge for audio_quacking (see CLAUDE.md and FINDINGS.md).
//
// Bridges a virtual input (BlackHole 2ch) to a real output device and prints the level of the
// captured input once per second, plus ">>" lines for device events. Two modes:
//   plain : HAL IOProc on the input → ring buffer → AVAudioEngine → output device.
//           Its playback IS ducked by FaceTime when it shares FaceTime's output device (FINDINGS run 4).
//   --vp  : a raw VoiceProcessingIO unit captures the input (as its "mic"), with bypass on, AGC off and
//           other-audio ducking advanced + .min, and plays silence. A plain AUHAL output unit in the same process plays the
//           music. NOT ducked by FaceTime: a VP process is exempt (FINDINGS runs 6, 11, 15, Approach C).
//           Limitation: VP capture keeps only BlackHole's LEFT channel, 8 dB down (runs 10, 16).
//
// Working setup: system output = BlackHole 2ch, FaceTime Video → Output = the real device, then
//   swift duck-test.swift BlackHole "External Headphones" --vp
// Run it in a separate Terminal window. The terminal app needs microphone permission.
//
// Usage:
//   swift duck-test.swift                      # BlackHole → default/built-in output
//   swift duck-test.swift <input> <output>     # names matched by substring, case-insensitive
//   swift duck-test.swift --list               # list devices and exit
//   add --vp for the voice-processing bridge (Approach C)
//
// Note: CLAUDE.md asks for Core Audio helpers to live in AudioDevices.swift. This
// throwaway script is a single file so it runs with plain `swift`; the helpers move
// to AudioDevices.swift when the real app is built.

import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os

// MARK: - Core Audio device helpers

struct Device {
    let id: AudioDeviceID
    let name: String
    let inputChannels: Int
    let outputChannels: Int
}

func address(_ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func allDeviceIDs() -> [AudioDeviceID] {
    var addr = address(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}

func deviceName(_ id: AudioDeviceID) -> String {
    var addr = address(kAudioObjectPropertyName)
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr,
          let cf = name?.takeRetainedValue() else { return "?" }
    return cf as String
}

func channelCount(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
    var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                               alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
    let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return list.reduce(0) { $0 + Int($1.mNumberChannels) }
}

func isBuiltIn(_ id: AudioDeviceID) -> Bool {
    var addr = address(kAudioDevicePropertyTransportType)
    var transport: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport) == noErr else { return false }
    return transport == kAudioDeviceTransportTypeBuiltIn
}

func defaultOutputDeviceID() -> AudioDeviceID? {
    var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
          id != 0 else { return nil }
    return id
}

/// The device's master output volume (0...1), if it has one. BlackHole applies this to the
/// audio it passes through, so anything below 1 makes the bridged audio quieter.
func outputVolume(_ id: AudioDeviceID) -> Float? {
    var addr = address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput)
    guard AudioObjectHasProperty(id, &addr) else { return nil }
    var volume: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &volume) == noErr else { return nil }
    return volume
}

func allDevices() -> [Device] {
    allDeviceIDs().map {
        Device(id: $0, name: deviceName($0),
               inputChannels: channelCount($0, kAudioObjectPropertyScopeInput),
               outputChannels: channelCount($0, kAudioObjectPropertyScopeOutput))
    }
}

/// Points an AVAudioEngine I/O node (an AUHAL underneath) at a specific device.
func setDevice(of node: AVAudioIONode, to id: AudioDeviceID) -> OSStatus {
    guard let unit = node.audioUnit else { return kAudioUnitErr_Uninitialized }
    var id = id
    return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                &id, UInt32(MemoryLayout<AudioDeviceID>.size))
}

/// The device ID an AVAudioEngine I/O node is actually attached to right now.
func currentDeviceID(of node: AVAudioIONode) -> AudioDeviceID? {
    guard let unit = node.audioUnit else { return nil }
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                               &id, &size) == noErr else { return nil }
    return id
}

func currentDevice(of node: AVAudioIONode) -> String {
    guard let id = currentDeviceID(of: node) else { return "?" }
    return "\(deviceName(id)) [\(id)]"
}

// MARK: - Ring buffer (input engine → output engine), with level meter

/// Two engines on two device clocks: the input callback writes, the output callback reads.
/// Clock drift is handled crudely by dropping frames when the buffer grows too full and
/// re-priming when it runs dry. That's good enough for a listening test, not for production.
final class Ring: @unchecked Sendable {
    let channels: Int
    let capacity: Int
    let target: Int
    private let buf: [UnsafeMutablePointer<Float>]
    private var readIdx = 0
    private var writeIdx = 0
    private var fill = 0
    private var primed = false
    private let lockPtr: UnsafeMutablePointer<os_unfair_lock>

    // Stats (reset each time they're read)
    private var peak: Float = 0
    private var sumSquares: Double = 0
    private var sampleCount = 0
    private(set) var underruns = 0
    private(set) var overruns = 0
    private(set) var driftDrops = 0
    private(set) var writeCallbacks = 0   // never reset; the timer compares to spot stalls
    private(set) var readCallbacks = 0
    private(set) var nanSamples = 0        // never reset

    init(channels: Int, capacity: Int, target: Int) {
        self.channels = channels
        self.capacity = capacity
        self.target = target
        buf = (0..<channels).map { _ in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
            p.initialize(repeating: 0, count: capacity)
            return p
        }
        lockPtr = .allocate(capacity: 1)
        lockPtr.initialize(to: os_unfair_lock())
    }

    /// Accepts Float32 audio in any buffer layout: one buffer per channel (AVAudioEngine) or
    /// interleaved channels in one buffer (a HAL IOProc). `frames` is derived from the buffer when nil.
    func write(_ abl: UnsafePointer<AudioBufferList>, frames: Int? = nil) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl))
        guard list.count > 0 else { return }
        let firstStride = max(1, Int(list[0].mNumberChannels))
        let n = min(frames ?? Int(list[0].mDataByteSize) / (4 * firstStride), capacity)
        guard n > 0 else { return }
        os_unfair_lock_lock(lockPtr)
        defer { os_unfair_lock_unlock(lockPtr) }
        writeCallbacks &+= 1
        for c in 0..<channels {
            // Find which buffer holds channel c and where in its interleaved frame it sits.
            var b = 0, offset = c
            while b < list.count - 1 && offset >= Int(list[b].mNumberChannels) {
                offset -= Int(list[b].mNumberChannels)
                b += 1
            }
            let stride = max(1, Int(list[b].mNumberChannels))
            offset = min(offset, stride - 1)   // fewer source channels than ours: repeat the last one
            guard let src = list[b].mData?.assumingMemoryBound(to: Float.self) else { continue }
            let dst = buf[c]
            for i in 0..<n {
                var s = src[i * stride + offset]
                if !s.isFinite { nanSamples &+= 1; s = 0 }   // never pass NaN/inf to the speakers
                dst[(writeIdx + i) % capacity] = s
                let a = abs(s)
                if a > peak { peak = a }
                sumSquares += Double(s * s)
            }
            sampleCount += n
        }
        writeIdx = (writeIdx + n) % capacity
        fill += n
        if fill > capacity {
            overruns += 1
            let drop = fill - capacity
            readIdx = (readIdx + drop) % capacity
            fill = capacity
        } else if primed && fill > target * 4 {
            // Input clock is running faster than output: skip back to the target latency.
            driftDrops += 1
            let drop = fill - target
            readIdx = (readIdx + drop) % capacity
            fill = target
        }
    }

    func read(into abl: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let list = UnsafeMutableAudioBufferListPointer(abl)
        os_unfair_lock_lock(lockPtr)
        defer { os_unfair_lock_unlock(lockPtr) }
        readCallbacks &+= 1
        if !primed && fill >= target { primed = true }
        let n = primed ? min(frames, fill) : 0
        for (c, b) in list.enumerated() {
            guard let dst = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let src = buf[min(c, channels - 1)]
            for i in 0..<n { dst[i] = src[(readIdx + i) % capacity] }
            for i in n..<frames { dst[i] = 0 }
        }
        readIdx = (readIdx + n) % capacity
        fill -= n
        if primed && n < frames {
            underruns += 1
            primed = false
        }
    }

    /// Returns (peak dBFS, RMS dBFS, buffered frames) since the last call.
    func takeLevels() -> (peak: Double, rms: Double, fill: Int) {
        os_unfair_lock_lock(lockPtr)
        defer { os_unfair_lock_unlock(lockPtr) }
        let p = Double(peak)
        let rms = sampleCount > 0 ? (sumSquares / Double(sampleCount)).squareRoot() : 0
        peak = 0; sumSquares = 0; sampleCount = 0
        return (dB(p), dB(rms), fill)
    }
}

func dB(_ x: Double) -> Double { x > 1e-9 ? 20 * log10(x) : -180 }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("error: " + message + "\n").data(using: .utf8)!)
    exit(1)
}

// MARK: - Main

setvbuf(stdout, nil, _IOLBF, 0)   // line-buffered even when piped to a file or `tee`
var args = Array(CommandLine.arguments.dropFirst())
let useVP = args.contains("--vp")
let auto = args.contains("--auto")
/// --no-switch (with --auto): leave the system output where it is. For the full-stereo setup (FINDINGS run 18):
/// FaceTime plays to BlackHole, the music plays straight to the real device. BlackHole is still kept at 100%.
let noSwitch = args.contains("--no-switch")
args.removeAll { $0 == "--vp" || $0 == "--auto" || $0 == "--no-switch" }

// MARK: --auto: switch the system output to the input device (BlackHole) and always switch it back

func setDefaultOutput(_ id: AudioDeviceID) -> OSStatus {
    var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
    var id = id
    return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                      UInt32(MemoryLayout<AudioDeviceID>.size), &id)
}

func setOutputVolume(_ id: AudioDeviceID, _ volume: Float32) {
    var addr = address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput)
    guard AudioObjectHasProperty(id, &addr) else { return }
    var v = volume
    AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
}

/// The output to restore is saved by NAME (device IDs change across reboots), so a crash or a
/// closed terminal is repaired on the next launch.
let restoreDefaults = UserDefaults(suiteName: "audio_quacking.test")!
let restoreKey = "outputToRestore"
// One-time migration from the project's old name, so a leftover saved device is still restored.
if let legacy = UserDefaults(suiteName: "duck-dodger.test"), let name = legacy.string(forKey: restoreKey) {
    if restoreDefaults.string(forKey: restoreKey) == nil { restoreDefaults.set(name, forKey: restoreKey) }
    legacy.removeObject(forKey: restoreKey)
}

func restoreSavedOutput() {
    guard let name = restoreDefaults.string(forKey: restoreKey) else { return }
    if let dev = allDevices().first(where: { $0.name == name && $0.outputChannels > 0 }) {
        if setDefaultOutput(dev.id) == noErr { print("System output restored to \(name).") }
    } else {
        print("Could not find \"\(name)\" to restore; set the system output by hand.")
    }
    restoreDefaults.removeObject(forKey: restoreKey)
}

if auto { restoreSavedOutput() }   // left over from a crash or a killed run
let devices = allDevices()

func printDevices() {
    print("Devices:")
    for d in devices {
        print(String(format: "  [%3d] %@  (in: %d ch, out: %d ch)", d.id, d.name, d.inputChannels, d.outputChannels))
    }
}

if args.first == "--list" {
    printDevices()
    exit(0)
}

let inputQuery = (args.count > 0 ? args[0] : "BlackHole").lowercased()
guard let inDev = devices.first(where: { $0.inputChannels > 0 && $0.name.lowercased().contains(inputQuery) }) else {
    printDevices()
    fail("no input device matching \"\(inputQuery)\". Install BlackHole with: brew install blackhole-2ch")
}

let outCandidates = devices.filter { $0.outputChannels > 0 && $0.id != inDev.id }
let outDev: Device
if args.count > 1 {
    let q = args[1].lowercased()
    guard let d = outCandidates.first(where: { $0.name.lowercased().contains(q) }) else {
        printDevices()
        fail("no output device matching \"\(q)\"")
    }
    outDev = d
} else if let def = defaultOutputDeviceID(), let d = outCandidates.first(where: { $0.id == def }) {
    outDev = d   // current default output, as long as it isn't BlackHole itself
} else if let d = outCandidates.first(where: { isBuiltIn($0.id) }) {
    outDev = d   // usually "MacBook Pro Speakers"
} else if let d = outCandidates.first {
    outDev = d
} else {
    printDevices()
    fail("no output device found other than \(inDev.name)")
}

// Microphone permission is needed to read BlackHole. It's granted to the terminal app.
switch AVCaptureDevice.authorizationStatus(for: .audio) {
case .authorized:
    break
case .notDetermined:
    let sem = DispatchSemaphore(value: 0)
    var granted = false
    AVCaptureDevice.requestAccess(for: .audio) { granted = $0; sem.signal() }
    sem.wait()
    if !granted { fail("microphone access denied. Allow your terminal app in System Settings → Privacy & Security → Microphone.") }
default:
    fail("microphone access denied. Allow your terminal app in System Settings → Privacy & Security → Microphone, then restart the terminal.")
}

if auto && noSwitch {
    setOutputVolume(inDev.id, 1.0)
    print("System output left on \(defaultOutputDeviceID().map(deviceName) ?? "?") (not switched to \(inDev.name)).")
} else if auto {
    // Save first, then switch: if anything after this exits (fail(), Ctrl+C, SIGTERM, SIGHUP),
    // the atexit handler switches back. A hard crash is repaired on the next --auto launch.
    // Restore the output the user had before, not the bridge's target (they differ with `./quack "<device>"`).
    // If the output was already BlackHole (e.g. left over from a manual setup), fall back to the bridge target.
    let previous = defaultOutputDeviceID().flatMap { id in devices.first { $0.id == id } }
    let restoreTo = (previous.map { $0.id != inDev.id } ?? false) ? previous!.name : outDev.name
    restoreDefaults.set(restoreTo, forKey: restoreKey)
    atexit { restoreSavedOutput() }
    guard setDefaultOutput(inDev.id) == noErr else { fail("could not switch the system output to \(inDev.name)") }
    // BlackHole's volume scales everything passing through it, so it must be 100%. macOS re-applies the
    // device's remembered volume shortly after it becomes the default output, so set it, wait, and verify.
    var volumeOK = false
    for _ in 0..<10 {
        Thread.sleep(forTimeInterval: 0.2)
        setOutputVolume(inDev.id, 1.0)
        Thread.sleep(forTimeInterval: 0.1)
        if let v = outputVolume(inDev.id), v >= 0.99 { volumeOK = true; break }
    }
    print("System output switched to \(inDev.name)\(volumeOK ? " (volume 100%)" : ""). "
          + "It switches back to \(restoreTo) when you stop.")
}

struct BridgeError: Error, CustomStringConvertible { let description: String }

func defaultInputDeviceID() -> AudioDeviceID? {
    var addr = address(kAudioHardwarePropertyDefaultInputDevice)
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
          id != 0 else { return nil }
    return id
}

/// Approach C: Apple's VoiceProcessingIO unit, processing bypassed. macOS doesn't duck a voice-processing client
/// (or any output of its process) because of another one (FaceTime). It captures BlackHole and plays silence; the
/// music is played by AUHALOutput, because VP playback mixes stereo to mono and costs more level (FINDINGS run 10).
/// AVAudioEngine's voice-processing mode fails to initialize here (-10875), so this uses the unit directly.
/// Its playback side (input scope, element 0) and mic side (output scope, element 1) must share a
/// sample rate, or initialization fails.
/// Pulls the VP unit's "microphone" side (element 1) into the ring. Used because a process running
/// voice processing gets silence from any other input it opens (tested: a HAL IOProc on BlackHole read
/// -180 dBFS while another process read the same tone at -26 dBFS).
final class VPCapture {
    var unit: AudioUnit?
    let ring: Ring
    let maxFrames = 8192
    let buffers: UnsafeMutableAudioBufferListPointer

    init(ring: Ring, channels: Int) {
        self.ring = ring
        buffers = AudioBufferList.allocate(maximumBuffers: channels)
        for i in 0..<channels {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames)
            p.initialize(repeating: 0, count: maxFrames)
            buffers[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(maxFrames * 4), mData: p)
        }
    }

    func capture(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ ts: UnsafePointer<AudioTimeStamp>,
                 _ frames: UInt32) -> OSStatus {
        guard let unit, Int(frames) <= maxFrames else { return noErr }
        for i in 0..<buffers.count { buffers[i].mDataByteSize = frames * 4 }
        let s = AudioUnitRender(unit, flags, ts, 1, frames, buffers.unsafeMutablePointer)
        if s == noErr { ring.write(buffers.unsafePointer, frames: Int(frames)) }
        return s
    }
}

final class VPOutput {
    private let unit: AudioUnit
    private var disposed = false
    private let capture: VPCapture
    let captureChannels: Int

    init(output: AudioDeviceID, captureFrom inputDevice: AudioDeviceID, sampleRate: Double, channels: Int,
         ring: Ring) throws {
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                             componentSubType: kAudioUnitSubType_VoiceProcessingIO,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else {
            throw BridgeError(description: "VoiceProcessingIO unit not found")
        }
        var created: AudioUnit?
        let newErr = AudioComponentInstanceNew(comp, &created)
        guard newErr == noErr, let u = created else {
            throw BridgeError(description: "VP: could not create unit (OSStatus \(newErr))")
        }
        unit = u

        func set<T>(_ what: String, _ prop: AudioUnitPropertyID, _ scope: AudioUnitScope, _ element: UInt32,
                    _ value: T) throws {
            var v = value
            let s = AudioUnitSetProperty(u, prop, scope, element, &v, UInt32(MemoryLayout<T>.size))
            if s != noErr {
                AudioComponentInstanceDispose(u)
                throw BridgeError(description: "VP: setting \(what) failed (OSStatus \(s))")
            }
        }
        func pcm(_ ch: Int) -> AudioStreamBasicDescription {
            AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
                                            | kAudioFormatFlagIsNonInterleaved,
                                        mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                        mChannelsPerFrame: UInt32(ch), mBitsPerChannel: 32, mReserved: 0)
        }

        try set("output device", kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, output)
        // The VP unit's "microphone" is BlackHole: that's how we read it from inside a VP process.
        try set("capture device", kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 1, inputDevice)
        try set("playback format", kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, pcm(channels))
        // Ask for stereo capture; voice processing may only allow mono.
        var capChannels = channels
        var capFormat = pcm(channels)
        if AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &capFormat,
                                UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) != noErr {
            capChannels = 1
            try set("capture format (mono)", kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, pcm(1))
        }
        try set("bypass", kAUVoiceIOProperty_BypassVoiceProcessing, kAudioUnitScope_Global, 0, UInt32(1))
        try set("AGC off", kAUVoiceIOProperty_VoiceProcessingEnableAGC, kAudioUnitScope_Global, 0, UInt32(0))
        try set("capture unmuted", kAUVoiceIOProperty_MuteOutput, kAudioUnitScope_Global, 0, UInt32(0))
        try set("ducking", kAUVoiceIOProperty_OtherAudioDuckingConfiguration, kAudioUnitScope_Global, 0,
                // Advanced ducking: without it, our unit lowers all other audio on the output device by a constant
                // 8 dB, including our own AUHAL playback (FINDINGS run 17).
                AUVoiceIOOtherAudioDuckingConfiguration(mEnableAdvancedDucking: true, mDuckingLevel: .min))
        // The music is played by AUHALOutput; this unit's playback side only plays silence.
        try set("render callback (silent)", kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                AURenderCallbackStruct(inputProc: { _, flags, _, _, _, ioData in
                    guard let ioData else { return noErr }
                    for b in UnsafeMutableAudioBufferListPointer(ioData) {
                        if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) }
                    }
                    flags.pointee.insert(.unitRenderAction_OutputIsSilence)
                    return noErr
                }, inputProcRefCon: nil))

        let cap = VPCapture(ring: ring, channels: capChannels)
        cap.unit = u
        capture = cap
        captureChannels = capChannels
        try set("capture callback", kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 1,
                AURenderCallbackStruct(inputProc: { refCon, flags, ts, _, frames, _ in
                    Unmanaged<VPCapture>.fromOpaque(refCon).takeUnretainedValue().capture(flags, ts, frames)
                }, inputProcRefCon: Unmanaged.passUnretained(cap).toOpaque()))   // self keeps cap alive

        var s = AudioUnitInitialize(u)
        if s == noErr { s = AudioOutputUnitStart(u) }
        if s != noErr {
            AudioUnitUninitialize(u)
            AudioComponentInstanceDispose(u)
            throw BridgeError(description: "VP: initialize/start failed (OSStatus \(s))")
        }
    }

    var isRunning: Bool {
        guard !disposed else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0, &running, &size)
        return running != 0
    }

    var deviceID: AudioDeviceID? {
        guard !disposed else { return nil }
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                   &id, &size) == noErr else { return nil }
        return id
    }

    func stop() {
        guard !disposed else { return }
        disposed = true
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }
}

/// --vp playback: a plain AUHAL output unit pinned to the device. It converts the bridge's sample rate to
/// the device's (the VP unit switches the headphones to 48 kHz while it runs).
final class AUHALOutput {
    private let unit: AudioUnit
    private var disposed = false

    init(output: AudioDeviceID, sampleRate: Double, channels: Int, ring: Ring) throws {
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                             componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else { throw BridgeError(description: "AUHAL not found") }
        var created: AudioUnit?
        let newErr = AudioComponentInstanceNew(comp, &created)
        guard newErr == noErr, let u = created else {
            throw BridgeError(description: "AUHAL: could not create unit (OSStatus \(newErr))")
        }
        unit = u
        func set<T>(_ what: String, _ prop: AudioUnitPropertyID, _ scope: AudioUnitScope, _ element: UInt32,
                    _ value: T) throws {
            var v = value
            let s = AudioUnitSetProperty(u, prop, scope, element, &v, UInt32(MemoryLayout<T>.size))
            if s != noErr {
                AudioComponentInstanceDispose(u)
                throw BridgeError(description: "AUHAL: setting \(what) failed (OSStatus \(s))")
            }
        }
        try set("disable input", kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(0))
        try set("enable output", kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(1))
        try set("output device", kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, output)
        try set("format", kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
                                                | kAudioFormatFlagIsNonInterleaved,
                                            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0))
        try set("render callback", kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                AURenderCallbackStruct(inputProc: { refCon, _, _, _, frames, ioData in
                    guard let ioData else { return noErr }
                    Unmanaged<Ring>.fromOpaque(refCon).takeUnretainedValue().read(into: ioData, frames: Int(frames))
                    return noErr
                }, inputProcRefCon: Unmanaged.passUnretained(ring).toOpaque()))   // Bridge keeps the ring alive
        var s = AudioUnitInitialize(u)
        if s == noErr { s = AudioOutputUnitStart(u) }
        if s != noErr {
            AudioUnitUninitialize(u)
            AudioComponentInstanceDispose(u)
            throw BridgeError(description: "AUHAL: initialize/start failed (OSStatus \(s))")
        }
    }

    var isRunning: Bool {
        guard !disposed else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0, &running, &size)
        return running != 0
    }

    var deviceID: AudioDeviceID? {
        guard !disposed else { return nil }
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                   &id, &size) == noErr else { return nil }
        return id
    }

    func stop() {
        guard !disposed else { return }
        disposed = true
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }
}

func nominalRate(_ id: AudioDeviceID) -> Double {
    var addr = address(kAudioDevicePropertyNominalSampleRate)
    var rate: Float64 = 0
    var size = UInt32(MemoryLayout<Float64>.size)
    AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate)
    return rate
}

/// Reads the input device with a HAL IOProc, straight from the device. Unlike AVAudioEngine's input
/// node, macOS can't silently move this to another device when FaceTime (or our own VP unit) starts
/// voice processing.
final class HALInput {
    let device: AudioDeviceID
    private var procID: AudioDeviceIOProcID?

    init(device: AudioDeviceID, ring: Ring) throws {
        self.device = device
        var pid: AudioDeviceIOProcID?
        var s = AudioDeviceCreateIOProcIDWithBlock(&pid, device, nil) { _, inputData, _, _, _ in
            ring.write(inputData)
        }
        guard s == noErr, let pid else { throw BridgeError(description: "could not create input IOProc (OSStatus \(s))") }
        procID = pid
        s = AudioDeviceStart(device, pid)
        guard s == noErr else {
            AudioDeviceDestroyIOProcID(device, pid)
            procID = nil
            throw BridgeError(description: "could not start input device (OSStatus \(s))")
        }
    }

    var isRunning: Bool { procID != nil }

    func stop() {
        guard let pid = procID else { return }
        procID = nil
        AudioDeviceStop(device, pid)
        AudioDeviceDestroyIOProcID(device, pid)
    }
}

/// Plain: device IOProc → ring → AVAudioEngine source node → device.  --vp: VP unit capture → ring → AUHAL → device.
/// Built as a unit so it can be torn down and rebuilt when macOS reconfigures the devices.
final class Bridge {
    let input: HALInput?   // nil in --vp mode, where the VP unit captures BlackHole itself
    let outEngine = AVAudioEngine()
    let ring: Ring
    let sampleRate: Double
    let inChannels: Int
    let outRate: Double
    let outChannels: AVAudioChannelCount
    let vpOut: VPOutput?   // set in --vp mode: captures the input; outEngine is then unused
    let auhalOut: AUHALOutput?   // set in --vp mode: plays the music
    let builtAt = Date()
    /// Whether the output reported the requested device at build time. Only then does the
    /// "engines moved" check apply to the output (a VP unit might report an aggregate instead).
    private(set) var outPinned = true

    var outRunning: Bool {
        guard let vpOut, let auhalOut else { return outEngine.isRunning }
        return vpOut.isRunning && auhalOut.isRunning
    }
    var outDeviceID: AudioDeviceID? { auhalOut != nil ? auhalOut?.deviceID : currentDeviceID(of: outEngine.outputNode) }
    var outDeviceDescription: String { outDeviceID.map { "\(deviceName($0)) [\($0)]" } ?? "?" }

    init(input: Device, output: Device, vp: Bool) throws {
        sampleRate = nominalRate(input.id)
        inChannels = channelCount(input.id, kAudioObjectPropertyScopeInput)
        guard sampleRate > 0, inChannels > 0 else {
            throw BridgeError(description: "input device reports no usable format (\(sampleRate) Hz, \(inChannels) ch)")
        }
        let channels = min(inChannels, 2)
        let bridgeFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                         channels: AVAudioChannelCount(channels))!
        let ring = Ring(channels: channels, capacity: Int(sampleRate), target: Int(sampleRate * 0.02))  // 20 ms
        self.ring = ring
        let inputDevice = input
        self.input = vp ? nil : try HALInput(device: input.id, ring: ring)

        do {
            if vp {
                let v = try VPOutput(output: output.id, captureFrom: inputDevice.id, sampleRate: sampleRate,
                                     channels: channels, ring: ring)
                vpOut = v
                do {
                    auhalOut = try AUHALOutput(output: output.id, sampleRate: sampleRate, channels: channels, ring: ring)
                } catch { v.stop(); throw error }
                outRate = sampleRate
                outChannels = AVAudioChannelCount(channels)
            } else {
                vpOut = nil
                auhalOut = nil
                let err = setDevice(of: outEngine.outputNode, to: output.id)
                guard err == noErr else { throw BridgeError(description: "could not set output device (OSStatus \(err))") }
                let source = AVAudioSourceNode(format: bridgeFormat) { _, _, frameCount, abl in
                    ring.read(into: abl, frames: Int(frameCount))
                    return noErr
                }
                outEngine.attach(source)
                outEngine.connect(source, to: outEngine.mainMixerNode, format: bridgeFormat)
                outEngine.mainMixerNode.outputVolume = 1.0
                let outFormat = outEngine.outputNode.outputFormat(forBus: 0)
                outRate = outFormat.sampleRate
                outChannels = outFormat.channelCount
                try outEngine.start()
            }
        } catch {
            self.input?.stop()
            throw error
        }

        // Never play back into the input device: BlackHole → bridge → BlackHole is a feedback loop.
        if outDeviceID == input.id {
            stop()
            throw BridgeError(description: "output is on \(input.name) (feedback loop); refusing to run")
        }
        outPinned = outDeviceID == output.id
    }

    var inputRunning: Bool { input?.isRunning ?? outRunning }

    func stop() {
        input?.stop()
        auhalOut?.stop()
        if let vpOut { vpOut.stop() } else { outEngine.stop() }
    }
}

var bridge: Bridge
do {
    bridge = try Bridge(input: inDev, output: outDev, vp: useVP)
} catch {
    fail("bridge failed to start: \(error)")
}

print("""
Duck test running
  input : \(inDev.name)  (\(Int(bridge.sampleRate)) Hz, \(bridge.inChannels) ch)
  output: \(outDev.name)  (\(Int(bridge.outRate)) Hz, \(bridge.outChannels) ch), actually on \(bridge.outDeviceDescription)
  mode  : \(useVP ? "VOICE PROCESSING (Approach C): VoiceProcessingIO captures \(inDev.name) (left channel only), bypassed, AGC off, ducking advanced/min; a plain AUHAL unit plays it" : "plain playback")

\(noSwitch ? """
Full-stereo setup: in FaceTime set Video → Output → \(inDev.name) and Video → Microphone → an external mic
(once; FaceTime remembers it). Your music plays straight to \(outDev.name); the call comes through this bridge.
""" : """
\(auto ? "Play music, then start a FaceTime call." : "Set the system output to \"\(inDev.name)\", play music, then start a FaceTime call.")
In FaceTime, set Video → Output → \(outDev.name) (once; FaceTime remembers it).
""")
The level below is measured INSIDE \(inDev.name), before our bridge plays it.
Ctrl+C to stop.

time      peak dBFS  rms dBFS  buffer  underruns/overruns/drift
""")

/// With --auto, BlackHole must stay at 100%. Starting the bridge (the VP unit in particular) resets it to
/// its remembered value, so enforce it again after start, and once more a second later.
func enforceFullVolume() -> Bool {
    for _ in 0..<5 {
        setOutputVolume(inDev.id, 1.0)
        Thread.sleep(forTimeInterval: 0.1)
        if let v = outputVolume(inDev.id), v >= 0.99 { return true }
    }
    return false
}
if auto {
    _ = enforceFullVolume()
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
        if let v = outputVolume(inDev.id), v < 0.99 {
            event("\(inDev.name) volume was reset to \(Int(v * 100))%; setting it back to 100%")
            if !enforceFullVolume() { event("WARNING: could not set \(inDev.name) to 100%; turn the system volume to max") }
        }
    }
}

if let v = outputVolume(inDev.id), v < 0.99 {
    print("""
    WARNING: \(inDev.name) volume is \(Int(v * 100))%. It attenuates everything passing through it.
             With \(inDev.name) selected as output, turn the system volume to max, and set the
             listening volume on \(outDev.name) instead (select it, adjust, then switch back).

    """)
}

let timeFormatter = DateFormatter()
timeFormatter.dateFormat = "HH:mm:ss"
var silentSeconds = 0
var warnedSilent = false

func now() -> String { timeFormatter.string(from: Date()) }
func event(_ message: String) { print("\(now())  >> \(message)") }

// MARK: Event logging: shows what macOS changes when the call starts

func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
            _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ handler: @escaping () -> Void) {
    var addr = address(selector, scope)
    AudioObjectAddPropertyListenerBlock(object, &addr, DispatchQueue.main) { _, _ in handler() }
}

let system = AudioObjectID(kAudioObjectSystemObject)
listen(system, kAudioHardwarePropertyDefaultOutputDevice) {
    event("system default OUTPUT → \(defaultOutputDeviceID().map(deviceName) ?? "none")")
}
listen(system, kAudioHardwarePropertyDefaultInputDevice) {
    var addr = address(kAudioHardwarePropertyDefaultInputDevice)
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id)
    event("system default INPUT → \(deviceName(id))")
}
listen(system, kAudioHardwarePropertyDevices) { event("device list changed") }
for dev in [inDev, outDev] {
    listen(dev.id, kAudioDevicePropertyNominalSampleRate) {
        let rate = nominalRate(dev.id)
        if dev.id == inDev.id && rate != bridge.sampleRate {
            event("\(dev.name) sample rate → \(Int(rate)) Hz; rebuilding")
            scheduleRebuild(after: 0.3)
        } else {
            event("\(dev.name) sample rate → \(Int(rate)) Hz")
        }
    }
    listen(dev.id, kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput) {
        event("\(dev.name) volume → \(outputVolume(dev.id).map { "\(Int($0 * 100))%" } ?? "?")")
    }
}

// MARK: Rebuild the bridge when AVAudioEngine stops itself after a device reconfiguration

var rebuildPending = false
func scheduleRebuild(after delay: Double) {
    guard !rebuildPending else { return }
    rebuildPending = true
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        rebuildPending = false
        bridge.stop()
        do {
            bridge = try Bridge(input: inDev, output: outDev, vp: useVP)
            event("bridge rebuilt: input \(inDev.name) \(Int(bridge.sampleRate)) Hz "
                  + "\(bridge.inChannels) ch, output \(bridge.outDeviceDescription) \(Int(bridge.outRate)) Hz")
        } catch {
            event("bridge rebuild FAILED: \(error); retrying in 2 s")
            scheduleRebuild(after: 2)
        }
    }
}

NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { note in
    // Only the plain (non-VP) output uses AVAudioEngine now.
    guard bridge.vpOut == nil, (note.object as? AVAudioEngine) === bridge.outEngine else { return }
    let outRateNow = bridge.outEngine.outputNode.outputFormat(forBus: 0).sampleRate
    let running = bridge.outRunning
    let changed = outRateNow != bridge.outRate || (bridge.outPinned && bridge.outDeviceID != outDev.id)
    let detail = "out \(bridge.outDeviceDescription) \(Int(outRateNow)) Hz, running: \(running)"
    guard !running || changed else {
        // Fires right after (re)building because setting the device posts one; nothing to do.
        if Date().timeIntervalSince(bridge.builtAt) > 2 { event("output engine configuration change (\(detail)); no change, ignored") }
        return
    }
    event("output engine configuration change (\(detail)); rebuilding")
    scheduleRebuild(after: 0.5)
}

var lastRing: ObjectIdentifier?
var lastCounts = (0, 0)

let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now() + 1, repeating: 1)
timer.setEventHandler {
    let ring = bridge.ring
    let l = ring.takeLevels()
    let bar = String(repeating: "█", count: max(0, min(40, Int((l.rms + 60) / 1.5))))
    var status = ""
    if !bridge.inputRunning { status += " [input STOPPED]" }
    if !bridge.outRunning { status += " [output STOPPED]" }
    if ring.nanSamples > 0 { status += " [NaN samples in input: \(ring.nanSamples)]" }

    // macOS can silently move AVAudioEngine's output back to the default device (seen during a
    // FaceTime call). The input is a device IOProc and can't be moved.
    let outNow = bridge.outDeviceID
    if outNow == inDev.id {
        bridge.stop()
        fail("output is on \(inDev.name), which would feed back into itself. Stopped.")
    }
    if bridge.outPinned && outNow != outDev.id && !rebuildPending {
        event("output moved to \(bridge.outDeviceDescription); rebuilding")
        scheduleRebuild(after: 0.2)
    }

    let counts = (ring.writeCallbacks, ring.readCallbacks)
    if ObjectIdentifier(ring) == lastRing {
        if counts.0 == lastCounts.0 { status += " [input callbacks STALLED]" }
        if counts.1 == lastCounts.1 { status += " [output callbacks STALLED]" }
    }
    lastRing = ObjectIdentifier(ring)
    lastCounts = counts
    print(String(format: "%@  %8.1f  %8.1f  %6d  %d/%d/%d  %@%@",
                 now(), l.peak, l.rms, l.fill,
                 ring.underruns, ring.overruns, ring.driftDrops, bar, status))
    silentSeconds = l.peak <= -180 ? silentSeconds + 1 : 0
    if silentSeconds >= 5 && !warnedSilent {
        warnedSilent = true
        print(noSwitch
              ? "  (input is exactly silent: normal until a call starts with FaceTime's output set to \(inDev.name))"
              : "  (input is exactly silent: is the system output set to \(inDev.name), and is something playing?)")
    }
}
timer.resume()

// Ctrl+C, kill, and closing the terminal window all stop cleanly (and --auto restores the output via atexit).
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM, SIGHUP] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        bridge.stop()
        print("\nStopped.")
        if !auto { print("Remember to set the system output back to \(outDev.name).") }
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}

dispatchMain()
