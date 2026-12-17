# Perch

A Dynamic Island for your Mac: a small black pill at the top-center of your main display that springs open on hover (on MacBooks with a notch, it wraps around the notch), with music, a focus timer, your calendar, a file shelf, clipboard history, download progress, dev status and an AI prompt.

Open source under the [MIT License](LICENSE). Not on the App Store: it uses a few private macOS APIs (lock screen widgets), so you build it yourself.

## Install

There's no download yet: you build Perch on your own Mac, which takes about 5 minutes. You need macOS 14 Sonoma or later (Apple silicon or Intel).

**1. Install Apple's command-line tools** (skip if you already have Xcode or ran this before):

```sh
xcode-select --install
```

They must include Swift 6; current versions do. The full Xcode app isn't needed.

**2. Download and build Perch:**

```sh
git clone https://github.com/Anurag-S1ngh/perch.git
cd perch
scripts/setup-signing.sh      # once: creates a local signing certificate
scripts/build-app.sh          # builds build/Perch.app
```

`setup-signing.sh` is optional but recommended: it creates a self-signed certificate on your Mac only (nothing is downloaded or uploaded), so macOS remembers Perch's permissions across rebuilds. Without it, you'd have to grant permissions again after every rebuild.

**3. Move it to Applications and open it:**

```sh
cp -R build/Perch.app /Applications/
open /Applications/Perch.app
```

Running it from `/Applications` makes permissions and launch at login stick.

**4. First launch:** the pill appears at the top-center of your screen, and a **Welcome & Permissions** window explains the basics. Allow only what you want (Calendar, Spotify/Music control, Bluetooth, Accessibility); every feature works on its own. You can reopen the window from the pill's right-click menu or Settings.

**5. Optional extras:**

