---
name: sound-gen
description: "Generate sound effects, ambience and instrumental music via the Sound plugin in Codex CLI (`codex exec`), single or many in parallel. Use when the user wants a sound effect, UI sound, background music, BGM, a loop or a soundtrack for a game, video or app, or asks for sound from codex (\"효과음 만들어줘\", \"배경음악 만들어줘\"). Not for speech, singing or editing existing audio."
---

# Sound Generation

Codex's Sound plugin (`audiogen`) through `codex exec`. Output is 48 kHz stereo WAV. It needs a paid ChatGPT plan and has no API.

## Generate a clip — `scripts/codex_soundgen.sh`

```bash
# sound effect
${CLAUDE_SKILL_DIR}/scripts/codex_soundgen.sh -o click.wav -d 0.5 "A single short, soft UI button click, immediately at the start."

# music with a timeline, converted to mp3
${CLAUDE_SKILL_DIR}/scripts/codex_soundgen.sh -o bgm.mp3 -d 60 \
  -t "0-15=solo warm electric piano, no drums" \
  -t "15-50=soft brushed drums and upright bass join the piano" \
  -t "50-60=drums drop out, piano slows to a final chord that rings out to silence" \
  "Cozy lo-fi instrumental at 80 BPM: warm electric piano, soft brushed drums, upright bass."
```

- `-o` is the output path. `.wav` is the original file; `.mp3`, `.m4a`, `.opus` and `.flac` go through ffmpeg. `.ogg` is refused: Homebrew's ffmpeg has no Vorbis encoder and would put FLAC in it. On success the script prints the path, plus any `[note]` from the plugin on stderr (a long quiet ending, for example).
- `-d` is the length in seconds, 0.1 to 180. The clip comes back at exactly that length.
- `-t "<start>-<end>=<what happens>"` (repeatable) puts a timed section on the clip.
- `-s <seed>`: with the same prompt it gives a nearly identical take, though not the same bytes. Set one on the first take if you expect to revise the wording.
- `-r <task id>` with `-o` alone fetches a clip that was already generated (the plugin keeps it for at least seven days). The error message gives the full command when it applies.
- `CODEX_SOUND_MODEL=<slug>` overrides the default `gpt-6-luna`, for a plan that does not carry it.
- `-f <file>` reads the prompt from a file, `-f -` from stdin.
- For several clips, run one call per clip as separate backgrounded Bash calls in the same turn, each with its own `-o`. Five at once ran fine.

A clip takes about 15 to 40 seconds, even at 180 seconds of audio.

## Prompts

- **Music**: tempo, mood, instruments, and how it progresses. Put the progression in `-t`, not in the prompt. "Drums enter at 15 seconds" in the prompt came in at 12 with no ending; the same piece with `-t` entered at 15, dropped out at 50 and ended on its own.
- **Effects**: source, count, distance, room. Exact times under a second are not honoured either way: three knocks asked for at 0.3/0.9/1.5 s landed at 0.05/0.33/0.64, and with `-t` there were five. Get the sound right, then move it with ffmpeg, or generate one hit and place copies.
- **Loops**: ask for a constant level, no intro, no fade-out and no final chord, and pick a `-d` that is a whole number of bars (8 bars of 4/4 at 120 BPM = 16 s).
- A prompt that asks for singing or lyrics is blocked, and so are imitations of an artist or a copyrighted song. Don't rephrase to get around a block; offer an original instrumental.

## Check the result

You cannot hear the file, so say so and let the user judge how it sounds. What you can check is timing, level and structure:

```bash
ffmpeg -v error -y -i out.wav -lavfi showwavespic=s=1000x200:split_channels=0 wave.png   # effects: count and timing of hits
ffmpeg -v error -y -i out.wav -lavfi showspectrumpic=s=1000x400:legend=1 spec.png        # music: entries, drop-outs, ending
ffmpeg -hide_banner -i out.wav -af volumedetect -f null - 2>&1 | grep _volume            # level; clips come out quiet and uneven
```

Read the PNG. `afplay out.wav` plays the clip on the user's speakers, so ask first.

## Not covered

- **Speech**: the plugin wants a cast voice and a review by ear. Send the user to an interactive `codex` session or the ChatGPT app, where the plugin's own skill walks through it.
- **Longer than 180 seconds, or continuing a clip**: the plugin's `extend_audio` does this, the wrapper does not.
- **Reference audio**: the plugin takes text only.

## When it fails

The last line names the cause, and the `[log]` file on stderr holds the codex events. That log contains signed download links, so don't paste it anywhere.

| Symptom | Action |
|---|---|
| `blocked by the Sound plugin's moderation` | Stop; see Prompts |
| `no audio generated` with a usage-limit message and no `-r` command | Plan quota is used up. Stop firing jobs |
| Codex says the Sound tools are missing | The plugin is not enabled on this account: check the plan, or `/plugins` in codex |
| Any error with a `-r` command in the message (download failed, timeout, still pending) | The clip may exist. Run that command; generating again spends quota on a different clip |

For a hand-written call: `codex exec` has no tool to save a Sound result, so asking codex to save the file fails after a successful generation. The WAV's signed URL is in the `--json` events.
