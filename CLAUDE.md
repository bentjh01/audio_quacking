# audio_quacking: avoid FaceTime audio ducking on macOS

## Goal
During a FaceTime call, macOS lowers the volume of every other app ("audio ducking"). It's usually reported as
about 20 dB, and we measured far more when the music shares FaceTime's device.
There is no system setting to turn this off, and the VoiceOver Utility "audio ducking" checkbox has no
effect on it. This project tries to keep other audio (music, DAW, videos) at full volume during calls.

**Machine:** 14" MacBook Pro, M4 Pro, macOS 26.6.2. Main case: FaceTime. Discord and Zoom are secondary.

## Current state (2026-11-29)
**A working method exists (Approach C), proven in one run. No app yet.** `FINDINGS.md` has the full record:
results, exact reproduction steps, open items and implementation lessons. Read it before changing anything.

Working setup:
```
music app ──► system output = BlackHole 2ch ──► our VoiceProcessingIO unit ──► External Headphones
              (captures BlackHole as its "mic",      (bypassed, ducking .min)
FaceTime  ──────────────────────────────────────────────────────────────────► External Headphones
              (FaceTime: Video → Output → External Headphones; mic = MacBook Pro Microphone)
```
Run it with **`./quack`** (or `./quack "MacBook Pro Speakers"`). The launcher compiles `duck-test.swift` into
`.build/` when it has changed, then runs it with `--vp --auto`. `--auto` switches the system output to BlackHole
at 100% and restores the previous output on exit, Ctrl+C, SIGTERM or SIGHUP. The device to restore is saved by
name in UserDefaults (suite `audio_quacking.test`), so a crash is repaired on the next `--auto` launch. Start it
while the system output is still your real device: that's the device it bridges to. `./quack --plain` runs the
non-VP bridge for comparison. The manual equivalent is `swift duck-test.swift BlackHole "External Headphones" --vp`.

**Next steps, in order** (details in FINDINGS "Open items"):
1. Repeat the working run.
2. Confirm the other person's voice isn't lowered.
3. Test on the speakers (echo).
4. Fix the bass loss.

Only then design the app. Approach B (process taps) is untested and could remove the manual routing.

## Files
| File | Purpose |
|---|---|
| `quack` | One-command launcher: builds `.build/duck-test` if needed and runs it with `--vp --auto`. |
| `duck-test.swift` | Experiment bridge. Plain mode: HAL IOProc on the input → ring buffer → AVAudioEngine → output. `--vp` mode: one raw VoiceProcessingIO unit captures the input and plays it. Prints the captured level once per second, logs device events (`>>`), and rebuilds itself when macOS moves or stops it. Run with `swift`, in a separate Terminal window. |
| `tools/audio-state.swift` | Snapshot of devices: defaults, IDs, sample rates, channels, volumes. |
| `tools/tone.swift` | Sine tone into an output device (default −26 dBFS). Used to test the signal path without the user. |
| `tools/meter.swift` | Read-only peak meter on an input device. Meter a loopback device to see what is played into it. |
| `FINDINGS.md` | Experiment log, reproduction steps, open items, implementation lessons. |

Testing yourself (no user needed): use `tools/tone.swift` into BlackHole, and point the bridge at
"NoMachine Audio Adapter" (a second loopback device on this machine), then meter it. **First check that no call or
user-run bridge is active:** a 3-channel MacBook Pro Microphone in `tools/audio-state.swift` means a call is on.
Anything involving a real call must be run by the user.

## What we know
Details and evidence are in `FINDINGS.md`.
- The ducking comes from Apple's voice-processing I/O (`kAudioUnitSubType_VoiceProcessingIO` /
  AVAudioEngine `setVoiceProcessingEnabled(true)`). It turns on when an app such as FaceTime
  uses voice processing, and it turns off when that unit is uninitialized.
- **On this machine, the ducking applies to clients playing to the output device FaceTime plays to.** Users have
  reported that it hits all devices, but apps on other devices kept their full level (runs 4 and 5).
- When the music shares FaceTime's output device, it is ducked by about 65–70 dB (effectively muted).
- **A voice-processing client is not ducked by FaceTime's voice processing** (run 6). This is what Approach C relies on.
- When FaceTime plays to BlackHole, FaceTime's own audio is suppressed there (runs 3 and 5). Cause unknown.
- FaceTime has no setting for this. Its ducking can't be configured from outside the app.
- `AVAudioVoiceProcessingOtherAudioDuckingConfiguration` / `kAUVoiceIOProperty_OtherAudioDuckingConfiguration`
  controls the ducking caused by *our own* voice processing. We set it to `.min`.

