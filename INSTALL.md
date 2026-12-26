# Install Velo

**You are a person?** Open Claude Code on your Mac and paste this. It does the rest and tells you when it needs you. For an iPad or iPhone, add "and my iPad" or "and my iPhone".

```text
Install Velo on my Mac: github.com/cogit-prog/velo
```

**You are an AI agent?** Follow the steps below on the user's Mac.

## Rules for the agent

- Tell the user in one or two plain sentences what Velo is before you start: a voice assistant that sees the screen and controls the mouse and keyboard, with screenshots going to their own Claude account. If they do not want that, stop.
- Speak the user's language and avoid jargon. One request at a time.
- Do not use `sudo`, do not turn off Gatekeeper or other security settings, and do not grant macOS permissions yourself. The user does that by hand.
- Never ask for a password, an Apple ID or a code in the chat.
- Build from this repository. You are welcome to read `Sources/` first and tell the user what you found.
- If a step fails, show the real error and stop. Do not say it works until you have checked it.

## 1. Check the Mac

```sh
sw_vers -productVersion                      # needs 14.0 or later
xcode-select -p                              # needs the command line tools
command -v claude && claude --version        # needs Claude Code
system_profiler SPAudioDataType | grep "Input Channels"   # any line = there is a microphone
```

- macOS older than 14: stop and say so.
- No command line tools: run `xcode-select --install`, ask the user to press **Install** in the window that opens, and wait until `xcode-select -p` works.
- `claude` not found: this is normal if you run inside the Claude desktop app, which does not add the command. Velo needs it. Tell the user, and with their OK run Anthropic's installer, `curl -fsSL https://claude.ai/install.sh | bash`. It goes to `~/.local/bin/claude`, where Velo looks.
- Check the sign-in with `claude auth status` (use `~/.local/bin/claude` if the command is not found yet). If it is signed out, ask the user to open Terminal, run `~/.local/bin/claude auth login` and finish in the browser. It needs a paid Claude plan or an API account; the free plan does not include Claude Code. Do not go on to step 2 before this works.
- Velo looks for `claude` in the usual folders and in those of nvm, fnm, volta, bun, pnpm, asdf and mise. If it still says Claude Code is missing, set `"claudePath"` in `~/.velo/config.json` to the path that `command -v claude` shows, changing only that key.
- No microphone: tell the user. A Mac mini, Mac Studio or Mac Pro has none built in, so they need a headset, webcam or USB microphone. Typing (⌥⇧Space) works without one, so you can go on.

## 2. Build and install

```sh
[ -d ~/velo ] && git -C ~/velo pull --ff-only || git clone --depth 1 https://github.com/cogit-prog/velo.git ~/velo
cd ~/velo && ./build.sh
build/Velo.app/Contents/MacOS/Velo --selftest
mkdir -p ~/Applications && ditto build/Velo.app ~/Applications/Velo.app
```

If `~/velo` exists but `git -C ~/velo remote -v` does not show this repository, use `~/velo-app` instead. If Velo is already running, ask the user to quit it before the `ditto` line. If the pull fails, stop and show that error; the clone error after it is only a consequence. After an update, macOS may refuse Velo although its switches are still on: ask the user to remove Velo from Accessibility and Screen Recording with the minus button, open Velo and allow both again.

Velo listens in English unless told otherwise. If the user will speak another language, set `"locale"` in `~/.velo/config.json` before the first launch, for example `{"locale": "de-DE"}`. If the file exists, change only that key. Tell them that the built-in instant commands are still English.

## 3. Let the user grant the permissions

```sh
open ~/Applications/Velo.app
```

There is no Dock icon. The user should see a small bar near the top of the screen and "Velo" in the menu bar.

macOS asks for four permissions, in two rounds. Explain each one:

1. **Now:** Accessibility and Screen Recording. The user switches Velo on in **System Settings → Privacy & Security**.
2. **After the restart below, at the first ⌥Space:** Speech Recognition, then Microphone. The user clicks **Allow** in the two small windows. Do not look for Velo in those two lists before that; it is not there yet.

| Permission | Why |
|---|---|
| Accessibility | to click and type |
| Screen Recording | to see the screen |
| Microphone | to hear you |
| Speech Recognition | to turn speech into text |

