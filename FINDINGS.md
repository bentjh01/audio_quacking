# Findings

All experiments: 2026-11-29, macOS 26.6.2 (25G83), 14" MacBook Pro M4 Pro, BlackHole 2ch, wired
"External Headphones" (3.5 mm). Calls were real FaceTime calls with another person.

## Summary
| Approach | Result | Evidence |
|---|---|---|
| A: system output → BlackHole → plain bridge → headphones | ❌ music muted (about −70 dB) inside BlackHole during a call | run 3 |
| A′: only FaceTime → BlackHole → bridge, music → headphones directly | ❌ music fine, but FaceTime's own audio inaudible in BlackHole | run 5 |
| A-variant: FaceTime → headphones, music → BlackHole → plain bridge | ❌ BlackHole fine, but the bridge's playback is ducked | run 4 |
| **C: FaceTime → headphones, music → BlackHole → our voice-processing unit → headphones** | ✅ **music at normal volume during the call** (side effect: less bass) | run 6 |
| B: process taps | not tested | n/a |

**Working model of FaceTime's ducking on this machine:**
- It applies to **clients playing to the output device FaceTime plays to**, not to every device. Users have
  reported that it hits all devices, but here apps on other devices kept their full level (runs 4 and 5).
- **Voice-processing clients are exempt** (run 6).
- If FaceTime plays to BlackHole, FaceTime's own audio is suppressed there (runs 3 and 5). Cause unknown.

## How to reproduce the working setup (Approach C)
**Quick way:** with the system output on your real device, run `./quack` in a separate Terminal window.
It does steps 2–3 and 5 below itself, and restores the output when stopped. Then do steps 4, 6 and 7.

Manual steps:
1. `brew install blackhole-2ch`. Allow the terminal app microphone access when macOS asks (needed to read BlackHole).
2. Check the devices: `swift tools/audio-state.swift`. **BlackHole's out-volume must be 100%.**
3. System Settings → Sound: **Output = BlackHole 2ch** (volume slider at max), **Input = MacBook Pro Microphone**.
4. Play music (any app; it now plays into BlackHole).
5. In a separate Terminal window (not `!` inside Claude Code, which blocks Claude Code), run:
   ```
   swift duck-test.swift BlackHole "External Headphones" --vp
   ```
   Expected header: `mode  : VOICE PROCESSING (Approach C): VoiceProcessingIO captures BlackHole 2ch (2 ch) ...`
   and the music audible in the headphones.
6. Start a FaceTime call. In FaceTime's menu bar: **Video → Output → External Headphones**. Microphone stays the system
   input.
7. Expected: music at the same loudness as before the call, the call audible, the other person hears you.
8. Ctrl+C to stop, then set the system output back to the headphones. The script doesn't restore it.

To see the failure for comparison, run step 5 without `--vp` (run 4): the music gets noticeably softer when the
call starts.

## Tools
| File | What it does |
|---|---|
| `duck-test.swift` | The bridge. `<input> <output>` names matched by substring, `--vp` for Approach C, `--list` for devices. Prints the level of the captured input once per second, plus `>>` event lines. |
| `tools/audio-state.swift` | Default devices, and every device's ID, sample rate, channels, output volume and mute. |
| `tools/tone.swift <device> [Hz] [s] [dBFS]` | Plays a sine tone (default −26 dBFS) into an output device, e.g. BlackHole. |
| `tools/meter.swift <device> [s]` | Read-only peak meter on an input device. On a loopback device, shows what is played into it. |

- `swift file.swift` takes several seconds to start. For timing-sensitive tests, compile first:
  `swiftc -O tools/tone.swift -o /tmp/tone`.
- **Loopback devices on this machine:** BlackHole 2ch, and NoMachine Audio Adapter (44.1 kHz, verified: a −26 dBFS
  tone in reads −26 out). Point the bridge's output at NoMachine and meter it to measure what the bridge plays.
- **Before running automated tests, make sure no FaceTime call or user-run bridge is active.** If one is, tones
  reach the user's ears and the readings are invalid. A MacBook Pro Microphone showing 3 input channels means a
  call is active.

## How to read duck-test's output
```
time      peak dBFS  rms dBFS  buffer  underruns/overruns/drift
22:45:58     -17.5     -30.1    1536  0/0/0  ███████████████████
22:46:15  >> input engine configuration change (...); rebuilding
```
- The levels are the **captured input** (BlackHole), before playback. Through `--vp` capture they read lower than in
  plain mode (see run 6), so compare `--vp` only with `--vp`.
- **Typical music level is about −20 dBFS peak / −30 rms. −180 means digital silence.**
- `>>` lines: default device changes, sample-rate and volume changes, device-list changes, engine
  reconfiguration and rebuilds.
- Flags: `[input STOPPED]`, `[output STOPPED]`, `[... callbacks STALLED]`, `[NaN samples ...]`.

