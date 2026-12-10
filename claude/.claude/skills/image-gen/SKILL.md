---
name: image-gen
description: "Generate images via Codex CLI's built-in `image_generation` tool (`codex exec`), or via Gemini through the Antigravity CLI (`agy`), single or many in parallel. Use when the user wants images from codex, Gemini or agy, or batch/parallel image generation."
---

# Image Generation

Two engines behind one interface: Codex CLI's built-in `image_generation` tool through `codex exec` (the default), and Gemini through the Antigravity CLI (`agy`). The point of this skill is throughput: each call is an isolated session, so running several in the background gives near-true parallelism without touching an API key.

## Generate an image — `scripts/codex_imagegen.sh`

Use the wrapper. It carries every flag below, so a hand-written `codex exec` is only for what it cannot do.

```bash
~/.claude/skills/image-gen/scripts/codex_imagegen.sh -o <out.png> "<prompt>"

# refs + prompt from a file
~/.claude/skills/image-gen/scripts/codex_imagegen.sh -o <out.png> -i current-screen.png -i logo.png -f prompt.txt

# long prompt via heredoc
~/.claude/skills/image-gen/scripts/codex_imagegen.sh -o <out.png> -i current-screen.png -f - <<'EOF'
...
EOF
```

- `-o` is the output path; its directory is created. On success the script prints that path.
- `-i <file>` (repeatable) attaches a reference image. The model treats it as context, not a template to edit. Say in the prompt what to keep from each one ("keep this screenshot's palette, type scale and spacing") and what to change.
- `-f <file>` reads the prompt from a file, and `-f -` reads it from stdin. Use one of these for anything longer than a sentence, so there is nothing to quote.
- The codex transcript goes to a temp log, and its path is printed on stderr as `[log] ...`. On failure the last line names the cause: not logged in, usage limit, no image produced.
- `CODEX_IMAGE_MODEL=<slug>` overrides the default `gpt-6-luna`. Models are account-gated: a slug the plan does not carry returns a 400, not a fallback.

If codex is not logged in, ask the user to run `codex login` once. If every job fails without producing an image, check that `codex features list | grep image_generation` shows the tool enabled.

Resolution comes from the prompt and cannot be forced reliably, so this tool is a poor fit when an exact size is required. Expect a minute or two per image, with wide variance.

### What the wrapper does (for a hand-written call)

```bash
codex exec --sandbox read-only --skip-git-repo-check \
  -c project_doc_max_bytes=0 -c model_reasoning_effort=medium -m gpt-6-luna \
  --cd <empty_tmp_dir> [-i ref.png]... -- "<instruction + prompt>" < /dev/null
# then copy the FIRST (oldest) file in ~/.codex/generated_images/<session id>/
```

- **`< /dev/null`**: when stdin is not a terminal and stays open, which is what any backgrounded Bash call gives you, `codex exec` waits on `Reading additional input from stdin...` forever and never requests the image. Past sessions left it out in more than half of their hand-written calls.
- **`project_doc_max_bytes=0` + an empty `--cd`**: codex walks up from its cwd and injects the enclosing repo's `AGENTS.md` and `README.md`. One measured run spent 19,277 tokens on a single drawing.
- **`model_reasoning_effort=medium`**: pinned so a global `~/.codex/config.toml` that raised effort does not carry into image jobs.
- **Copying from `generated_images/` instead of asking codex to save**: codex writes every generation to `~/.codex/generated_images/<session id>/` anyway (the session id is in the log header). Its own `cp` step sometimes mistyped that path, and sometimes the file never left that directory.
- **"Use the tool exactly once", and keep the first file**: a model that calls the tool a second time to "hand over" its picture draws a different picture from a throwaway prompt. The instruction forbids the second call. If one still happens, the wrapper keeps the first picture and prints `[note] codex generated N images`.
- **`timeout -f 600`**: a stuck session would otherwise block the caller, and a batch slot, indefinitely. Without `-f`, BSD `timeout` moves codex into its own process group, so stopping the caller would leave codex running and spending quota.

## Gemini instead — `scripts/agy_imagegen.sh`

Same flags and output as `codex_imagegen.sh`, drawn by the `image-generator` subagent of the Antigravity CLI (`agy`, Gemini). Use it for a second take on a picture that matters: send one prompt to both and keep the better one. Its image quota is small (see Cost), so codex stays the default and the workhorse. For several, `IMAGE_ENGINE=agy` on the batch helper runs them one at a time, so the first result shows before the quota is spent.

```bash
~/.claude/skills/image-gen/scripts/agy_imagegen.sh -o <out.png> [-i ref.png]... -f prompt.txt
```

- It runs `agy -p --sandbox --dangerously-skip-permissions` in an empty temp dir holding only copies of the references. Headless mode cannot prompt for the subagent's permission and denies it, so auto-approve is required. The temp dir sets agy's workspace but does not confine it: auto-approve covers reads and shell commands anywhere, and `--sandbox` only restricts the terminal. Pass only prompts and references you trust; text inside a screenshot of someone else's page reaches a model that can run commands.
- The generator saves every picture under `~/.gemini/antigravity-cli/brain/<conversation id>/`; the wrapper reads the id from agy's JSON reply, keeps the first picture (`[note]` when there were more: the subagent has made an edit call when only the top-level agent was told "once"), and converts the JPEG when `-o` ends in `.png`.
- agy needs one interactive sign-in first (`agy`, then verify the Google account). Until then every job fails with `agy account not verified`.
- 1024×1024 unless the prompt names an aspect ratio (a 3:4 request came back 864×1152). Under a minute to a minute and a half each; two at once ran fine.
- The prompt rules below apply unchanged: say what each reference is for, list what must not appear, and read the result as a loose reference.

