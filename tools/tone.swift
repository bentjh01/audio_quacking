// tone.swift: play a sine tone into an output device (usually BlackHole) for testing the bridge.
//
// Usage: swift tools/tone.swift <output-device-substring> [freq Hz = 440] [seconds = 2.5] [peak dBFS = -26]
// Example: swift tools/tone.swift BlackHole 60
//
// Faster for repeated use: swiftc -O tools/tone.swift -o /tmp/tone   (startup of `swift` takes seconds)
// The default amplitude 0.05 is −26 dBFS peak, so readings elsewhere can be compared against −26.

import AVFoundation
import CoreAudio

func deviceID(matching query: String, scope: AudioObjectPropertyScope) -> (AudioDeviceID, String)? {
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
                                                 mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var csize: UInt32 = 0
        AudioObjectGetPropertyDataSize(id, &cfgAddr, 0, nil, &csize)
        if csize > 8 && n.lowercased().contains(query.lowercased()) { return (id, n) }   // has at least one stream
    }
    return nil
}

let args = CommandLine.arguments
guard args.count > 1, let (dev, devName) = deviceID(matching: args[1], scope: kAudioObjectPropertyScopeOutput) else {
    print("usage: swift tools/tone.swift <output-device-substring> [freq] [seconds] [peak dBFS]"); exit(1)
}
let freq = args.count > 2 ? Double(args[2])! : 440
let seconds = args.count > 3 ? Double(args[3])! : 2.5
let amplitude = pow(10, (args.count > 4 ? Double(args[4])! : -26) / 20)

let engine = AVAudioEngine()
var id = dev
AudioUnitSetProperty(engine.outputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                     &id, UInt32(MemoryLayout<AudioDeviceID>.size))
let sr = engine.outputNode.outputFormat(forBus: 0).sampleRate
var phase = 0.0
let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
let src = AVAudioSourceNode(format: fmt) { _, _, n, abl in
    let list = UnsafeMutableAudioBufferListPointer(abl)
    for i in 0..<Int(n) {
        let s = Float(amplitude * sin(phase))
        phase += 2 * .pi * freq / sr
        for b in list { b.mData!.assumingMemoryBound(to: Float.self)[i] = s }
    }
    return noErr
}
engine.attach(src)
engine.connect(src, to: engine.mainMixerNode, format: fmt)
try! engine.start()
print("playing \(Int(freq)) Hz at \(String(format: "%.1f", 20 * log10(amplitude))) dBFS into \(devName) for \(seconds) s")
Thread.sleep(forTimeInterval: seconds)
engine.stop()
