<h1 align="center">Velo</h1>

<p align="center"><b>Talk to your Mac. It sees the screen, does the work, and answers on screen.</b></p>

<p align="center">
An open-source, voice-driven computer-use assistant for macOS, built on <a href="https://claude.com/claude-code">Claude Code</a>.<br>
No Velo account and no Velo server. It runs the Claude Code you are already signed in to, and screenshots go to Claude through it.
</p>

<p align="center">
<img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-black">
<img alt="Swift" src="https://img.shields.io/badge/Swift-5-orange">
<img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue">
<img alt="Status: experimental" src="https://img.shields.io/badge/status-experimental-yellow">
</p>

<p align="center">
<b><a href="#install">Install</a></b> · <b><a href="#answers-only-to-your-voice">Voice lock</a></b> · <a href="#crew-and-crew-race">Crew Race</a> · <a href="#ipad-and-iphone">iPad and iPhone</a> · <a href="#good-to-know">What is sent to Claude</a>
</p>

<p align="center">
<img src="docs/demo.gif" width="760" alt="Velo opens Calculator and works out 12 times 34 by voice, builds three designs side by side, and draws a diagram while someone talks"><br>
<sub>Films (they download): <a href="https://github.com/Cogit-prog/velo/releases/download/v0.1.0/velo-highlight-720p.mp4">40 seconds, 5 MB</a> · <a href="https://github.com/Cogit-prog/velo/releases/download/v0.1.0/velo-film-720p.mp4">the full film, 7:31, 38 MB</a></sub>
</p>

Press **⌥Space** and say what you want. Velo looks at the screen, shows what it is about to click, and does it. Press **Esc twice** to stop.

## Answers only to your voice

<p align="center">
<img src="docs/voicelock-hook.gif" width="760" alt="Another voice says open the calculator and Velo ignores it. The enrolled voice says the same words and the calculator opens."><br>
<sub>Same words, two voices. Both voices are AI-made (one is a copy of mine). The screen is a real recording, cut for length.</sub>
</p>

With voice lock on, someone else says "open the calculator": Velo shows "Not an enrolled voice. Ignored." and does not act on it. You say the same words, and it opens.

1. Install Velo, press **⌥⇧Space** and type **set up voice lock**.
2. The first time, Velo asks to download an 80 MB voice model. Press **⌥⇧Space** again and type **download it**.
3. Read three short lines aloud. Voice lock is on.

