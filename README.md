# audio_quacking

Keep your music at full volume during FaceTime calls on macOS.

During a FaceTime call, macOS turns down every other app ("audio ducking"). There's no setting to turn this off.
audio_quacking routes your music through an audio path that FaceTime's ducking doesn't touch.

> **Status: experimental.** It works on one machine (MacBook Pro M4 Pro, macOS 26.6.2) and has been tested in a few
> calls, with headphones. In the basic setup you hear only the music's left channel, so it sounds thinner. The
> [full-stereo setup](#full-stereo-setup-fixes-the-thin-sound-needs-an-external-mic) fixes that if you use an external
> mic. There is no app yet, just a command-line bridge.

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

The simpler ideas fail: a plain bridge from BlackHole to the speakers, or routing FaceTime through BlackHole without
audio_quacking.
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
   ./quack --switch
   ```
   `--switch` makes it move the system output to BlackHole while it runs, so your music goes through it.
   The first run compiles the bridge, which takes a few seconds. Later runs start instantly.
   Your terminal app will ask for **microphone access** once. Allow it: that's how it reads BlackHole.
   (It never uses your real microphone.)
3. Play music, then start your call. The music should stay at full volume.
4. Press **Ctrl+C** when you're done. Your system output switches back to your headphones automatically.

### Full-stereo setup (fixes the thin sound, needs an external mic)
The basic setup above plays only your music's left channel (see [Known limitations](#known-limitations)). If you
use an **external microphone** (wired, or your iPhone), you can swap the routing instead: FaceTime goes through
audio_quacking, and your music plays straight to your headphones in full stereo.

```
music app ──► system output = headphones ─────────────────────────────────────────────► headphones (full stereo)
FaceTime  ──► Video → Output = BlackHole 2ch ──► audio_quacking ───────────────────────► headphones (call audio)
```

FaceTime only ducks apps playing to its own output device. With FaceTime on BlackHole, your music on the headphones
isn't touched. Call audio is mono anyway, so audio_quacking's left-channel limit costs nothing.

**One-time setup in FaceTime:**
1. **Video → Output → BlackHole 2ch.**
2. **Video → Microphone →** your external mic (not "MacBook Pro Microphone", see below).

**Each time:**
1. Set your system output to your headphones and run `./quack`. It leaves your system output where it is.
2. Play music and start your call. The music plays in full stereo, and you hear the call through audio_quacking.
3. Press **Ctrl+C** when you're done.

In this setup the volume keys control your headphones again, so you can use them.

**Why an external mic:** with FaceTime's output on BlackHole, the built-in MacBook microphone sounds noticeably
quieter to the other person. External mics (wired, or iPhone) are fine. It isn't caused by audio_quacking: it
happens with audio_quacking stopped too, and it isn't the sample rate or the clock. Most likely FaceTime's processing
for the built-in mic array behaves differently when its output is a device it doesn't recognise
([FINDINGS.md](FINDINGS.md), run 18). If you only have the built-in mic, use the basic setup.

### Good to know
- **Don't use the volume keys** while it runs (basic setup): they turn down BlackHole, not your headphones. Set the
  volume in your music app or on the headphones instead.
- In the basic setup you'll hear only the **left channel** of your music. Use the
  [full-stereo setup](#full-stereo-setup-fixes-the-thin-sound-needs-an-external-mic) to avoid that.
- `./quack --plain` runs the bridge without voice processing, for comparison. That one gets ducked in calls.
- Problems? See [Troubleshooting](#troubleshooting).

### Options
```
./quack                          # bridge BlackHole to your current output device (full-stereo setup)
./quack --switch                 # also switch the system output to BlackHole while it runs (basic setup)
./quack "MacBook Pro Speakers"   # bridge to a named device (case-insensitive substring match)
./quack --plain                  # ordinary bridge without voice processing (gets ducked; for comparison)
```

While it runs, `./quack`:
- sets BlackHole's volume to 100% (and with `--switch`, switches the system output to BlackHole 2ch);
- prints the music level once per second (about −20 dBFS peak is typical);
- logs device changes as `>>` lines;
- rebuilds itself if macOS reconfigures the audio devices.

With `--switch`, your original output is restored on Ctrl+C, when the window is closed, or on the next launch after
a crash.

## Known limitations
- **Left channel only (thinner sound).** Apple's voice-processing unit captures only the first channel of BlackHole,
  so you hear the left channel in both ears; anything panned right is lost. Reading BlackHole any other way gets
  ducked during calls, and the unit doesn't support choosing a channel ([FINDINGS.md](FINDINGS.md), runs 10–16).
  The music is also about 8 dB quieter in the bridge. **Fix:** the
  [full-stereo setup](#full-stereo-setup-fixes-the-thin-sound-needs-an-external-mic), which keeps the music off
  audio_quacking entirely.
- **Full-stereo setup needs an external mic.** With FaceTime's output on BlackHole, the built-in MacBook mic sounds
  quieter to the other person (run 18).
- **Tested in a few calls, on headphones only.** On speakers, FaceTime's echo cancellation and the other person hearing your
  music haven't been checked.
- **FaceTime's output has to be set by hand** (step 1).
- **Volume keys (basic setup):** while audio_quacking runs, the system volume controls BlackHole, not your
  headphones. Set your listening volume on the headphones before starting.
- Discord and Zoom haven't been tested.

## Repository layout
| Path | What it is |
|---|---|
| `quack` | One-command launcher. Compiles `duck-test.swift` into `.build/` when needed and runs it with `--vp --auto --no-switch` (`--switch` drops `--no-switch`). |
| `duck-test.swift` | The bridge. Run `swift duck-test.swift --list` to see devices. Arguments: `<input> <output> [--vp] [--auto] [--no-switch]`. |
| `tools/audio-state.swift` | Shows the audio devices: defaults, sample rates, channels, volumes. |
| `tools/tone.swift` | Plays a test tone into a device: `swift tools/tone.swift BlackHole 440`. |
| `tools/meter.swift` | Read-only level meter on an input device: `swift tools/meter.swift BlackHole 10`. |
| `FINDINGS.md` | Experiment log: what was tried, measurements, how to reproduce, and Core Audio lessons. |
| `CLAUDE.md` | Project brief and constraints, used when developing with Claude Code. |

## Troubleshooting
- **No sound at all:** check that `./quack` prints levels above −180. If they read −180, nothing is playing into
  BlackHole: in the basic setup, check the system output is BlackHole 2ch (`./quack --switch` does this); in the
  full-stereo setup, check FaceTime's Video → Output is BlackHole 2ch and the call has started.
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
