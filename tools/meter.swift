// meter.swift: print the peak level of an input device once per second (read-only, plays nothing).
//
// Usage: swift tools/meter.swift <input-device-substring> [seconds = 10]
// Example: swift tools/meter.swift BlackHole 30
//
// Reading a loopback device's input (BlackHole, NoMachine Audio Adapter) shows what is being played into it.
// Caveat: this uses AVAudioEngine, which macOS can silently move to the default input while another app
// (FaceTime) starts voice processing. Start it before the call, or trust duck-test's IOProc meter instead.
// Faster for repeated use: swiftc -O tools/meter.swift -o /tmp/meter

import AVFoundation
import CoreAudio

func deviceID(matching query: String) -> (AudioDeviceID, String)? {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                          mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / 4)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
    for id in ids {
        var nameAddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                  mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var nsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &nsize, &name) == noErr,
              let n = name?.takeRetainedValue() as String? else { continue }
        var cfgAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var csize: UInt32 = 0
        AudioObjectGetPropertyDataSize(id, &cfgAddr, 0, nil, &csize)
        if csize > 8 && n.lowercased().contains(query.lowercased()) { return (id, n) }
    }
    return nil
}

let args = CommandLine.arguments
guard args.count > 1, let (dev, devName) = deviceID(matching: args[1]) else {
    print("usage: swift tools/meter.swift <input-device-substring> [seconds]"); exit(1)
}
let seconds = args.count > 2 ? Int(args[2])! : 10

let engine = AVAudioEngine()
var id = dev
AudioUnitSetProperty(engine.inputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                     &id, UInt32(MemoryLayout<AudioDeviceID>.size))
let fmt = engine.inputNode.inputFormat(forBus: 0)   // not outputFormat: that stays stale after a device change
print("metering \(devName): \(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) ch")
var peak: Float = 0
var nans = 0
let sink = AVAudioSinkNode { _, n, abl in
    for b in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl)) {
        guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
        for i in 0..<Int(n) {
            let s = p[i]
            if !s.isFinite { nans += 1; continue }
            peak = max(peak, abs(s))
        }
    }
    return noErr
}
engine.attach(sink)
engine.connect(engine.inputNode, to: sink,
               format: AVAudioFormat(standardFormatWithSampleRate: fmt.sampleRate, channels: fmt.channelCount))
try! engine.start()
for _ in 0..<seconds {
    Thread.sleep(forTimeInterval: 1)
    let db = peak > 0 ? 20 * log10(peak) : -180
    print(Date().formatted(date: .omitted, time: .standard), String(format: "peak %6.1f dBFS", db),
          nans > 0 ? "(NaN samples: \(nans))" : "")
    peak = 0
    nans = 0
}