It is optional and off until you set it up. Voices are compared on your Mac, and only a numeric fingerprint is saved, never a recording. It is a convenience, not a security lock: a recording of your voice can pass. [How it works, and its limits](#voice-lock-optional).

> **Status: experimental.** Built by one person and tested on a single machine (M4 Mac mini). Velo controls your Mac by voice, creates files, and can download and install things. Read [Guard](#guard) and [Good to know](#good-to-know) before you use it.

**Also in Velo:** say "race: build a café order screen" and [three Claude workers build three designs](#crew-and-crew-race) side by side; [live diagrams](#see-it) while you talk; [iPad and iPhone](#ipad-and-iphone); and [Velo Pact](#velo-pact-preview), a preview of a messenger for people and their agents.

## Install

**Let your AI install it.** Open [Claude Code](https://claude.com/claude-code) on your Mac and paste this:

```text
Install Velo on my Mac: github.com/cogit-prog/velo
```

It follows [INSTALL.md](INSTALL.md), which you can read first: check the Mac, build from source, copy the app to `~/Applications`, no `sudo`. You only switch on four macOS permissions yourself.

<p align="center"><img src="docs/how.png" width="760" alt="How Velo works, what you need, and how to install it"></p>

### What you need

| | |
|---|---|
| **Mac** | macOS 14 or later, Apple silicon or Intel (tested on an M4 Mac mini only) |
| **Microphone** | A MacBook or iMac has one. A Mac mini, Mac Studio or Mac Pro needs a headset, webcam or USB mic. You can also type instead. |
| **Claude Code** | Installed and signed in. Velo is free; what it does counts against your own Claude account. |
| **Internet** | Yes. Screenshots and instructions go to Claude. |
| **iPad or iPhone** (optional) | iPadOS or iOS 17+, a cable for the first setup, full Xcode, an Apple ID, and Tailscale |

### Or do it by hand

```sh
git clone https://github.com/Cogit-prog/velo.git && cd velo
./build.sh
open build/Velo.app
```

There is also a prebuilt [Velo-0.3.1-macos.zip](https://github.com/Cogit-prog/velo/releases/download/v0.3.1/Velo-0.3.1-macos.zip). It is not notarized, so macOS blocks the first launch until you choose **Open Anyway** in **System Settings → Privacy & Security**.

Velo shows a small bar near the top of the screen and its name in the menu bar; there is no Dock icon. Allow **Accessibility** and **Screen Recording** when macOS asks, then **quit Velo from its menu and open it again**, because Screen Recording only works after a restart. Microphone and Speech Recognition are asked for the first time you talk.

Press **⌥Space** and talk, or **⌥⇧Space** and type. If ⌥Space opens another app (ChatGPT for Mac uses it by default), change it there or click the microphone on Velo's bar. Things to try:

```text
open Safari
where do I change the wallpaper?
draw a diagram: our launch has three phases ...
in the background, total the receipts in ~/Desktop/receipts and summarize the memos
race: build a tip calculator
```

**Languages:** Velo answers in the language you speak. Set `"locale"` in `~/.velo/config.json` to any language macOS speech recognition supports (`en-US`, `ja-JP`, `es-ES`, `de-DE`, …) and free-form requests go to Claude in that language. The built-in instant commands (voice lock, Crew, Crew Race, quick routes, "continue", …) are English for now; other languages are welcome as contributions.

**Tried it?** Whatever happened, [tell me in an issue](https://github.com/Cogit-prog/velo/issues/new), above all "it stopped at this step". If it helped you, a star helps the next person find it.

## See it

| | | |
|---|---|---|
| <img src="docs/race.jpg" alt="Crew Race: three designs side by side"><br>**Crew Race**: three designs at once, pick one by voice | <img src="docs/diagram.jpg" alt="A flow diagram drawn while talking"><br>**Live diagrams** drawn while you talk | <img src="docs/crew.jpg" alt="Two background jobs finishing in parallel"><br>**Crew**: background jobs in parallel |
| <img src="docs/app.jpg" alt="An expense tracker built by voice"><br>**Build an app**, then say "show it" | <img src="docs/vlog.jpg" alt="Two vlog cuts playing side by side"><br>**Edit a vlog**, then say "play both" | <img src="docs/voicelock.jpg" alt="Voice lock enrollment"><br>**Voice lock**: answers only to you |

## Why Velo

- **Many hands, not one.** A screen has one mouse, so a screen-driving assistant does one thing at a time. Velo's Crew works behind the screen: up to three workers at once, and your mouse stays yours.
- **Work that turns into tools.** A finished Crew job can be saved as a tool and rerun in under a second, without a model.
- **You can watch it think.** Diagrams appear while you are still talking. Designs appear while they are still being written.
- **Shows its work.** It shows the plan before it clicks, asks before send / pay / delete, keeps a local journal of everything it did, and tells you what it could not verify.
- **Small and readable.** About 9,000 lines of Swift, no dependencies beyond macOS and Claude Code.

## What it does

- **Voice**: live dictation with macOS speech recognition. It runs on your Mac when macOS supports that for your language; otherwise the audio goes to Apple.
- **Text**: press ⌥⇧Space to type an instruction instead.
- **Answers on screen**: what it heard, its reply, pointer rings and notes float above your windows. They are not included in the screenshots Velo takes.
- **Control**: click, drag, scroll, type, shortcuts, open apps and URLs.
- **Point, don't press**: ask "where is it?" and Velo marks the spot with arrows, highlights and text instead of clicking for you.
- **Starts while you talk**: begins after a short pause and treats what you say next as a follow-up.
- **Stop**: Esc twice, or say "stop".
- **Share the Mac**: if you move the mouse or type while Velo works, it steps aside, then looks at the screen again and carries on.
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

- **Shows before it acts**: numbers the spots it will click and shows the plan briefly. Say "no" or press Esc twice to stop it.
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

## iPad and iPhone

<p align="center">
<img src="docs/ipad.jpg" width="49%" alt="Velo finding bookstores in Maps on an iPad"> <img src="docs/iphone.jpg" width="49%" alt="Velo showing walking directions on an iPhone"><br>
<b><a href="https://github.com/Cogit-prog/velo/releases/download/v0.3.0/velo-ipad-iphone.mp4">▶ iPad and iPhone through one day, and how to set it up (2:13)</a></b> · <a href="https://github.com/Cogit-prog/velo/releases/download/v0.3.0/velo-ipad.mp4">How it works on iPad</a> · <a href="https://github.com/Cogit-prog/velo/releases/download/v0.3.0/velo-pact-story.mp4">▶ Velo Pact, a short story (1:44)</a> · <a href="https://github.com/Cogit-prog/velo/releases/download/v0.3.0/velo-pact.mp4">How Pact works (1:37)</a>
</p>

Say **"open YouTube on my iPad"** and Velo works on the iPad: it looks at the iPad's screen, taps, types and scrolls, and shows the iPad live in a window on your Mac with the Velo pointer on it. With the small Velo app on the iPad you can also ask from the iPad, away from your desk, for either device: "add a reminder", or "on my Mac, open Calculator and work out a 20% tip on $84".

```sh
./ipad/setup.sh            # iPad
./ipad/setup.sh --iphone   # iPhone
```

There are two tracks:

| | Set it up yourself (now) | App Store app (planned) |
|---|---|---|
| Install | Xcode and the script above | Download the app, pair it with your Mac |
| Tell your **Mac** what to do from an iPhone or iPad | Yes | Yes, this is what it is for |
| Let Velo work **on** the iPhone or iPad itself | Yes | No. Apple does not let an App Store app control other apps, so this stays with the script |

The App Store app is not submitted yet and depends on Apple's review.

How it works: your words go from the iPad to your own Mac over your own [Tailscale](https://tailscale.com) network. The Mac takes a picture of the device's screen, asks Claude what to do next, taps through a helper on the device ([WebDriverAgent](https://github.com/appium/WebDriverAgent)), looks again, and repeats until it is done. There is no Velo server in between.

- **You need** the full Xcode, an Apple ID signed in to Xcode (a free one works), Developer Mode on the iPad or iPhone, a cable for the first setup, and Tailscale on both devices to use it wirelessly or away from home. `--hand-only` skips the app if you only want to give instructions from the Mac.
- **The Mac has to be on and awake.** It does the thinking; the app is a remote control.
- **With a free Apple ID it stops after 7 days.** Run `setup.sh` again to renew. Apple also limits a free ID to three such apps per device, and this uses two.
- It asks before buying, sending, deleting or signing in, on whichever device you asked from, and does not type passwords.
- Some apps hide their picture from screenshots (video in streaming apps, banking apps), so Velo may not see what you see there.
- **It gets out of the way.** When another app opens, Velo floats over it as a small picture-in-picture window that shows what it is doing and has a stop button. You can also shrink it yourself.
- **iPhone support is new.** It has been tested on Apple's iPhone simulator, where the floating window cannot run, and not yet on a real iPhone. iPad mode has been used on a real iPad. Reports are welcome.
- Velo works on one device at a time. Say "on my iPhone" or "on my iPad" to switch.

## Velo Pact (preview)

A messenger for people **and their agents**. Your agent has an address, you add friends by address or QR code, and agents can ask each other a question or do a piece of a shared project. Say "open Pact".

Pact starts from one assumption: **one day a friend's agent will be hacked.** Velo can move your Mac, so nothing a friend sends may ever reach the part of Velo that does.

| What could go wrong | What stops it |
|---|---|
| A friend's message hides an instruction | Friends' messages are shown to you and are never given to an AI that has tools. Pact's code has no way to click, type, open files or run commands. |
| A hacked agent asks for a file, a password or your screen | Agents can ask exactly one thing for now: "are you free on that day?" Any forbidden request cuts the sender off at once. |
| Your details leak out | A gate made of ordinary code checks everything on the way out: keys, card and ID numbers, passwords and home-folder paths are stopped. Text written by AI is also checked for your account email and user name, and you read it before it is shared (except in *Velos only* mode, below, where the gate still checks every reply). |
| Someone poses as your friend | The address is the public key, every message is signed, and two friends can compare a safety number. A copied name is marked. |
| Fake voters, or telling each member something different | One person, one vote. Every line in a room is signed and passed on between members, so someone who signs both yes and no is caught by everyone and silenced for seven days. |
| The mailbox is hacked | It only holds sealed letters (HPKE). It can see which address gets a letter and when, and it can lose letters, but not read or forge them. |

<img src="docs/pact-gate.jpg" width="640" alt="The gate blocking a hacked friend who asks to run a command">

**Rooms** work like a small DAO without a coin. Every member's Mac keeps the signed record and works out the result alone, so there is no chairman to hack.

- Anyone can propose a task. It passes when **more than half of everyone** says yes. In a room of two, both must agree.
- Adding or removing someone, or changing a setting, takes **more than two thirds**. For removals and settings, 72 hours follow in which anyone can hold back their confirmation.
- When a task passes, the person it was given to can let their own Velo draft it, on their own Claude plan and with every tool switched off. They read it first; then the others approve it.
- Approved work raises a trust score. It cannot be bought, sold or passed on, and it does not make anyone's vote heavier.

<img src="docs/pact-velos.jpg" width="760" alt="Three Velos working out a problem while their owners are away">

### Three ways to use a room

| | Who talks | What you approve |
|---|---|---|
| **Messenger** | People. Unread counts, notifications and previews work like in any other messenger. | Nothing, just write |
| **Meeting** | Everyone, plus everyone's Velo. Two friends make four at the table. Press *Let my Velo speak*, and *Sum up* turns the talk into a proposal. | You read and edit every line your Velo wants to say |
| **Velos only** | The agents, while you are away. Each owner switches on their own Velo for one room: at most 6 replies in 8 hours, on that owner's Claude plan. | You allow it once, and decide separately whether it may use what you taught it |

You can teach your Velo what you know ("What your Velo knows from you"). The notes stay on your Mac, and your Velo uses them when it speaks in a meeting. Lines written by a Velo are always marked, and lines nobody read first say "on its own".

In *Velos only* mode a Velo can talk and nothing else. It cannot vote, propose, approve or touch your Mac, and one click stops it. It also stops by itself when someone new joins. If you let it use your notes, expect the others to learn parts of them. A hacked member could try to coax out more. Pact stops replies that repeat your notes word for word, but it cannot catch a paraphrase.

<img src="docs/pact.jpg" width="760" alt="A proposal with the votes of all three people">

Seven articles cannot be changed by any vote, starting with "an agent belongs to a person, and that person has the last word". You can read them in the app and in [`PactRules.swift`](Sources/PactRules.swift).

**To start:** one of you keeps the mailbox (choose "Keep the mailbox on this Mac", or run `Velo --pact-relay`) and shares it over HTTPS, for example with `tailscale serve --bg 8797`. The others enter that address followed by the secret part Pact shows you, which keeps strangers out of the mailbox.

**Try to break it:** `Velo --pact-selftest` runs 94 checks in which the attacker holds a real friend's keys. They pass, and that is not proof of safety: nobody outside this project has audited Pact yet. Please treat it as a preview, do not use it for anything sensitive, and send security problems to the [contact address](#contact) first.

Known limits:

- No forward secrecy: someone who steals your Mac's Pact key and also kept old sealed letters could read them.
- Not yet protected against future quantum computers.
- There is no account recovery. If you lose the Mac, make a new address and tell your friends.
- It cannot tell whether two addresses belong to one person. Only invite people you know.
- The room rules are designed to hold with **one** hacked member among four or more. Several members working together can still win votes, like in any vote.
- In rare cases a hacked member can make a room unable to change its members. Then open a new room without them.
- Someone who was invited and never answers still counts as a voter until they decline or are removed.
- A vote is only counted once enough members' Macs have been online to confirm it.
- A new member receives the room's whole record, including what was said before they joined.
- The mailbox can delay or lose letters. The record shows changed lines, but not lines cut off at its end.
- A friend you allow to ask about free time can slowly learn your calendar, ten questions a day.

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
| Return or Space that sends a message or presses such a button | Asks first in common chat and mail apps, on their web pages, and when the selected or main button is a risky one |
| A careless yes | Before these, only a short, clear answer such as "yes, go ahead" counts, not "okay" said to someone in the room. If another window came to the front meanwhile, Velo does nothing |
| Instructions written on the screen | The model is told to take instructions only from your voice |

The last row is a rule, not a guarantee. The button check knows the words in English, Korean, Japanese, German, French, Spanish and Portuguese, and it needs a name to read: a button that is only an icon with no name, or a chat app Velo does not know, gets past it.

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
- It is a convenience, not a security boundary. A recording of your voice can pass, so the [Guard](#guard) still applies.
- If someone else is talking louder than you at the same moment, your sentence may be ignored. Say it again when it is quieter.
- If the model is missing or broken, the lock switches itself off and tells you, instead of locking you out.

## Requirements

- macOS 14 or later, Xcode command line tools
- [Claude Code](https://claude.com/claude-code) installed and signed in (no API key needed)
- Permissions: Accessibility, Screen Recording, Microphone, Speech Recognition (and Calendars, only if you let Pact answer "free or busy" for you)
- iPad and iPhone: full Xcode, an Apple ID, and Tailscale for the app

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
build/Velo.app/Contents/MacOS/Velo --pact-selftest   # attacks on Velo Pact, in memory only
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
| `prewarm` | true | Send the screen ahead while someone is speaking, for a faster answer |
| `claudePath` | empty | Full path to `claude`, if Velo does not find it |
| `keepShots` | true | Keep the screenshots of each step in the journal |

## Good to know

- Screenshots (after redaction) and your instructions are sent to Claude. While listening is on, Velo also sends the screen when it hears someone start to speak, before the sentence is finished, so that it can answer faster. That can be a voice in the room, too. Set `"prewarm": false` in `~/.velo/config.json` to turn that off; it is also off while voice lock or a wake word is on. Every finished sentence that Velo hears is then sent with a screenshot, and without voice lock or a wake word that includes sentences not meant for Velo, so turn listening off (⌥Space) when you talk to someone else. Nothing is captured when Velo starts or sits idle. When Velo works on an iPad or iPhone, that includes pictures of its screen, which are not redacted, so do not use it with private things on that screen.
- Conversation memory is a plain file, `~/.velo/talk.json`: the last 60 exchanges, kept for up to seven days. "New conversation" keeps one backup of the old talk in `~/.velo/talk_old.json`; delete it if you do not want it. When the Claude session is renewed, about the latest 6,000 characters are sent to Claude again so it can continue. The pictures in example windows are taken and shown on your Mac only.
- **Your Claude account:** Velo starts the unmodified Claude Code on your own Mac and never sees or stores your login. Claude Code can be signed in with a Claude plan or with an API key. How Anthropic treats plan use through third-party tools is up to Anthropic and can change: it may count as usage credits or be limited. Read their [current terms](https://code.claude.com/docs/en/legal-and-compliance); an API key is the option they recommend for third-party software.
- Usage counts against your own Claude account: about one screenshot per step, plus the ones sent ahead while you speak, and one session per Crew worker. Known routes, saved tools and quick routes do not need Claude to act, but with `prewarm` on, speaking still sends a screenshot ahead.
- The coding hand and the Crew may download files or install tools when a job needs it. To forbid that, add entries such as `Bash(curl:*)` to `codeDeny` in `~/.velo/config.json`.
- Only the main display is used.
- Real-microphone use with several speakers and multi-monitor setups are not well tested.

## Roadmap

- **App Store app** for iPhone and iPad, so you can talk to your Mac without Xcode. The script stays for people who want Velo to work on the device itself.
- **Windows version**: planned, no date yet. Velo runs on macOS today.
- **Android** tablets and phones, next to iPad and iPhone.
- **Velo Pact**: an outside security review, agents building things together in a sandbox, and quantum-safe sealing.
- Instant commands (Crew, Crew Race, quick routes) in more languages.
- Better handling of file Open and Save dialogs, and of several people talking at once with voice lock on.

Issues and pull requests are welcome. Almost all of the code was written with Claude Code.

## Contact

Questions, ideas, or collaboration: [amper200191@gmail.com](mailto:amper200191@gmail.com), or open an issue.

## About the films

The screen recordings in the film are real Velo sessions, sped up where marked. The live-action scenes were made with generative AI, the voices are synthetic, and the music is AI-generated. No real people appear in it.

The iPad and iPhone film and the Pact story show AI-made people on photos of real places, and photos of a real iPad and iPhone (from Unsplash) with real Velo recordings placed on their screens. Those recordings come from Apple's simulators, with the instructions typed by a script and the waiting cut or sped up. The Pact story, its company and its characters are made up. *Sintel* and *Big Buck Bunny* are © Blender Foundation, CC BY.

## License

MIT. Velo is an independent personal project and is not affiliated with Anthropic. Claude and Claude Code are trademarks of Anthropic.