- Start Perch automatically: Settings → General → **Launch at login**.
- Ask AI: paste an OpenCode Go or Anthropic API key in Settings → Ask AI (see [Ask AI providers](#ask-ai-providers)).
- CI status in the Dev tab: `brew install gh && gh auth login`.

Because you built it yourself, macOS doesn't show an "unidentified developer" warning. With Xcode installed you can also open `Package.swift` directly to build and debug.

### Updating

```sh
cd perch
git pull
scripts/build-app.sh
pkill -x Perch                  # quit the running copy
rm -rf /Applications/Perch.app && cp -R build/Perch.app /Applications/
open /Applications/Perch.app
```

Your settings, Shelf, clipboard history, AI chats and permissions carry over.

### Uninstalling

Quit Perch (right-click its capsule icon in the menu bar → **Quit Perch**, or run `pkill -x Perch`), then:

```sh
rm -rf /Applications/Perch.app
rm -rf ~/Library/Application\ Support/Perch     # Shelf, clipboard history, AI chats, API keys
defaults delete local.perch.app                  # preferences
security delete-keychain ~/Library/Keychains/perch-signing.keychain-db   # only if you ran setup-signing.sh
```

## Tabs (hover the pill)

| Tab | What it does | Goes live in the pill when… |
| --- | --- | --- |
| Home | Big clock, Now Playing card (hidden when nothing plays), battery ring + focus timer, a strip with CPU and memory usage (on by default) and, optionally, free disk space (orange below 10 GB) and download / upload speed (each can be turned on or off in Settings → Modules). Click it for Activity Monitor and the **Keep Awake** cup | — |
| Now Playing | Spotify / Apple Music artwork, progress, controls | music is playing |
| Focus | Pomodoro timer with 15/25/50 presets | a timer is running or paused |
| Calendar | Day agenda + month grid (click a day to see its events), **Join** button for Meet/Zoom/Teams links | a meeting starts within 10 min |
| Shelf | Drop files, links or text on the island; drag them back out later | something is dropped |
| Clipboard | History of what you copied (text, links, images, files): search, pin, drag out, Quick Look, add to Shelf, Ask AI; **⌃⌥V** opens it from anywhere | — |
| Dev | Listening ports (click to open, hover × to stop), git branch / changes / ahead-behind, latest GitHub Actions run | CI is running or just finished |
| Ask AI | Streaming answers from **OpenCode Go** (DeepSeek V4.1 Flash by default) or **Anthropic** (Claude); **⌥Space** opens it from anywhere | an answer is streaming / ready |

The battery shows in the pill when you plug in or unplug, and stays there below 10%.

Activities without a tab:

- **Downloads**: a file downloading into `~/Downloads` shows its name, percentage and a progress ring in the pill; when it finishes you get “Downloaded <name>” with the file icon (click to show in Finder) and the file is added to the Shelf, so hovering the pill gives you something to drag. This uses the same progress macOS shows on the file in Finder, so it works for apps that report it (Safari and Chrome-based browsers do). macOS may ask once for access to the Downloads folder.
- **Keep Awake**: stops the Mac (and, by default, the display) from going to sleep while idle, for 15 min / 30 min / 1 h / 2 h or until turned off. Start it from the cup on Home (click toggles, hold for durations), the right-click menu or `perch://awake`. While it's on, a small cup sits in the idle pill (or beside a live activity); it stops by itself below 10% battery.
- **Offline / back online** notifications (Settings → Alerts & HUDs).

### Clipboard history

- Remembers the last 50 items (25–200 in Settings); pinned items are kept beyond that. Everything stays on this Mac in `~/Library/Application Support/Perch/Clipboard` (readable only by you), or only in memory if you turn off “Keep history after quitting”.
- Never saves items marked as concealed or transient (how 1Password, Bitwarden and other password managers mark copied passwords) or anything copied from Keychain Access, Passwords, 1Password, Bitwarden, KeePassXC, LastPass or Dashlane.
- **Click** an item (or **↑ ↓** then **↩**) to copy it back; turn on “Paste right away” to have Perch paste it into the app you were in (needs Accessibility). Right-click for Paste, Pin, Open, Quick Look, Add to Shelf, Ask AI About This and Delete. Items can also be dragged out.

### Island behaviour

- **Macs with a notch**: the idle island is the notch itself; hover it and it grows open. Live activities sit on both sides of the notch (album art and a waveform, a download's name and progress, the volume bar…), and longer messages like notifications and “Downloaded …” drop down below it. Indicators such as the Keep Awake cup sit just right of the notch. On Macs without a notch you get the floating pill; Settings → Island → **Simulate a notch** previews the notch layout.
- **Hover** the pill: it grows slightly ("peek"), then springs open once the pointer comes to rest on it. Sweeping across it on the way to a tab or menu doesn't open it. **Two-finger swipe down** also opens it; **swipe up** or **Esc** closes it (and it stays closed until your cursor leaves).
- **Swipe left/right**: skips songs when music is showing, otherwise switches tabs.
- **HUDs**: volume and brightness changes show in the pill (style: bar / percentage / both; colour: white / system accent / album artwork). Turn on **Settings → HUDs → Replace the macOS indicator** to hide macOS's own one: Perch then handles the volume/brightness keys itself (⌥⇧ for quarter steps, like macOS). This needs Accessibility permission. Outputs without software volume (some HDMI/USB devices) are left to macOS.
- **Lock screen**: when you lock the Mac, the island appears on the lock screen with a padlock (and a waveform if music plays), plus widgets under the clock: Now Playing with working controls, battery, next meeting and a running focus timer. Uses private SkyLight APIs (like other island apps); a macOS update could break it. Toggle in Settings → Lock screen.
- **Notifications** in the pill, one at a time: Bluetooth devices connecting and disconnecting (with AirPods battery), a greeting with an opening padlock when you unlock, Low Power Mode, fully charged, and the new song's title when the track changes.
- **Music**: the waveform and progress bar take their colour from the album artwork.
- **Little touches**: sparkle bursts when a focus session ends or the battery is full, haptics when the island opens and on swipes (Settings → Island → Haptic feedback), quick confirmations (✓ Copied, "Next track") for actions.
- **Two activities at once**: when a second thing is live (e.g. a focus timer while music plays), it rides alongside in a small bubble; click it to open that tab.
- **Recent** (🔔 in the expanded header): the last 25 notifications, including ones that only flashed or were silenced.
- **Right-click the pill** for quick actions: Start/Pause Focus · Keep Awake · Clipboard History · New AI Chat · Clear Shelf · Quiet Mode · Hide Island for 1 Hour · Settings.
- **Gets out of the way**: hides during full-screen video and presentations (video players, Keynote/PowerPoint, browsers in full screen), while the screen is shared or recorded, and when snoozed; the idle pill shrinks when an app's menus reach the middle (needs Accessibility). Double-tap ⌥ still opens it.
- **Quiet mode** keeps the pill still (notifications go to Recent). To follow macOS Focus, add two Shortcuts automations: “When any Focus turns on → Open URL `perch://quiet/on`” and “turns off → `perch://quiet/off`” (Apple's Focus API is reserved for apps with a special entitlement).
- **Now Playing**: system volume slider and an output-device picker (speakers, AirPods, AirPlay).
- **Shelf**: the first hover after something is added (dropped, added from Clipboard, or a finished download) opens straight on the Shelf so you see it; after that the island opens as usual. Space for Quick Look on the hovered file; right-click for Quick Look, AirDrop and Share; items clear themselves after a week (Settings → Modules).
- **Focus**: drag up/down on the ring to set any length; pick the end sound in Settings → Modules.
- **Status card**: connected AirPods / Bluetooth accessory battery (needs Bluetooth permission).
- **Reduce Motion**: with System Settings › Accessibility › Display › Reduce motion on, springs become short fades and blur, scaling, sparkles, the waveform motion, the hover peek and the swipe nudge are turned off.

### Keyboard

| Shortcut | Does |
| --- | --- |
| **Double-tap ⌥** | Open/close the island with keyboard control (needs Accessibility; **⌥⇧Space** also works, with or without it) |
| **⌃⌥V** | Clipboard history: type to search, **↑ / ↓** to move, **↩** to copy (or paste) |
| **← / →** or **1–9** | Switch tabs, whether the island was opened by shortcut, hover or click (Settings → Island → "Keyboard control when opened with the mouse"; your app gets focus back when the island closes). Arrows wrap around (← on Home → Ask AI) and also work on Ask AI while its input is empty |
| **Space** | Play/pause music |
| **Esc** | Close the island |
| **⌥Space** | Ask AI (grabs any text you've selected first) |

All of it can be switched off in Settings (HUDs, Notifications, Gestures). Bluetooth notifications ask for permission only when you click **Allow Bluetooth…** in Settings.

### Menu bar icon hiding

Perch also tidies the right side of the menu bar (like Bartender/Ice):

- **Click** Perch's capsule icon to show or hide the extra icons; they hide again after 12 seconds. **Right-click** (or ⌥/⌃-click) it for Perch's menu.
- Everything to the left of the thin `│` divider is hidden. On first launch Perch places itself just left of the eight right-most icons (clock, Control Center, Spotlight, battery, input, Bluetooth, Wi-Fi, Focus), so the rest is hidden by default.
- To change what's hidden, show the icons, then hold ⌘ and drag icons across the divider. Positions are remembered.
- Turn it off in Settings → Menu bar.

Settings (right-click the pill or the capsule icon → Settings…) has five tabs: General · Island · Alerts & HUDs · Modules · Ask AI.

### Ask AI providers

- **OpenCode Go** (default): paste a personal API key from opencode.ai/console on a workspace with a Go subscription. Model: DeepSeek V4.1 Flash only, with low reasoning effort. DeepSeek is a "restricted" model on Go, so a workspace owner must enable **Settings › Privacy › Regions → Global** first. Requests go to `opencode.ai/inference/go/openai/v1/chat/completions` with a per-conversation `x-opencode-session` header, as Go asks clients to do.
- **Anthropic**: an API key from console.anthropic.com. Models: Claude Haiku / Sonnet / Opus 5.5.

Each provider keeps its own key and model choice, so you can switch back and forth.

Ask AI extras: code in answers shows as code blocks with a **Copy** button; **📎** attaches your clipboard; text selected in another app is attached automatically when you press ⌥Space (needs Accessibility); the **history** button reopens past conversations (last 30, stored in `~/Library/Application Support/Perch/conversations.json`); **✎** starts a new chat.

You can also save a key from the terminal:

```sh
pbpaste | build/Perch.app/Contents/MacOS/Perch --store-key opencode-go   # or: anthropic
```

### perch:// links

Handy for Shortcuts automations: `perch://quiet/on` · `perch://quiet/off` · `perch://quiet/toggle` · `perch://hide?minutes=60` · `perch://show` · `perch://settings` · `perch://welcome`.

Also: `perch://awake` (until turned off) · `perch://awake?minutes=60` · `perch://awake/off` · `perch://awake/toggle` · `perch://clipboard` · `perch://open/<tab>` with `home`, `media`, `focus`, `calendar`, `shelf`, `clipboard`, `dev` or `ai`.

## Permissions

Perch asks only when a feature needs it, all from **Welcome & Permissions**: Calendar, control of Spotify/Music, Bluetooth, and Accessibility (hiding the macOS volume/brightness indicator, sending selected text to Ask AI, pasting a clipboard item for you). macOS itself may ask once for the Downloads folder when the first download finishes.

**Stable signing:** `scripts/setup-signing.sh` creates a self-signed "Perch Developer" certificate in its own keychain (`perch-signing`, random password stored in `~/Library/Application Support/Perch/signing-keychain.pass`), and `build-app.sh` signs with it. A stable identity means macOS keeps Perch's permissions across rebuilds. Without it, builds are ad-hoc signed and permissions reset every rebuild.

**API keys** are stored in `~/Library/Application Support/Perch/secrets.json` (readable only by your user), the way CLI tools like OpenCode store theirs. Not the Keychain: without an Apple Team ID, macOS ties Keychain items to each exact build, so every rebuild would ask for your login password.

## Limits

- Browser audio (YouTube etc.) isn't shown. Apple blocks the private Now Playing API for third-party apps on macOS 15.4+, so only Spotify and Music are supported.
- The island lives on the primary display.
- CI status needs the GitHub CLI (`brew install gh` + `gh auth login`).

## Architecture

| File | Role |
| --- | --- |
| `IslandPanel.swift` | Transparent, non-activating panel above all windows and spaces |
| `IslandController.swift` | Mode (idle/live/expanded), tabs, hover/drag detection, keyboard focus hand-off |
| `IslandView.swift` | Island shape, spring animations, tab strip, drop target |
| `IslandModule.swift` | Module base class and registry (highest-priority live module owns the pill) |
| `Modules/*.swift` | One file per feature |
| `Support/System.swift` | Shell runner, AppleScript runner, secrets file, global hotkeys |
| `Support/Notch.swift` | Notch detection (and the simulated notch for testing) |
| `Support/SystemMonitor.swift` | CPU / memory / network / free disk sampling for Home, offline/online notifications |
| `Settings.swift` | Settings window |
| `Welcome.swift` | Welcome & Permissions window, permission checks |
| `LockScreen.swift` | Island + widgets above the lock screen (SkyLight) |
| `SystemHUDReplacer.swift` | Media-key tap that replaces the macOS volume/brightness indicator |
| `MenuBarHider.swift` | Menu bar icon hiding |
| `VisibilityWatcher.swift` | Hides the island for full-screen media, screen sharing, snooze; menu overlap |

**Adding a module:** subclass `IslandModule`, override `isLive` (or call `flash(for:)`), override `compactLeading/compactTrailing/expanded`, and register it in `AppDelegate`. Optional hooks: `notchWing` / `prefersBelowNotch` (layout around a notch), `showsIndicator` (a small icon in the idle pill / side bubble, like Keep Awake), `expandTab` (which tab opens when the pill is clicked while the module is live) and `handleKey(_:controller:)` (keys while its tab is open).

## Privacy

Perch has no analytics, accounts or servers. Everything it stores stays in `~/Library/Application Support/Perch` and Perch's preferences on your Mac. The only network requests are Ask AI (to the provider you pick, with your own key), the Dev tab's `gh` calls to GitHub (only for repos you add), and Spotify album artwork (from the artwork link Spotify itself provides).

## Contributing

Issues and pull requests are welcome. Keep each feature in its own module where you can, run `scripts/build-app.sh` before opening a PR, and use [Conventional Commits](https://www.conventionalcommits.org) messages (`feat:`, `fix:`, `docs:` …), like the existing history.

## License

[MIT](LICENSE)