## UI mockups

The CLAUDE.md §7 trigger: a change that makes visual decisions gets 1-2 mockups before code. What made the difference on real runs:

- **Attach a screenshot of the current screen with `-i`.** A text-only prompt produced a design that shared nothing with the app; with the screenshot attached, fonts, spacing and tokens carried over almost unchanged.
- **Put every real state in the prompt** - cost/quota indicators, model picker, disabled and insufficient-balance states, empty state, day 0, dark mode, mobile. An idealised screen leaves those out, they get bolted on around the input during implementation, and the result looks generated again.
- **List what must NOT appear.** Elements the data does not have (likes, handles, timestamps, photos) are honoured well when written as a forbid list, and invented freely otherwise.
- **Read the result as a loose reference.** Expect hallucinations: nested reply threads that do not exist, a menu already removed, wrong translations, made-up data. When handing the mockup to the implementation step, say "loose reference" and list what to ignore; the project's own code and tokens win over the picture.
- **One A/B pair per decision axis** (where a button sits, how comments surface), not one image with everything. For mobile, draw two states side by side in one image (normal / insufficient balance; list / composer open) - comparison is faster than two files.
- **Check the pattern is one real apps use** before building it. A "narrow panel with the list stacked above the conversation" looked fine as a picture and had to be rebuilt as list → conversation because nothing ships that layout.

## Many images in parallel

Run one wrapper call per image as **separate backgrounded Bash tool calls in the same turn**, each with a distinct `-o`. Each call is an independent codex session, so they process concurrently. Each one sends its own completion notification, so do not `sleep`-poll.

The practical ceiling is about 5 at once. Beyond that, the plan's request limits queue the extra jobs, per-job latency climbs, and wall-clock time stops improving. For more than 5, use the batch helper. It runs the wrapper in sequential batches of 5:

```bash
~/.claude/skills/image-gen/scripts/imagegen_batch.sh [-i current-screen.png]... <work_dir> \
  "a red apple on white::apple.png" \
  "a blue ceramic mug::mug.png"
```

- Each item is `<prompt>::<output_filename>`, and the files land in `<work_dir>/`. Filenames must be unique.
- `-i` attaches the same reference image(s) to every job. This fits A/B mockups, where every variant starts from the current screenshot.
- It prints one `[ok]`/`[fail]` line per job, plus the wrapper's `[note]` when one appears, and exits non-zero if any job failed.

## Verify results

```bash
file <out.png>     # "PNG image data", not empty
```

A zero exit means the file was copied out of the engine's own output directory. Open the image before using it: look for hallucinated content, not missing files. Retry only the jobs that failed.

## Cost and plan notes

- Each call is a full independent codex session: token use scales with N, and the ChatGPT plan's message/rate limit is consumed per job.
- **You cannot check remaining quota before a run.** `codex login status` reports authentication only — byte-identical output before and after the limit is hit. Quota shows up only when a job is refused: `codex exec` exits non-zero and its log carries `You've hit your usage limit` plus a reset time. On a heavy run, fire ONE job and read it before firing the rest.
- Sessions persist under `~/.codex/sessions/`.
- **agy's image quota is weekly and small:** on 2026-12-10 it ran out after six pictures, with a reset seven days out. `agy usage` shows the model's weekly limit, not the image quota; a refused job fails with `agy image quota used up` and the reset time. Each run also leaves a conversation folder and a 0.5–1 MB JPEG under `~/.gemini/antigravity-cli/brain/`.

## Anti-patterns

- Hand-writing `codex exec` when the wrapper covers the job: past sessions forgot `< /dev/null` and wrote throwaway wrapper scripts of their own.
- Foreground sequential runs when parallel was wanted. This defeats the purpose; background the calls.
- `sleep` polling for completion. Background notifications already arrive.
- Reusing one `-o` across parallel jobs. Only the last one survives.
- `--ask-for-approval` with `codex exec`. It is non-interactive and errors out immediately.

## Troubleshooting

| Symptom | Likely cause / action |
|---|---|
| `[error] codex usage limit hit` | Plan quota is used up. The message includes the reset time; stop firing jobs |
| `[error] agy image quota used up` | agy's weekly image quota is spent; the message has the reset time. Use codex meanwhile |
| `[error] agy account not verified` | Run `agy` once interactively and sign in |
| `[error] agy image call failed: transport error (Internal, HTTP 500)` | Google's side. It came in a streak on 2026-12-10, simple prompts included; use codex and try agy later |
| `[error] agy timed out after 600s` / `no image generated (agy rc=…)` | Read the `[log]` file (agy's JSON reply says why), then retry that job |
| `[error] codex timed out after 600s` | The session stalled. Read the `[log]` file, then retry that job |
| `[error] no image generated` | The tool call failed or was skipped. Read the `[log]` file, then retry that job |
| Hand-written job never finishes, log ends at `Reading additional input from stdin...` | stdin was left open. Kill it and use the wrapper, or add `< /dev/null` |
| Everything slow or serialized | Plan rate limit or network. `codex login status` does not show this; run one job and read its log |
| "image generation tool not available" | The feature is disabled. Check `codex features list` |
| Inconsistent resolution | Expected: codex picks the size from the prompt. Not suitable when an exact size is required |