## Experiments
Runs 1 and 2 used earlier script versions. Their bugs are fixed now, but they are why the script looks the way it does.

### 1. Runs at 22:24 and 22:32: bridge failures, not a ducking measurement
- Setup: system output → BlackHole, music → BlackHole → plain bridge → headphones, FaceTime on the default output.
- The music cut to nothing when the call was answered. The bridge had broken:
  - FaceTime's voice processing reconfigures audio. AVAudioEngine stops, and **its I/O units silently move back to
    the defaults**: input → `CADefaultDeviceAggregate-<pid>` (1 ch), output → the system default (BlackHole).
  - Bug: after setting the input device, `inputNode.outputFormat` still described the previous device (3 ch).
- The −80…−95 dBFS readings came from the wrong device and are not a ducking measurement.

### 2. Run at 22:44: output switched to BlackHole mid-call (confounded)
- Switching the system output mid-call also moved the engines. The device check rebuilt the bridge within about 1 s.
- Music about −60 dBFS peak in BlackHole, nothing audible. Confounded by the mid-call switch. Superseded by run 3.

### 3. Clean run at 22:45: everything on BlackHole (Approach A)
Setup: system output → BlackHole (100%), music → BlackHole → plain bridge → External Headphones. FaceTime uses the
default output (BlackHole). Music playing, then a call started. Nothing touched during the call.

| Phase | Time | Peak dBFS | RMS dBFS | Heard |
|---|---|---|---|---|
| Before call | 22:45:57–22:46:14 | about −20 | about −30 | music |
| **During call** | 22:46:16–22:46:28 | **about −77…−92** | **about −98…−105** | **nothing** |
| After call | 22:46:30–22:46:35 | about −19 | about −30 | music |

- The bridge was confirmed on BlackHole → headphones throughout. No volume changes were logged.
- **Result: the music is ducked about 65–70 dB inside BlackHole. Approach A cannot work.**
- FaceTime's own call audio was also nearly silent in BlackHole.

### 4. FaceTime → headphones, music → BlackHole → plain bridge → headphones
- Setup: as run 3, but FaceTime **Video → Output → External Headphones**.
- BlackHole level during the call: **about −20 dBFS peak, unchanged.** The music app was not ducked.
- It sounded softer in the headphones: **the bridge's own (non-VP) playback to FaceTime's device was ducked.**
- The call was heard normally.

### 5. Reversed routing (A′): FaceTime → BlackHole → bridge → headphones, music → headphones directly
- Setup: system output → External Headphones. FaceTime Video → Output → BlackHole 2ch. Plain bridge BlackHole →
  headphones. BlackHole volume 100%, not muted.
