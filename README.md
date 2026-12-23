<h1 align="center">Velo</h1>

<p align="center"><b>Talk to your Mac. It sees the screen, does the work, and answers on screen.</b></p>

<p align="center">
An open-source, voice-driven computer-use assistant for macOS, built on <a href="https://claude.com/claude-code">Claude Code</a>.<br>
No API key. Runs on your own Claude plan.
</p>

<p align="center">
<img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black">
<img alt="Swift" src="https://img.shields.io/badge/Swift-5-orange">
<img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
<img alt="Status: experimental" src="https://img.shields.io/badge/status-experimental-yellow">
</p>

<p align="center">
<img src="docs/demo.gif" width="760" alt="Velo racing three designs, drawing a diagram, editing a vlog and building an app, all by voice"><br>
<b><a href="https://github.com/Cogit-prog/velo/releases/download/v0.1.0/velo-highlight-720p.mp4">▶ 40-second highlight</a></b> · <a href="https://github.com/Cogit-prog/velo/releases/download/v0.1.0/velo-film-720p.mp4">Full film (7:31)</a> · <a href="https://github.com/Cogit-prog/velo/releases/download/v0.1.0/velo-film-1080p.mp4">1080p</a>
</p>

Say **"race: build a café order screen"** and three Claude workers build three different designs in front of you, in about 30 to 50 seconds. Say **"the second one, bigger buttons"** and it is yours.

That is one of the things Velo does. You speak; Velo looks at the screen, clicks and types for you, draws live diagrams of what you are saying, and runs a background **Crew** of Claude workers in parallel while you keep using your Mac.

## See it

| | | |
|---|---|---|
| <img src="docs/race.jpg" alt="Crew Race: three designs side by side"><br>**Crew Race**: three designs at once, pick one by voice | <img src="docs/diagram.jpg" alt="A flow diagram drawn while talking"><br>**Live diagrams** drawn while you talk | <img src="docs/crew.jpg" alt="Two background jobs finishing in parallel"><br>**Crew**: background jobs in parallel |
| <img src="docs/app.jpg" alt="An expense tracker built by voice"><br>**Build an app**, then say "show it" | <img src="docs/vlog.jpg" alt="Two vlog cuts playing side by side"><br>**Edit a vlog**, then say "play both" | <img src="docs/voicelock.jpg" alt="Voice lock enrollment"><br>**Voice lock**: answers only to you |

## Why Velo

- **Many hands, not one.** A screen has one mouse, so a screen-driving assistant does one thing at a time. Velo's Crew works behind the screen: up to three workers at once, and your mouse stays yours.
- **Work that turns into tools.** A finished Crew job can be saved as a tool and rerun in under a second, without a model.
- **You can watch it think.** Diagrams appear while you are still talking. Designs appear while they are still being written.
- **Built to be trusted.** It shows the plan before it clicks, asks before send / pay / delete, keeps a local journal of everything it did, and tells you what it could not verify.
- **Small and readable.** About 5,700 lines of Swift, no dependencies beyond macOS and Claude Code.

