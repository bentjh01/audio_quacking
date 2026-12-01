# Findings

All experiments: 2026-11-29 to 2026-12-01, macOS 26.6.2 (25G83), 14" MacBook Pro M4 Pro, BlackHole 2ch, wired
"External Headphones" (3.5 mm). Calls were real FaceTime calls with another person.

## Summary
| Approach | Result | Evidence |
|---|---|---|
| A: system output → BlackHole → plain bridge → headphones | ❌ music muted (about −70 dB) inside BlackHole during a call | run 3 |
| A′: only FaceTime → BlackHole → bridge, music → headphones directly | ❌ music fine, but FaceTime's own audio inaudible in BlackHole | run 5 |
| A-variant: FaceTime → headphones, music → BlackHole → plain bridge | ❌ BlackHole fine, but the bridge's playback is ducked | run 4 |
| **C: FaceTime → headphones, music → BlackHole → our voice-processing unit's capture → plain output in the same process → headphones** | ✅ **music at normal volume during the call.** Limitation: only the music's LEFT channel is heard (that's the "thin bass") | runs 6, 10, 11, 15–17 |
| **C′: FaceTime → BlackHole → our VP bridge (`./quack`) → headphones, music → headphones directly** | ✅ **music in full stereo, call audible.** Mono capture doesn't matter for call audio. **But the built-in MacBook mic sounds quieter to the other person;** external mics (iPhone, wired) are fine | run 18 |
| B: process taps | not tested | n/a |

**Working model of FaceTime's ducking on this machine:**
- It applies to **clients playing to the output device FaceTime plays to**, not to every device. Users have
  reported that it hits all devices, but here apps on other devices kept their full level (runs 4 and 5).
- **Voice-processing processes are exempt**, including a plain output unit inside such a process (runs 6, 11).
- **Reading BlackHole outside a VP unit gets ducked** during a call when our VP unit also captures BlackHole
  (the helper process in run 15 read about 30 dB lower). So the music must be read by the VP unit's capture.
- **VP capture keeps only channel 0 (left)**, 8 dB down, and the channel map can't change that (runs 10, 16).
- If FaceTime plays to BlackHole, FaceTime's own audio is suppressed there (runs 3 and 5). Cause unknown.

## How to reproduce the working setup (Approach C)
**Quick way:** with the system output on your real device, run `./quack --switch` in a separate Terminal window.
It does steps 2–3 and 5 below itself, and restores the output when stopped. Then do steps 4, 6 and 7.
(Plain `./quack` is now the full-stereo variant C′ and leaves the system output alone; see run 18.)

Manual steps:
1. `brew install blackhole-2ch`. Allow the terminal app microphone access when macOS asks (needed to read BlackHole).
2. Check the devices: `swift tools/audio-state.swift`. **BlackHole's out-volume must be 100%.**
3. System Settings → Sound: **Output = BlackHole 2ch** (volume slider at max), **Input = MacBook Pro Microphone**.
4. Play music (any app; it now plays into BlackHole).
5. In a separate Terminal window (not `!` inside Claude Code, which blocks Claude Code), run:
   ```
   swift duck-test.swift BlackHole "External Headphones" --vp
   ```
   Expected header: `mode  : VOICE PROCESSING (Approach C): VoiceProcessingIO captures BlackHole 2ch (left channel only) ...`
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
- The levels are the **captured input** (BlackHole), before playback. Through `--vp` capture they read 8 dB lower
  than in plain mode (run 10), so compare `--vp` only with `--vp`.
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
1. ~~Repeat run 6~~ Done: the VP exemption held again in runs 11 and 15 (with the current `--split` layout).
2. **Other person's voice level:** confirm the call audio isn't lowered by our VP unit's own ducking (now advanced
   ducking + `.min`, run 17).
3. **Speakers:** run 6 used headphones only. On MacBook speakers, check for echo (the other person hearing the
   music) and whether FaceTime's echo cancellation still works. Use the same setup with `"MacBook Pro Speakers"`.
