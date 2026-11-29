# audio_quacking

Keep your music at full volume during FaceTime calls on macOS.

During a FaceTime call, macOS turns down every other app ("audio ducking"). There's no setting to turn this off.
audio_quacking routes your music through an audio path that FaceTime's ducking doesn't touch.

> **Status: experimental.** It works on one machine (MacBook Pro M4 Pro, macOS 26.6.2) and has been tested in a few
> calls, with headphones. Known limitation: you hear only the music's left channel, in mono, so it sounds thinner.
> There is no app yet, just a command-line bridge.

## How it works
FaceTime uses Apple's voice-processing audio unit, and that unit ducks other apps playing to the same output device.
Our tests found that **another app using voice processing itself is not ducked**. audio_quacking takes advantage of that:

```
music app ──► system output = BlackHole 2ch ──► audio_quacking (its own voice-processing unit) ──► headphones
FaceTime  ────────────────────────────────────────────────────────────────────────────────────────► headphones
```

1. Your apps play into [BlackHole](https://github.com/ExistentialAudio/BlackHole), a free virtual audio device.
2. audio_quacking reads BlackHole through its own voice-processing unit, with the processing bypassed. Because the
   process runs voice processing, FaceTime doesn't duck it, so it plays the music to your headphones through an
   ordinary output.
3. FaceTime plays straight to your headphones. Its ducking hits ordinary apps on that device, but not audio_quacking.

The simpler ideas fail: a plain bridge from BlackHole to the speakers, or routing FaceTime through BlackHole.
[FINDINGS.md](FINDINGS.md) explains why, with measurements.

## Requirements
- macOS 14 or later (tested on macOS 26.6.2, Apple silicon)
- Xcode or the Xcode Command Line Tools (`xcode-select --install`), for `swift` and `swiftc`
- BlackHole 2ch: `brew install blackhole-2ch`

## Getting started
### One-time setup
1. Install BlackHole: `brew install blackhole-2ch`
2. Make sure you have Xcode or the Command Line Tools: `xcode-select --install`
3. In FaceTime's menu bar, choose **Video → Output** and pick your headphones (or whatever you listen on).
   FaceTime remembers it.
4. Get the code:
   ```
   git clone https://github.com/bentjh01/audio_quacking.git
   cd audio_quacking
   ```

### Each time
1. Set your system output to your headphones. That's the device `./quack` bridges the music to.
2. In a Terminal window, from the `audio_quacking` folder, run:
   ```
   ./quack
   ```
   The first run compiles the bridge, which takes a few seconds. Later runs start instantly.
   Your terminal app will ask for **microphone access** once. Allow it: that's how it reads BlackHole.
   (It never uses your real microphone.)
3. Play music, then start your call. The music should stay at full volume.
4. Press **Ctrl+C** when you're done. Your system output switches back to your headphones automatically.

### Good to know
- **Don't use the volume keys** while it runs: they turn down BlackHole, not your headphones. Set the volume in
  your music app or on the headphones instead.
- You'll hear only the **left channel** of your music, so it sounds thinner (see [Known limitations](#known-limitations)).
- `./quack --plain` runs the bridge without voice processing, for comparison. That one gets ducked in calls.
- Problems? See [Troubleshooting](#troubleshooting).

### Options
```
./quack                          # bridge to your current output device
./quack "MacBook Pro Speakers"   # bridge to a named device (case-insensitive substring match)
./quack --plain                  # ordinary bridge without voice processing (gets ducked; for comparison)
```

While it runs, `./quack`:
- switches the system output to BlackHole 2ch and sets BlackHole's volume to 100%;
- prints the music level once per second (about −20 dBFS peak is typical);
- logs device changes as `>>` lines;
- rebuilds itself if macOS reconfigures the audio devices.

Your original output is restored on Ctrl+C, when the window is closed, or on the next launch after a crash.

## Known limitations
- **Left channel only (thinner sound).** Apple's voice-processing unit captures only the first channel of BlackHole,
  so you hear the left channel in both ears; anything panned right is lost. Reading BlackHole any other way gets
  ducked during calls, and the unit doesn't support choosing a channel, so there is no fix with one BlackHole
  device ([FINDINGS.md](FINDINGS.md), runs 10–16). The music is also about 8 dB quieter in the bridge.
- **Tested in a few calls, on headphones only.** On speakers, FaceTime's echo cancellation and the other person hearing your
  music haven't been checked.
- **FaceTime's output has to be set by hand** (step 1).
- **Volume keys:** while audio_quacking runs, the system volume controls BlackHole, not your headphones. Set your
  listening volume on the headphones before starting.
- Discord and Zoom haven't been tested.

## Repository layout
| Path | What it is |
|---|---|
| `quack` | One-command launcher. Compiles `duck-test.swift` into `.build/` when needed and runs it with `--vp --auto`. |
| `duck-test.swift` | The bridge. Run `swift duck-test.swift --list` to see devices. Arguments: `<input> <output> [--vp] [--auto]`. |
| `tools/audio-state.swift` | Shows the audio devices: defaults, sample rates, channels, volumes. |
| `tools/tone.swift` | Plays a test tone into a device: `swift tools/tone.swift BlackHole 440`. |
| `tools/meter.swift` | Read-only level meter on an input device: `swift tools/meter.swift BlackHole 10`. |
| `FINDINGS.md` | Experiment log: what was tried, measurements, how to reproduce, and Core Audio lessons. |
| `CLAUDE.md` | Project brief and constraints, used when developing with Claude Code. |

## Troubleshooting
- **No sound at all:** check the system output is BlackHole 2ch, and that `./quack` prints levels above −180. If the
  levels read −180, nothing is playing into BlackHole.
- **Very quiet:** BlackHole's volume should be 100% (`./quack` sets it). Check with `swift tools/audio-state.swift`.
- **"microphone access denied":** System Settings → Privacy & Security → Microphone → enable your terminal app,
  then restart the terminal.
- **Output stuck on BlackHole after a crash:** run `./quack` again and stop it (it restores the saved device), or
  choose your device in System Settings → Sound.

## How we got here
[FINDINGS.md](FINDINGS.md) has the full story: six experiments, from "a simple virtual-device bridge" (the music was
muted inside BlackHole during calls) to the voice-processing bridge that works. It also lists the Core Audio
behaviors worth knowing if you build something similar. For example, AVAudioEngine's I/O units silently move to
the default devices when another app starts voice processing, and a process running voice processing gets silence
from any other input it opens.
