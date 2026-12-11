# Smeartronics

Smeartronics is a tape-loop effect, built as an Audio Unit v3 for macOS and iOS. It
smears what you play, records it onto a loop of tape 3–15 seconds long, and plays it
back each time around. Each pass comes back a little quieter, darker and more worn,
so new phrases layer over fading old ones.

It runs in mono, stereo and surround (up to 7.1), and can upmix a mono or stereo
source into a surround layout.

## How it works

For each channel, the signal path is:

1. **Smear.** A diffuser blurs the input before it reaches the tape.
2. **Record.** The smeared signal is written to the tape loop, together with the
   loop's own playback fed back through high- and low-cut filters and tape
   saturation.
3. **Playback.** The loop plays forward, in reverse, or a blend of both. Wow and
   flutter wobble the tape speed.
4. **Output.** A spreader widens the loops across the channels, and the result is
   mixed with the dry signal.

Every channel has its own loop, so panning and surround placement carry through
into the repeats. The tape transport (loop time, wow and flutter, feedback, freeze
and clear) is shared, so the channels stay in time with each other.

## Controls

| Group | Control | Range | Default | What it does |
|---|---|---|---|---|
| Smear | Smear | 0–100 % | 35 % | How much the input is blurred before it is recorded |
| | Smear Length | 0–100 % | 50 % | How long the blur is |
| Tape | Loop Time | 3–15 s | 7.5 s | Length of the loop. Changing it glides the tape speed, like varispeed |
| | Feedback | 0–110 % | 88 % | How much of each pass is kept on the next one. Above 100 % the loop builds up, held back by the tape saturation |
| | Record Level | 0–100 % | 70 % | How loudly new input is recorded onto the tape |
| | Tape Drive | 0–100 % | 45 % | Tape saturation on the loop |
| | Wow & Flutter | 0–100 % | 25 % | Slow and fast wobble in the tape speed |
| Feedback Tone | Low Cut | 20–1200 Hz | 110 Hz | High-pass filter on each pass |
| | High Cut | 400–16000 Hz | 4500 Hz | Low-pass filter on each pass |
| Output | Reverse | 0–100 % | 0 % | Blend of reverse playback into the loop |
| | Width | 0–100 % | 60 % | How far apart the channels' loops are spread |
| | Dry/Wet | 0–100 % | 60 % | Balance of dry input and loop |
| | Output | 0–2× | 1× | Output gain |
| Transport | Freeze | on/off | off | Stops recording and holds the loop as it is |
| | Clear | trigger | — | Wipes the tape |

Factory presets: Bowed Cathedral, Short Smear, Frozen Drone, Reverse Wash and Clean
Tape. User presets are supported too.

## Channel formats

- **Matching in and out**, 1→1 up to 8→8. Each channel loops on its own. An LFE
  channel, if the layout has one, bypasses the loop and passes through unchanged.
- **Mono → 2–8 and stereo → 3–8 (upmix).** This is how a mono or stereo source,
  such as an instrument, goes into a surround channel strip (for example "Stereo→5.1"
  in Logic Pro).
  - Every speaker except the LFE gets its own loop.
  - Left-side speakers loop the left input and right-side speakers loop the right.
    Centred speakers loop an even mix of both. A mono input feeds every loop.
  - The dry signal stays where a mono or stereo source would sit: on the front
    left and right, or on the centre for mono.
  - The LFE is silent.

Speaker positions are read from the host's channel layout labels, so the routing is
right whatever order the layout uses.

## Requirements

- Xcode 27 or later
- macOS 26 or later, or iOS 26 or later

## Building and installing

1. Open `Smeartronics.xcodeproj` in Xcode.
2. Choose the **Smeartronics** scheme and run it. Running the app registers the
   Audio Unit extension it contains with the system. For hosts such as Logic Pro to
   find it, install the app in `/Applications`.
3. Load **Smeartronics** from your host's Audio Units menu, under WasHere
   Associates.

You can check the installed plugin from the command line:

```sh
auval -v aufx SMTR WHAK
```

### Hosts and the plugin cache

Hosts store each plugin's channel formats and look them up by its version number.
Whenever you change the channel formats, bump the `version` in
`SmeartronicsExtension/Info.plist` (for example `67074` is 1.6.2). Otherwise hosts
keep using the old formats. In Logic Pro, rescan with **Plug-in Manager → Reset &
Rescan Selection**, then restart Logic.

## Tests

| Command | What it checks |
|---|---|
| `DSPTests/run.sh` | Offline checks of the DSP kernel at several sample rates and block sizes, with AddressSanitizer and ThreadSanitizer: loop timing, stability at high feedback, freeze, clear, width, surround and upmix routing |
| `DSPTests/run-integration.sh` | The Audio Unit itself: preset restoration, creating it on the main and background threads, and the stereo→5.1 format |

Both scripts find Xcode on their own if the command-line tools are the active
developer directory.

## Project layout

| Path | Contents |
|---|---|
| `Smeartronics/` | The containing app, which hosts the plugin for standalone playback |
| `SmeartronicsExtension/` | The Audio Unit |
| `SmeartronicsExtension/DSP/` | The C++ DSP kernel and its building blocks (tape loop, smear, filters, saturation, stereo width) |
| `SmeartronicsExtension/Parameters/` | Parameters and factory presets |
| `SmeartronicsExtension/UI/` | The SwiftUI panel |
| `DSPTests/` | The kernel and Audio Unit tests |
| `Tools/render-ui.sh` | Renders the panel and app window to PNGs without opening a host |
| `Tools/make-icons.sh` | Generates the app icons |