4. **Bass / level: cause found (runs 8–16): VP capture keeps only the left channel.** No fix with one BlackHole
   device; see the conclusions below. History: measured in run 7. The VP path is about 10–12 dB quieter, with about 1.7 dB of extra cut at
   60 Hz. Next: add make-up gain in `--vp` mode (watch for clipping: music near 0 dBFS would clip after +10 dB, so use
   a limiter, or gain only up to the measured loss). Check lower frequencies (30–40 Hz). Look for VP properties that
   change the output EQ.
   **Lead (user's hypothesis, 2026-11-29, untested):** BlackHole has a separate **input** volume, and it scales what
   is read from BlackHole as an input device (the user heard the level follow it with BlackHole as the system
   input). quack only set the *output* volume. It was found at 45% (−34.9 dB), and earlier `tools/audio-state.swift`
   didn't show it. The flat about 8 dB VP *capture* loss in run 7 would fit if the VP unit applies the input
   volume, or lowers it, while the plain HAL IOProc doesn't. (That `--auto` change was later removed, because the input
   and output volumes turned out to be one control.) To test: compare the level and the bass with the input volume at 100% against the
   old numbers.
   **Correction (2026-11-30):** BlackHole's input and output volumes are one linked control (always equal), so
   the "input volume" lead reduces to the known output-volume issue. The user reports the bass is still thin at a
   normal level, so the cause is not level.
   **Next experiment (run 8, `./quack --split`):** the VP unit still captures BlackHole but plays silence, and a plain
   AUHAL output unit in the same process plays the music. Questions: (a) is the bass back? If so, the VP *playback*
   path is the cause. (b) During a call, is the plain output in a VP process ducked? (Run 4's plain bridge was in a
   process without VP.)
   **Run 8 result (user, by ear):** `--split` (VP unit on the headphones, silent) was **still thin**, so the VP
   playback path is not the cause. Capture is 2 ch (not a mono fold-down). Remaining suspects: (1) the headphones
   device itself enters voice-processing mode while any VP unit is attached to it (it already drops to 48 kHz), so
   every client on it gets the voice EQ. (2) The VP capture of BlackHole cuts the bass.
   **Run 9 (next):** `./quack --split --vp-out "MacBook Pro Speakers"` attaches the silent VP unit to the speakers,
   so the headphones never enter VP mode. Bass back means (1). Still thin means (2), or that the VP mode is
   system-wide. Also check whether the music stays unducked during a call in this layout. Control:
   `./quack --plain` without a call should sound full.
   **Run 9 result (user, by ear):** `--plain` sounds full; `--split --vp-out "MacBook Pro Speakers"` is still thin.
   So the headphones' device mode is not the cause.
   **Run 10 (automated, loopback devices, no call, BlackHole set to 100% for the test and then put back):**
   **voice processing passes only the LEFT channel.**
   - Sweep 20 Hz–10 kHz through `--split`: flat, −8 dB at every frequency. Plain: flat, 0 dB. No EQ cut.
   - L=40 Hz, R=1 kHz from −40 to −1 dBFS: the loss is a constant 8 dB, so there's no compressor or limiter.
   - L/R: plain keeps the channels separate (a left-only tone reads −200 dB on R). VP capture gives
     **L = R (correlation 1.000)**: a left-only tone comes out on both channels at −8 dB, a **right-only tone gives
     silence**, and a tone on both channels also comes out at −8 dB (a sum would be 6 dB louder). So it's channel 0,
     copied to both sides, not a mono mix. **VP playback is different: a mono MIX** (re-verified 2026-11-30, see
     below).
   - **Just creating a VoiceProcessingIO instance** (`AudioComponentInstanceNew`, never initialized or started)
     makes every other input in the process read silence (−180 vs −26 dBFS without it). A VP unit with capture
     disabled (`EnableIO` input = 0) fails to initialize (−10875).
   **Conclusion (pending the user's A/B):** "thin" = only the music's left channel is heard (anything panned right
   is lost), plus the 8 dB level drop. It wasn't fixed by the settings tried (bypass, AGC, stereo formats).
   `kAudioOutputUnitProperty_ChannelMap` is untried. A partial fix to try: macOS Accessibility → Audio → "Play
   stereo audio as mono" would put an L+R mix into BlackHole's left channel, so VP carries a mono mix, not left-only.
   **A/B test:** `./quack --left` = plain bridge, left channel on both sides, no VP, same level. If it sounds as thin
   as `--vp`, the explanation is confirmed.
   **A/B result (user, 2026-11-30): `--left` sounds equally thin. Confirmed:** the bass loss is the missing right
   channel, not an EQ.
   **The only stereo design left:** a separate helper process reads BlackHole (stereo, plain IOProc) → shared memory
   → the VP process, which keeps an idle VP unit and plays the music through a plain AUHAL output. This works only if
   **a plain output in a VP process is not ducked during a call.** Untested. `./quack --split` tests exactly that:
   its music is mono, but its output unit is plain.
   **Run 11 (user, real call):** `./quack --split` (the VP unit on the headphones, playing silence; the music through
   a plain AUHAL output in the same process) **stays at full volume during a FaceTime call.** One trial. Runs 13 and 14
   contradict it, so it's being re-checked; don't rely on "the exemption covers every output of a VP process" yet.
   **Run 12 (automated, loopback devices): `--stereo`.** A helper process (`duck-test --capture-helper <id> <ch>`,
   no VP unit) reads BlackHole with a HAL IOProc and pipes interleaved Float32 to the main process. There, a ring
   feeds a plain AUHAL output, and an idle VP unit keeps the process a VP client. Result: **stereo kept** (left-only →
   left only, right-only → right only), flat 20 Hz–10 kHz. The helper exits with the bridge.
   - With the idle VP unit capturing BlackHole, the helper's reading was still −8 dB. **A VP unit capturing a device
     lowers that device's input by 8 dB for every process reading it**, not just its own. With `--vp-in "NoMachine
     Microphone"` (the VP capture on another device), the level is the same as plain (−29 dB rms for a −26 dBFS
     peak tone).
   - Open: which device the idle VP unit should capture on other machines. The real mic risks affecting FaceTime's
     mic (untested). Also: is `--stereo` unducked in a real call (expected from run 11, but the VP unit's capture
     device differs)?
   **Run 13 (user, real call):** `./quack --stereo --vp-in "NoMachine Microphone"` **is ducked.** Compared with run 11
   (not ducked), the VP unit's capture device changed (NoMachine Microphone Adapter, 44.1 kHz, instead of BlackHole,
   96 kHz), and so did the music's input path (the helper process). Next: `./quack --stereo` with the VP capture back
   on BlackHole. If it's unducked, the capture device decides the exemption, and the known, constant 8 dB loss can
   be made up with gain.
   **Run 14 (user, real call):** `./quack --stereo` (the VP capture back on BlackHole) **is also ducked.** It shares
   everything with run 11 except the helper process reading BlackHole and the AUHAL's sample source. So run 11 may
   have been a false positive.
   **Run 15 (user, one call, both modes back to back):** level column during the call: `--split` peak **−15 dBFS**
   (VP capture of BlackHole, normal music minus the known 8 dB). `--stereo` peak **−45 dBFS** (the helper's plain read
   of BlackHole). **In `--stereo` the ducking hits the INPUT side:** during a call, the non-VP helper reading BlackHole
   gets a signal about 30 dB lower, while the VP unit's own capture of the same device is untouched. The plain AUHAL
   output in the VP process is not the problem (run 11 stands). Note: run 4's plain bridge read BlackHole cleanly in a
   call, but then no VP unit was capturing BlackHole. Whether our VP capture of BlackHole (or our VP process existing)
   is what exposes other readers to ducking is untested.
   **Consequence:** BlackHole must be read through a VP unit's capture, which keeps only channel 0. Next idea: select
   the channel with `kAudioOutputUnitProperty_ChannelMap` on the VP unit's capture element, and get L and R through
   two VP captures (two units or two processes), then play both through the plain AUHAL output.
   **Re-verification (2026-11-30, no call, everything twice, results identical both times):**

   | Path | left-only tone | right-only tone | both channels |
   |---|---|---|---|
   | plain bridge (control) | L −29, R −200 | L −200, R −29 | −29 / −29 |
   | VP capture (`--split`) | −37 / −37 | **−200 / −200** | −37 / −37 |
   | VP playback (`vpplay2`) | −37 / −37 | **−37 / −37** | **−31 / −31** |

   (dB rms; the tone is −26 dBFS peak = −29 rms.) VP **capture** keeps channel 0 only. VP **playback** sums L+R
   to mono: one side alone gives −8 dB, both sides give 6 dB more. The earlier statement that playback was
   "single-channel" was an inference from a left-only test; it is a mix. Quack's `--vp` mode is still left-only,
   because the capture has already dropped R before the playback mix.
   **Run 16 (automated, no call): the channel map is not supported by VoiceProcessingIO.**
   `kAudioOutputUnitProperty_ChannelMap` returns −10879 (invalid property) from `AudioUnitGetPropertyInfo` and
   `AudioUnitSetProperty` at every scope (global, input, output) and element (0, 1), before and after
   `AudioUnitInitialize`. A plain AUHAL unit accepts it everywhere (reference check). Through `--split --vp-chmap`, the
   maps 0,1 / 1,0 / 1,1 / 1 all gave the unchanged result: left only, right silent.
   **Conclusion: with one BlackHole device, a VP capture can only ever carry BlackHole's channel 0.** Stereo through VP
   capture would need R placed in channel 0 of a *second* device: an aggregate system output with the speaker
   configuration set to L → device A ch 1, R → device B ch 1, and two VP captures. Untested and complex; it's unknown
   whether two VP captures can coexist and both escape ducking.
   **Run 17 (automated, no call): our VP unit ducks its own output.** With the VP unit on the same output device as
   the AUHAL playback (the default, as in the user's `--split` runs), the music read −45 dB instead of −37: our
   unit's other-audio ducking (`mEnableAdvancedDucking: false`, `.min`) lowered every other client on that device
   by a constant 8 dB, including our own playback. With `mEnableAdvancedDucking: true` it reads −37. Advanced ducking
   is now the default. Open: during a call, check the other person's voice. The old setting probably lowered it by
   8 dB constantly; advanced ducking may lower it only while music plays.

   **Cleanup (2026-11-30):** the `--split` layout is now what `--vp` does, and what `./quack` runs: VP unit
   captures BlackHole and plays silence, AUHAL output plays the music, advanced ducking. The experiment flags used in
   runs 8–17 (`--split`, `--vp-out`, `--left`, `--stereo` with its `--capture-helper` process, `--vp-in`,
   `--vp-chmap`) were removed and never committed. The descriptions above are enough to rebuild them.
5. **Approach B** (process taps) is untested. It could avoid the manual routing, but its playback would still need
   C's VP trick (run 4).
6. ~~Why FaceTime's own audio is suppressed in BlackHole (runs 3 and 5)~~ Probably explained: those readings came from
   a plain (non-VP) read of BlackHole, which run 15 showed gets ducked during a call. Read through the VP capture, the
   call audio comes through (run 18).

## Run 18 (user, 2026-11-30 to 12-01, several calls): reversed routing through the VP bridge (C′)
**Setup:** `./quack` running (its VP capture reads BlackHole). FaceTime **Video → Output → BlackHole 2ch**. The system
output set back to External Headphones, so the music plays to the headphones directly. Call audio path: FaceTime →
BlackHole → VP capture → AUHAL → headphones.
**Result:**
- The music stays at full level, in stereo and with full bass: FaceTime's ducking only hits clients on FaceTime's
  output device (BlackHole), and the music isn't on it. Call audio is mono anyway, so the left-only VP capture
  costs nothing. The user finds call voices already EQ'd for treble.
- **Problem: with the built-in MacBook Pro Microphone, the other person hears the user's voice reduced.**
  - Not our VP unit: still reduced with `./quack` stopped.
  - Not clock drift: an iPhone mic (Continuity, own clock) is not reduced.
  - **Not reduced with external mics** (iPhone, and a wired external mic).
**Conclusion (revised after the speaker control):** the reduction needs the built-in mic + BlackHole together.
Remaining hypotheses:
1. The built-in 3-mic array's tuning is calibrated for the built-in outputs (speakers, headphone jack). With an
   unknown output it falls back to a generic or conservative mode (e.g. no beamforming, stronger suppression).
   External mics get generic processing anyway, so they don't change.
2. Clock domain or sample rate: the built-in mic and the built-in outputs share one clock. BlackHole has its own
   clock and runs at 96 kHz (the speakers at 48 kHz). The built-in path may assume a synchronous pair.
Neither is changeable from inside FaceTime; hypothesis 2 might be testable by changing BlackHole's rate.
**Clock check (2026-12-01, automated, BlackHole set to 48 kHz by the user):** all built-in devices (MacBook Pro
Microphone, Speakers, External Headphones, External Microphone = the wired mic in the jack) share clock domain
1835100526. BlackHole reports domain 0 (its own clock). Measured true rates over 20 s (sample time vs host time,
no-op IOProcs): built-ins 47999.88–47999.89 Hz (−2.4 ppm), BlackHole 48000.03 Hz (+0.7 ppm). So the rates match
nominally but the clocks differ by about 3 ppm (about 9 samples a minute). The wired External Microphone is on the
built-in clock, so it has the same mismatch with BlackHole, yet it wasn't reduced. **So clock drift alone doesn't
explain the reduction.** The 48 kHz rate test is still open. To lock the clocks completely, FaceTime could play to an
aggregate device (Audio MIDI Setup) with the built-in device as clock source and drift correction on BlackHole.
**48 kHz result (user, real call):** with BlackHole at 48 kHz (matching the built-in devices), FaceTime → BlackHole,
the built-in mic and `./quack` running, **the voice is still reduced.** The sample rate isn't the cause, and the
clock check above already argues against drift. **Conclusion: hypothesis 1, the built-in mic array's tuning with an
unrecognised output.** Not changeable from outside FaceTime, as far as we know. Untested: Mic Mode → Wide Spectrum,
and an aggregate device (built-in clock) as FaceTime's output, though that's unlikely to help given the wired-mic
result. **Recommendation for C′: use an external mic.**
**Control (user, corrected report):** FaceTime output → **MacBook Pro Speakers**, built-in mic, `./quack` off:
**voice NOT reduced.** So it isn't generic speakerphone suppression. The reduction needs **both** the built-in mic
**and** BlackHole as FaceTime's output.
**Untested:** Control Center → Mic Mode (Wide Spectrum / Standard) with the built-in mic, and whether the built-in
mic's hardware input volume differs between the two FaceTime outputs (`tools/audio-state.swift` during a call).
**Practical options:** use an external mic with C′, or keep FaceTime on the headphones with C (left channel only).

**Launcher change for C′ (2026-12-01, commit 6536334):** C′ needs the system output on the real device, but
`--auto` switched it to BlackHole, and the user had to switch it back by hand. New duck-test flag `--no-switch`
(with `--auto`): BlackHole is still set to 100% (it now carries the call audio) and a crash-saved output is still
restored at launch, but the system output isn't switched. `./quack` now runs `--vp --auto --no-switch`, and
`./quack --switch` gives the old behaviour for setup C. **Verified by the user:** with `./quack`, the system output
stayed on the headphones.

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
- **A process running voice processing gets silence from any other input it opens**, and this starts as soon as the
  VP unit is *created* (run 10). A HAL IOProc on BlackHole read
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