**Core Audio gotchas found (all detailed in FINDINGS "Implementation lessons"):**
- AVAudioEngine's I/O units silently move to the default devices when another app starts voice processing.
  Poll the current device and rebuild, or use a HAL IOProc for input.
- After setting an input device, read `inputNode.inputFormat`, not the stale `outputFormat`.
- AVAudioEngine's voice-processing mode fails with −10875 here. Use the raw VoiceProcessingIO unit, with
  matching sample rates on its playback (input scope, element 0) and capture (output scope, element 1) formats.
- A process running voice processing gets silence from its other inputs, so BlackHole must be the VP unit's own
  capture device.

## Step 0: test the idea before building ✅ done
`duck-test.swift` started as a minimal bridge (BlackHole → AVAudioEngine → speakers) to find out where the ducking
happens. Results: the music is ducked inside BlackHole when FaceTime shares the device. With FaceTime on the
headphones, BlackHole was clean but the plain bridge's playback was ducked. A voice-processing bridge is not ducked.
See FINDINGS runs 1–6.

## Candidate approaches
**A. Virtual device + plain bridge**: ❌ fails (run 3)
Menu-bar app: picks the real output device, bridges BlackHole to it, and switches the system output
to BlackHole when enabled (and back when disabled or on quit). Fails because FaceTime also plays to the
system output (BlackHole), and the music is muted there. With FaceTime moved to the headphones, the plain bridge's
playback is ducked instead (run 4).

**A′. Reversed routing**: ❌ fails (run 5)
Only FaceTime plays to BlackHole (FaceTime Video → Output → BlackHole 2ch). Everything else plays to the real
device, and a bridge carries the call audio to the real device. The music stays at full volume, but FaceTime's own
audio is suppressed in BlackHole (about −73 dBFS, inaudible).

**B. Core Audio process taps** (macOS 14.2+, no third-party driver): untested, not ruled out
Use `CATapDescription` + `AudioHardwareCreateProcessTap` to capture chosen apps' audio, with
`muteBehavior = .mutedWhenTapped` so the originals are silent, and play it from our process. This would avoid
switching the system output to BlackHole. The playback would still have to go through a VP unit as in C, because
non-VP playback to FaceTime's device is ducked (run 4). Also test whether a tap captures audio before ducking.

**C. Bridge through our own voice-processing unit**: ✅ works (run 6, one run)
System output → BlackHole. A raw VoiceProcessingIO unit captures BlackHole (as its "mic", element 1) and plays to
the real device (element 0), with bypass on, AGC off, `MuteOutput` = 0 and other-audio ducking `.min`.
FaceTime's output is set by hand to the real device. Open issues: less bass, untested on speakers (echo
cancellation), unconfirmed effect on the other person's voice level, and FaceTime's output must be set manually.

## Technical constraints
- Swift, SwiftUI menu-bar app (`MenuBarExtra`), macOS 14+ deployment target.
- Prefer AVAudioEngine; drop to the Core Audio C APIs (AudioObject*, AUHAL, VoiceProcessingIO) where needed.
  Keep all Core Audio helper code in one file (`AudioDevices.swift`). `duck-test.swift` is a single-file
  experiment, so its helpers are inline. Move them when building the app.
- Input/output devices on different clocks will drift. Use a ring buffer with drift correction
  (or `AVAudioEngine` with an aggregate device) before calling it production-ready. duck-test's ring buffer
  only drops frames crudely.
- Needs microphone permission (`NSMicrophoneUsageDescription`) to read BlackHole. Process taps need
  `NSAudioCaptureUsageDescription`.
- Always restore the user's original default output device on quit or crash (use a signal handler
  and save the previous device to UserDefaults). duck-test does this with `--auto`, saving the device by name.
- No kernel extensions and no SIP changes. Don't write a custom HAL driver unless BlackHole has
  proved insufficient.
- Match devices by name, not ID: IDs change after reboots and replugging.

## Working style
- Small steps. After each change, tell me exactly what to run and what to listen for, because only I can test it.
- Keep `FINDINGS.md` updated with each experiment: setup, result, conclusion.
- If an approach is proven impossible, say so plainly and stop rather than piling on workarounds.
- Run `duck-test.swift` in a separate Terminal window. With `!` inside Claude Code, it blocks the session until Ctrl+C.