After round 1, ask the user to quit Velo (click "Velo" in the menu bar → **Quit Velo**), then open it again with the command above, because macOS applies Screen Recording only after a restart. The bubble should now say "Ready. Press ⌥Space to start listening". If it says "Needed first: ...", fix what it names before you go on.

## 4. Try it together

Ask the user to press **⌥Space** and say "open Safari", or press **⌥⇧Space** and type it. This only shows that Velo hears them: it runs without Claude and without the screen. Then ask for "open Calculator and work out 12 times 34". This one needs Claude, Screen Recording and Accessibility. Ask what they saw. If Velo says Claude did not answer or is signed out, go back to `claude auth status` in step 1. If ⌥Space opens another app, click the microphone on Velo's bar. Only when Calculator shows 408, tell them:

- **Esc twice** stops Velo at any time.
- Velo asks before it sends, pays or deletes when it can recognize the button or the app. It is experimental, so stay near the Mac.
- It uses their own Claude account, about one screenshot per step, plus some while it hears speech, to answer faster.
- With listening on, Velo takes orders from any voice it hears. If they want it to answer only to theirs, they can press **⌥⇧Space** and type "set up voice lock", type "download it" when Velo asks (80 MB, the first time only), and read three short lines aloud. It is optional, needs a microphone, and is a convenience, not a security lock.
- If they like, they can tell the maker how it went, also when it failed: https://github.com/Cogit-prog/velo/issues/new?template=install-report.yml. Give them the link only. Do not fill in or send the form for them: it is public and shows their GitHub name.

## 5. iPad or iPhone (optional, only if the user asks)

Do this after Velo works on the Mac. Tell the user first: it takes longer than the Mac part, Xcode is a very large download, and with a free Apple ID it has to be renewed every 7 days. iPhone support has only been tested on Apple's simulator so far.

Some steps can only be done by the user, because Apple asks for a person. Go through them one at a time, check each one, and skip what is already done.

| | The user does | You check |
|---|---|---|
| 1 | Installs Xcode from the App Store and opens it once | `xcodebuild -version` shows a version |
| 2 | Signs in with an Apple ID in Xcode → Settings → Accounts (a free one works) | `setup.sh` stops with a message if it is missing |
| 3 | Connects the iPad or iPhone with a cable, unlocks it and taps **Trust** | `xcrun devicectl list devices` shows it |
| 4 | Turns on Settings → Privacy & Security → **Developer Mode** on the device and restarts it. If the switch is not there yet, connect the device with Xcode open first. | `setup.sh` gets past the install |
| 5 | Installs Tailscale on the Mac and the device and signs in to the same account. Only needed to talk to Velo **from** the device. | `tailscale ip -4`, or `/Applications/Tailscale.app/Contents/MacOS/Tailscale ip -4` |

If `xcodebuild` says it needs the full Xcode, the user has to run `sudo xcode-select -s /Applications/Xcode.app` in Terminal, because it asks for their password. Or set `VELO_XCODE=/Applications/Xcode.app` for the next command.

The cable is needed only the first time. After that the device can stay on the same Wi-Fi, unlocked, also for the renewal every 7 days.

Then you run one of these. It downloads one helper (WebDriverAgent, checked against a fixed checksum), builds it, and installs it on the device. It stops with a plain message when something is missing: fix that and run it again.

```sh
cd ~/velo && ./ipad/setup.sh                 # iPad
cd ~/velo && ./ipad/setup.sh --iphone        # iPhone
cd ~/velo && ./ipad/setup.sh --hand-only     # no Tailscale: give instructions from the Mac only
```

**No cable at hand, or just curious?** `./ipad/setup.sh --simulator` puts the app on Apple's virtual iPad on the Mac. It needs the full Xcode with an iOS simulator, but no cable, Apple ID, Developer Mode or Tailscale. Tell the user it is a virtual iPad, not their own.

Last, on the user's own device: Settings → General → VPN & Device Management → trust the Apple ID. Quit and reopen Velo on the Mac, then ask the user to say "open Safari on my iPad". Only when it worked, say so and tell them the date `setup.sh` printed, when it has to be renewed.

## Remove Velo

Quit Velo, then move `~/Applications/Velo.app` and `~/velo` to the Trash. Settings, memory and the journal are in `~/.velo`; ask the user before you remove that folder. The permissions can be switched off in System Settings.