- **Music: full volume during the call** (the headphones were not FaceTime's device).
- **Call audio: about −73 dBFS peak in BlackHole, inaudible**, with the other person talking.
- **Result: A′ fails.** FaceTime's own output is suppressed when it plays to BlackHole. The cause is unknown and was
  not investigated: possibly voice processing on a loopback output device, or something BlackHole-specific.

### 6. Approach C: `--vp`. FaceTime → headphones, music → BlackHole → our VP unit → headphones
- Setup: see "How to reproduce" above.
- **Music stayed at normal volume during the call.** Run 4, the same routing with a plain bridge, was soft.
- The other person heard the user normally.
- **Side effect: noticeably less bass.**
- **Conclusion: our voice-processing client is not ducked by FaceTime's. Approach C works** (one run).
- Bass check with no call: 60 Hz and 1 kHz tones (−26 dBFS into BlackHole) drop by the same amount through VP
  capture, so **capture does not filter bass**. VP capture reads about 11 dB lower than plain mode, and quieter
  music sounds bass-light, so that may explain the loss.
- Playback measured in run 7 (below): the VP path is about 10–12 dB quieter overall, with only a slight extra low-end cut
  (about 1.7 dB at 60 Hz relative to 1 kHz).

### 7. `./quack` automated test (no call, no user audio)
Bridge output pointed at NoMachine Audio Adapter (loopback), test tones into BlackHole, NoMachine metered. Starting
output: External Headphones, BlackHole volume set to 50% beforehand to check the volume fix.
- **Restore works for every way of stopping:** Ctrl+C, SIGTERM and SIGHUP (closing the window) all restored External
  Headphones and exited. After `kill -9`, the output stayed on BlackHole, as expected. The next `./quack` launch printed
  "System output restored to External Headphones" before starting, and its Ctrl+C restored again.
- **BlackHole volume:** setting 100% right after switching the default output was undone while the bridge started (the
  VP unit initializing re-applies the device's remembered volume). Fixed by setting it again after the bridge starts,
  and re-checking 1 s later. Verified: 100% while running, 5 s later still 100%. After quack exits, macOS puts
  BlackHole back to its remembered volume (50% here). Harmless, because quack sets it again on every start.
- **Bug found and fixed:** `--auto` saved the bridge target as the device to restore. It now saves the output that was
  active before (falling back to the bridge target if the output was already BlackHole).
- Bass, playback side. The same tone into BlackHole, BlackHole at 50% (hence the low absolute levels):

  | Mode | 60 Hz captured → played | 1 kHz captured → played |
  |---|---|---|
  | plain | −58 → −58 | −58 → −58 |
  | `--vp` | −66 → −69.7 | −66 → −68.0 |

  So VP capture costs about 8 dB, flat. VP playback costs another 2–3.7 dB, slightly more at 60 Hz (about 1.7 dB of
  extra low cut). **Most of the "less bass" is probably the about 10–12 dB level drop** (quieter music sounds thinner),
  plus a small low-frequency roll-off.

## Open items
1. **Repeat run 6** to confirm it's reproducible.
2. **Other person's voice level:** confirm the call audio isn't lowered by our VP unit's own ducking (set to `.min`).
3. **Speakers:** run 6 used headphones only. On MacBook speakers, check for echo (the other person hearing the
   music) and whether FaceTime's echo cancellation still works. Use the same setup with `"MacBook Pro Speakers"`.
4. **Bass / level:** measured in run 7. The VP path is about 10–12 dB quieter, with about 1.7 dB of extra cut at
   60 Hz. Next: add make-up gain in `--vp` mode (watch for clipping: music near 0 dBFS would clip after +10 dB, so use
   a limiter, or gain only up to the measured loss). Check lower frequencies (30–40 Hz). Look for VP properties that
   change the output EQ.
5. **Approach B** (process taps) is untested. It could avoid the manual routing, but its playback would still need
   C's VP trick (run 4).
6. Why FaceTime's own audio is suppressed in BlackHole (runs 3 and 5). Only matters if the routing is redesigned.

## Implementation lessons (carry into the real app)
**AVAudioEngine**
- After setting `kAudioOutputUnitProperty_CurrentDevice` on `inputNode`, read `inputNode.inputFormat(forBus: 0)`.
  `outputFormat` stays stale (it still describes the previous device).
- When another app starts voice processing, or the system default output changes, AVAudioEngine's I/O units
  **silently move to the default devices**. `AVAudioEngineConfigurationChange` doesn't always fire. Poll
  `kAudioOutputUnitProperty_CurrentDevice` and rebuild when it's wrong. Setting a device also posts a
  configuration change, so only rebuild when something actually changed, to avoid a rebuild loop.
- Reading the input with a **HAL IOProc** (`AudioDeviceCreateIOProcIDWithBlock` on the device) avoids this: it
  can't be moved. duck-test uses this for the plain-mode input.

**Voice processing (Approach C)**
- `AVAudioEngine.outputNode.setVoiceProcessingEnabled(true)` **fails to initialize (−10875)** on this machine,
  whatever devices are set. Use the raw `kAudioUnitSubType_VoiceProcessingIO` unit.
- The raw unit initializes only if its **playback format (input scope, element 0) and capture format (output scope,
  element 1) share a sample rate**. Setting only the playback format gives −10875. 96 kHz stereo is accepted on
  both. While it runs, the output device's hardware rate becomes 48 kHz.
- **A process running voice processing gets silence from any other input it opens.** A HAL IOProc on BlackHole read
  −180 dBFS while another process read the same tone at −26. Fix: make **BlackHole the VP unit's own capture
  device** (element 1) and pull it in the input callback (`kAudioOutputUnitProperty_SetInputCallback` +
  `AudioUnitRender` on bus 1).
- Properties set: `kAUVoiceIOProperty_BypassVoiceProcessing` = 1,
  `kAUVoiceIOProperty_VoiceProcessingEnableAGC` = 0, `kAUVoiceIOProperty_MuteOutput` = 0 (1 would silence the
  capture), and `kAUVoiceIOProperty_OtherAudioDuckingConfiguration` = {advanced off, `.min`}.

**General**
- With BlackHole as the system output, the volume slider and keys scale BlackHole's own volume. At 18%, music read
  about −70 dBFS, and at 50% a tone lost about 32 dB. Keep it at 100%. Setting it right after switching the default
  output doesn't stick: the VP unit starting re-applies the remembered volume, so set it again after the bridge starts.
- stdout is block-buffered when piped to a file, so duck-test calls `setvbuf(stdout, nil, _IOLBF, 0)` for live logs.
- Device IDs change after replugging and reboots (the headphones went 175 → 174). Match devices by name.
- Never let the output land on the input device (BlackHole → bridge → BlackHole feeds back). duck-test refuses to run
  if it does.
- During a call, the MacBook Pro Microphone shows 3 input channels (voice-processing mode). It was 1 ch before the
  first call.
- NaN samples were seen once in BlackHole after a call. duck-test replaces them with silence and counts them.