> **Status: experimental.** Built by one person and tested on a single machine (M4 Mac mini). Velo controls your Mac by voice, creates files, and can download and install things. Read [Guard](#guard) and [Good to know](#good-to-know) before you use it.
>
> **Languages:** Velo answers in the language you speak. Set `"locale"` in `~/.velo/config.json` to any language macOS speech recognition supports (`en-US`, `ja-JP`, `es-ES`, `de-DE`, …) and free-form requests go to Claude in that language. The built-in instant commands (Crew, Crew Race, quick routes, "continue", …) are English for now; other languages are welcome as contributions.

## Quick start

```sh
git clone https://github.com/Cogit-prog/velo.git && cd velo
./build.sh
open build/Velo.app
```

Or skip the build: download [Velo-0.2.1-macos.zip](https://github.com/Cogit-prog/velo/releases/download/v0.2.1/Velo-0.2.1-macos.zip) (Apple silicon and Intel). It is not notarized, so macOS blocks the first launch: open **System Settings → Privacy & Security** and choose **Open Anyway**, or run `xattr -dr com.apple.quarantine Velo.app`. Either way you need [Claude Code](https://claude.com/claude-code) installed and signed in.

Grant Accessibility, Screen Recording, Microphone and Speech Recognition when asked, then press **⌥Space** and talk, or **⌥⇧Space** and type. Things to try:

```text
open Safari
where do I change the wallpaper?
draw a diagram: our launch has three phases ...
in the background, total the receipts in ~/Desktop/receipts and summarize the memos
race: build a tip calculator
```

## What it does

- **Voice**: live dictation with macOS speech recognition, on-device when available.
- **Text**: press ⌥⇧Space to type an instruction instead.
- **Answers on screen**: what it heard, its reply, pointer rings and notes float above your windows. They are not included in the screenshots Velo takes.
- **Control**: click, drag, scroll, type, shortcuts, open apps and URLs.
- **Point, don't press**: ask "where is it?" and Velo marks the spot with arrows, highlights and text instead of clicking for you.
- **Starts while you talk**: begins after a short pause and treats what you say next as a follow-up.
- **Stop**: Esc twice, or say "stop".
- **Share the Mac**: if you touch the mouse or keyboard while Velo works, it steps aside, then looks at the screen again and carries on.
- **Live diagrams**: say "draw a diagram of this" and boxes, arrows and notes appear as you speak. Branches get their own colors; Velo picks a flow or a tree layout.
- **Crew**: say "in the background, do …" and up to three Claude workers run in parallel. They never touch the screen or mouse, so you keep working. Velo asks for your OK before starting.
- **Save as a tool**: if a Crew job is repeatable, say "save it as the … tool" and later "run …" to rerun it instantly without a model.
- **Crew Race**: say "race: build me a … screen" and three workers build the same screen in three different designs, live, side by side. Pick one by voice ("the second one, make the buttons bigger") and keep refining. It uses about 3× the tokens, so Velo tells you and waits for your consent.
- **Look it up and learn**: when stuck, Velo searches the web for how to do it, and remembers what it found so it does not search twice.
- **Remembers the conversation**: what you said, what Velo did and what the coding hand answered stay on your Mac, so "look it up" or "what were we doing?" still makes sense after a long talk, a break or a restart. Say "new conversation" to set it aside and start fresh (tools you made are still known), or "forget this conversation" to clear it.
- **Examples on your real screen**: when something is unclear, Velo explains it on a picture of your actual browser window, app or desktop, not on a made-up drawing.
- **Remembers interrupted work**: if a job was stopped or the app quit, Velo tells you at next launch; say "continue" and it does only what is left.
- **Teach by showing**: say "let me show you how to …", do it once yourself, say "I'm done", and Velo can repeat it.
- **Shortcut phrases**: "from now on, when I say good morning, open my mail".

## The Velo way

Velo is built to be something you can **trust with your Mac**, not just something fast.

- **Shows before it acts**: numbers the spots it will click and shows the plan briefly. Say "no" or press Esc to stop it.
- **Writes everything down**: every action and the screen it saw go to a local journal (`~/.velo/journal`), deleted after seven days. Ask "what did you just do?" to see it.
- **Known routes are instant**: a job that finished cleanly is remembered and replayed without thinking, but only if the same named control is still where it was. Say "forget routes" to clear them.
- **Flags scams**: if the screen shows something that looks like fraud (a changed bank account, an advance fee, a request for a verification code), Velo outlines it in red and says why, unasked.
- **Says what it did and did not do**: it does not claim something worked when it could not check.

## Crew and Crew Race

| You say | Velo does |
|---|---|
| "In the background, total these receipts and summarize the memos" | Splits the work, shows who does what, waits for your OK |
| "Yes" / "No" | Start / cancel (cancels after 40 s without an answer) |
| "Show results", "Stop the crew" | Open the result folder / stop everything |
| "Save it as the receipt total tool", "Run receipt total", "List tools" | Keep a repeatable job as a tool and rerun it |
| "Race: build a café order screen" | Usage notice, then "Yes" (3 workers) / "Just one" / "No" |
| "The second one, bigger buttons", then "design: make the title bigger" | Pick a design and keep refining it |

- Say "play both" (or "play it", "show me the videos") after a job that made videos or pictures, and Velo shows them side by side in its own window, with scripts off. "Clear" closes it.
- Results go to a separate folder per job under `~/Desktop/velo_work`. Original files are read-only to the Crew.
- Crew workers cannot use the screen or mouse, and delete (`rm`), opening apps, remote access and admin commands are blocked. This is filtering by command name, **not a sandbox**.
- Screens built by Crew Race are shown with outgoing network requests blocked.

Measured once each on an M4 Mac mini: totals sheet for 24 receipts 51 s and summary of 4 memos 18 s (in parallel); three café order screen designs in 32, 39 and 51 s.

## Speed

| How | What |
|---|---|
| Quick routes | Unambiguous requests ("open Safari", "volume down", "search … on Google") run immediately without asking Claude. |
| Acts while the answer streams | Each action runs as soon as it is complete, not after the whole reply. |
| No fixed waits | Moves on the moment the app comes to the front or the screen stops changing. |
| One turn when possible | Opening an app or URL is verified by Velo itself, without calling Claude again. |
| Pre-warmed | A session is warmed at launch and refreshed while idle. |

Measured on an M4 Mac mini (test mode): quick routes 0.0 s, other requests 0.9–1.3 s to the first action. A typical step takes about 2 s.

## Coding

Coding work is not typed into an editor. It is handed to Claude Code as a whole (`code` action), with progress and results shown on screen.

- Sessions are kept per folder, so follow-ups remember earlier work.
- Without a folder, work goes to `codeDir` (default `~/Desktop/velo_work`). Other folders are asked about once. The home folder itself, hidden folders and Library are off limits.
- After it builds a web page or app, say "show it" and Velo opens it in its own window.
- Code is run and fixed if it fails. `sudo`, `rm -rf`, `git push`, disk commands and similar are blocked via `codeDeny`.

## Guard

Whatever the model decides, the app checks once more right before acting.

| Blocks | How |
|---|---|
| Sensitive windows leaving the Mac | Windows of listed apps are blacked out in captures (`redactApps`) |
| Typing into password fields | Refuses when the focused field is secure |
| Typing ID or card numbers | Refuses based on the number pattern |
| Send / pay / delete / submit buttons | Reads the button name and asks you first |
| Instructions written on the screen | The model is told to take instructions only from your voice |

The last row is a rule, not a guarantee.

## Voice lock (optional)

Velo can learn your voice and answer only to you, so a TV, a meeting, or someone walking by cannot give it instructions.

- Say **"set up voice lock"** and read three short lines. That is the whole setup.
- A small speaker model (ECAPA-TDNN from [SpeechBrain](https://github.com/speechbrain/speechbrain), Apache-2.0, converted to Core ML) turns each sentence into a 192-number fingerprint and compares it with yours. It takes about 15 ms per sentence.
- Everything runs on your Mac. No recording is saved, only the fingerprint, in `~/.velo/voice.json`.
- The model (about 80 MB) is not in this repository. Velo asks before downloading it once from this project's GitHub release, and checks its SHA-256.

| Say | What happens |
|---|---|
| "set up voice lock" | Enroll your voice and turn the lock on |
| "voice lock off" / "voice lock on" | Turn it off or on |
| "voice lock strict" / "normal" / "loose" | How close a voice must be to yours |
| "add a voice" | Enroll one more person |
| "forget my voice" | Delete every fingerprint and turn the lock off |

Good to know:

- It is off by default, and typed instructions always work.
- It is a convenience, not a security boundary. A recording of your voice can pass, so Velo still asks before it sends, pays, or deletes.
- If someone else is talking louder than you at the same moment, your sentence may be ignored. Say it again when it is quieter.
- If the model is missing or broken, the lock switches itself off and tells you, instead of locking you out.

## Requirements

- macOS 14 or later, Xcode command line tools
- [Claude Code](https://claude.com/claude-code) installed and signed in (no API key needed)
- Permissions: Accessibility, Screen Recording, Microphone, Speech Recognition

## Build and run

```sh
./build.sh
open build/Velo.app
```

`build.sh` signs with an "Apple Development" certificate if you have one, so macOS keeps the permissions across rebuilds; otherwise it uses ad-hoc signing and you will be asked again after each build.

To see what the model would do without touching the screen:

```sh
build/Velo.app/Contents/MacOS/Velo --ask "open Safari and show the weather"
build/Velo.app/Contents/MacOS/Velo --selftest   # parser and safety checks, no screen access
```

## Shortcuts

| Key | Action |
|---|---|
| ⌥Space | Listening on/off |
| ⌥⇧Space | Type an instruction |
| Esc twice | Stop |

## Settings

`~/.velo/config.json`

| Key | Default | Meaning |
|---|---|---|
| `model` | `opus` | Claude model for the main brain. Any name Claude Code accepts (`opus`, `sonnet`, `haiku`, or a full model ID) |
| `locale` | `en-US` | Speech recognition language |
| `wakeWord` | empty | If set, only speech containing this word is treated as an instruction |
| `redactApps` | 1Password etc. | Apps to black out in captures |
| `silenceSec` | 0.5 | Pause that ends a sentence |
| `speak` | false | Also read answers aloud |
| `actionSpeed` | `fast` | `deliberate`, `balanced`, `fast` |
| `maxSteps` | 12 | Maximum steps per instruction |
| `previewSec` | 0.5 | How long the plan is shown before clicking or typing (0 = off) |
| `quick` | true | Run obvious requests without asking Claude |
| `learnRoutes` | true | Remember the steps of finished jobs |
| `keepShots` | true | Keep the screenshots of each step in the journal |

## Good to know

- Screenshots (after redaction) and your instructions are sent to Claude.
- Conversation memory is a plain file, `~/.velo/talk.json`: the last 60 exchanges, kept for up to seven days. "New conversation" keeps one backup of the old talk in `~/.velo/talk_old.json`; delete it if you do not want it. When the Claude session is renewed, about the latest 6,000 characters are sent to Claude again so it can continue. The pictures in example windows are taken and shown on your Mac only.
- Usage counts against your own Claude plan: one screenshot per step, one session per Crew worker. Known routes, saved tools and quick routes do not call Claude.
- The coding hand and the Crew may download files or install tools when a job needs it. To forbid that, add entries such as `Bash(curl:*)` to `codeDeny` in `~/.velo/config.json`.
- Only the main display is used.
- Real-microphone use with several speakers and multi-monitor setups are not well tested.

## Roadmap

- **Windows version**: coming soon. Velo runs on macOS today.
- Instant commands (Crew, Crew Race, quick routes) in more languages.
- Better handling of file Open and Save dialogs, and of several people talking at once with voice lock on.

Issues and pull requests are welcome.

## Contact

Questions, ideas, or collaboration: [amper200191@gmail.com](mailto:amper200191@gmail.com), or open an issue.

## About the film

The screen recordings in the film are real Velo sessions, sped up where marked. The live-action scenes were made with generative AI, the voices are synthetic, and the music is AI-generated. No real people appear in it.

## License

MIT. Velo is an independent personal project and is not affiliated with Anthropic. Claude and Claude Code are trademarks of Anthropic.
