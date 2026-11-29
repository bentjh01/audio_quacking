// audio-state.swift: snapshot of the audio setup, to check before and during an experiment.
//
// Usage: swift tools/audio-state.swift
//
// Prints the default input and output devices, then every device with its ID, sample rate, channel counts,
// output volume and mute state. Things to check:
//   - BlackHole's output volume should be 100%: it scales everything passing through it.
//   - "MacBook Pro Microphone" showing 3 input channels means a voice-processing app (FaceTime call) is active.
//   - Device IDs change after reboots and replugging, so tools take device names, not IDs.

import CoreAudio
import Foundation

func addr(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
          _ element: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: element)
}

func name(_ id: AudioDeviceID) -> String {
    var a = addr(kAudioObjectPropertyName)
    var n: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &n) == noErr else { return "?" }
    return (n?.takeRetainedValue() as String?) ?? "?"
}

func systemDevice(_ s: AudioObjectPropertySelector) -> AudioDeviceID {
    var a = addr(s)
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
    return id
}

func channels(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
    var a = addr(kAudioDevicePropertyStreamConfiguration, scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return 0 }
    return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        .reduce(0) { $0 + Int($1.mNumberChannels) }
}

func rate(_ id: AudioDeviceID) -> Double {
    var a = addr(kAudioDevicePropertyNominalSampleRate)
    var r: Float64 = 0
    var size = UInt32(MemoryLayout<Float64>.size)
    AudioObjectGetPropertyData(id, &a, 0, nil, &size, &r)
    return r
}

func volume(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> String {
    var v = addr(kAudioDevicePropertyVolumeScalar, scope)
    guard AudioObjectHasProperty(id, &v) else { return "-" }
    var vol: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    AudioObjectGetPropertyData(id, &v, 0, nil, &size, &vol)
    var m = addr(kAudioDevicePropertyMute, scope)
    var mute: UInt32 = 0
    size = 4
    if AudioObjectHasProperty(id, &m) { AudioObjectGetPropertyData(id, &m, 0, nil, &size, &mute) }
    return "\(Int(vol * 100))%" + (mute != 0 ? " MUTED" : "")
}

print("default output: \(name(systemDevice(kAudioHardwarePropertyDefaultOutputDevice)))")
print("default input : \(name(systemDevice(kAudioHardwarePropertyDefaultInputDevice)))")
var a = addr(kAudioHardwarePropertyDevices)
var size: UInt32 = 0
AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
var ids = [AudioDeviceID](repeating: 0, count: Int(size) / 4)
AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
print("\n  id  name                              rate     in  out  in-volume    out-volume")
for id in ids {
    let padded = name(id).padding(toLength: 32, withPad: " ", startingAt: 0)
    print(String(format: "%4d  ", id) + padded
          + String(format: " %6.0f  %3d  %3d  ", rate(id), channels(id, kAudioObjectPropertyScopeInput),
                   channels(id, kAudioObjectPropertyScopeOutput))
          + volume(id, kAudioObjectPropertyScopeInput).padding(toLength: 12, withPad: " ", startingAt: 0)
          + " " + volume(id, kAudioObjectPropertyScopeOutput))
}
