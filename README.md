# Distiller

A native SwiftUI launcher for running Windows games on Apple silicon Macs with Wine, built around shareable, hardware-aware **recipes**.

![My Library: Diablo Immortal, StarCraft II and World of Warcraft under Battle.net, Guild Wars and Guild Wars 2, and Steam with its games](site/assets/app-library.png)

**Website and game catalogue:** [nullfx.github.io/distiller](https://nullfx.github.io/distiller/). Its **Install in Distiller** buttons are `distiller://install?game=<slug>&recipe=<id>` links: Distiller looks the recipe up in the community catalogue and asks before installing anything.

> **Status: early development.** Games install and run from recipes on real Macs, including Steam and Battle.net with the games they install; recipes can be created in the app, proven with a community check, tried with other setups and submitted to the community catalogue with measured reports. Expect rough edges.

## Install

**[Download Distiller](https://github.com/nullfx/distiller/releases/latest/download/Distiller.dmg)** (the latest release, signed and notarized), open `Distiller.dmg` and drag Distiller to Applications. [All releases](https://github.com/nullfx/distiller/releases) have notes and checksums.

**The `distiller` command.** Everything the app does also works from Terminal. Choose **Distiller ▸ Install Command-Line Tool…** (or **Settings ▸ General**): it links `/usr/local/bin/distiller` to the tool inside the app, so it's always the app's version. macOS asks for your password once; your shell's files aren't changed. The menu item becomes **Uninstall** (or **Repair**, if the link points at a copy of Distiller that has moved), and **Copy Command** gives you the command to run yourself instead.

## Requirements

- An Apple silicon Mac with macOS 14 or later (macOS 27 recommended for Game Porting Toolkit 4).
- To build from source: Xcode 16 or later (it provides the Swift toolchain and macOS SDK, even when you edit in VS Code).
- Rosetta for x86_64 Wine builds, Wine, winetricks and cabextract. The app's **Setup Assistant** (or `distiller setup install --all`) installs these; see below.

## Build and test

```sh
swift build
swift test
swift run distiller hw            # prints this Mac's hardware fingerprint
swift run DistillerApp            # opens the app without bundling it
Scripts/bundle-app.sh           # builds dist/Distiller.app
```

Set `DISTILLER_HOME=/tmp/distiller-dev` while experimenting to keep test bottles out of `~/Library/Application Support/Distiller`.

## First-run setup

The app opens the **Setup Assistant** when something required is missing (it's also under **Distiller → Setup Assistant…** and in Components). It checks for, and installs:

| Item | How |
| --- | --- |
| Rosetta | `softwareupdate --install-rosetta`, after macOS asks for an administrator password. |
| Wine | The newest Wine Staging (or Devel) build the community repository's sources list ([Gcenx/macOS_Wine_builds](https://github.com/Gcenx/macOS_Wine_builds)), checked against its listed SHA-256. Other builds (CrossOver-based, Sikarugir) are downloaded when a recipe names them, and games that are missing theirs are listed with **Get What Your Games Need**. |
| winetricks | The `winetricks` script from the newest [Winetricks](https://github.com/Winetricks/winetricks) release the sources list, checked the same way. |
| cabextract | `brew install cabextract`, if Homebrew is installed. |
| D3DMetal | Not downloadable for you: Apple's license requires you to download the Game Porting Toolkit yourself. The assistant links to Apple's download page and imports the disk image. |

From a terminal: `swift run distiller setup` shows the status and `swift run distiller setup install --all` installs what's missing.

### Keeping components up to date

**Settings ▸ Updates** sets how Distiller keeps Wine, DXVK, DXMT and winetricks current: **check, and ask before installing** (the default: it checks when the app starts and once a day, and Components shows **Update** next to anything new), **install updates automatically**, or **don't check**. **Check for Updates** in the Components toolbar works in every mode. An update installs next to the version it replaces and becomes the **active** version: new games use it, and games move to it the next time they start (a game's Wine only ever moves forward, because Wine updates a bottle in a way older builds can't read). **Make Active** on an older version (right-click it) keeps that component there; automatic updates then skip it. A game can also **stay on** a version instead of following updates: in the recipe workshop, **Bottle ▸ Versions** has a choice for its Wine build, graphics layer and winetricks (`distiller games versions <game>` from a terminal). Staying keeps a working game as it is, but it may miss fixes; Wine can only stay on the build the game uses now or a newer one. Before a game moves to a newer Wine, Distiller saves a **restore point** (a copy of its bottle, which takes almost no space at first) and updates the bottle, then asks after the first session whether the game works: **It Works** removes the copy, **Roll Back** puts it back and keeps the game on its old Wine (also in the workshop's Bottle tab, or `distiller games restore <game> --rollback`). **Settings ▸ Updates ▸ Keep restore points** sets how long copies stay: until you confirm the game works, up to 1, 7 (the default) or 30 days, or until you remove them. If a game won't work after moving to newer components, **Rebuild with Current Components…** (workshop ▸ Bottle) installs its recipe into a new bottle with the active versions, in the same window as a fresh install, reusing the files and folders you chose before where it can. The old bottle is kept until you decide: **Keep New Bottle** moves it to the Trash, **Switch Back** returns to it (`distiller games rebuild <game> [--keep|--switch-back]`). Anything the game keeps inside its bottle, such as saves under `C:\users`, isn't carried over. Versions no game needs are removed after an update, or with **Remove** in Components. D3DMetal and Wine builds you imported aren't checked or removed automatically, since they come from your own downloads.

**Components** is a catalogue of everything Distiller can run games with, not just what your games use today: every published Wine build, graphics layer and winetricks source (and anything you added or imported), with each version it lists. **All** / **Installed** in the toolbar narrows it; the chevron beside a component shows its versions. **Install** any version, including older ones (an older version you install is kept). Right-click a version to **Make Active**, **Keep Even When No Game Needs It** (cleanup never removes a kept version), or **Skip This Version…**: it goes to the Trash and is never installed as an update again, while newer versions still are. For example, keep Wine Staging 11.21, skip 11.23 because it broke a game, and still get 11.24 when it comes out. A version a game stays on, or one that a bottle has already moved to, stays installed and the app says why. Right-click a component and turn off **Take New Versions** to stop updates for it altogether. From a terminal: `distiller sources list [--installed]`, `distiller sources install <tag> --version <v>`, `distiller sources updates <tag> on|off`, `distiller components keep <id@version> [--off]` and `distiller components skip <id@version> [--off]`.

Settings ▸ Updates also checks for a newer **Distiller**, from the GitHub releases of the repository your copy was built from (a fork's copies update from the fork). It's announced once (and **Distiller ▸ Check for Updates…** checks Distiller and the components on demand, always saying what it found), and installs only when you choose **Install and Relaunch**: Distiller downloads the disk image, checks it against the release's checksums and that it's signed by the same developer as your copy and notarized by Apple, moves your current copy to the Trash and reopens the new one. If it can't replace itself where it is, it opens the checked disk image for you to drag to Applications. `distiller app check` and `distiller app download` do the same from a terminal (without installing).

From a terminal: `distiller components check`, `distiller components update [<id>]`, `distiller components use <id>@<version>`, `distiller components clean` and `distiller components updates [ask|auto|off]`.

### Steam, Battle.net and their games

Install Steam or Battle.net like any game (a recipe that runs its installer; they need a Wine build derived from CrossOver's source, such as Sikarugir's, whose interface standard Wine builds draw black). Every game the launcher then installs, whether you install it from Distiller or in the launcher's own window, appears in My Library under the launcher's entry (expand or collapse it with its arrow), with its own icon; Blizzard games appear as soon as they can be played, even while Battle.net is still downloading the rest. **Open** starts the launcher, and it counts as running while its bottle's Wine is up. **Play** starts the game through its launcher (starting the launcher first if needed); **Stop** ends just the game; **Uninstall in Steam…** asks Steam to remove it, and **Uninstall in Battle.net…** brings up Battle.net to do it there; the entry goes once the launcher has removed the game. A Steam game's recipe holds its own launch options (Battle.net takes none from Distiller); the launcher's bottle settings (Wine, graphics layer, Windows version, components) are the launcher's and shared by all its games.

**How Steam starts** (Steam's recipe workshop ▸ *When Steam starts*, or `distiller games steam-options <steam> --start big_picture --friends offline`): open in its normal window or Big Picture, and your Friends status (online, away, invisible, or signed out of Friends while staying signed in to Steam). Distiller applies them whenever it starts Steam, for itself or for one of its games; the status is written where Steam saves its own, so Steam starts in it. Steam can't be kept in Small Mode or the menu bar here: it opens its full window once it has signed in. They're yours, on this Mac, never part of a recipe.

**Launcher stages (1.3).** Each way of setting up a launcher is a **bottle stage**: Steam with Sikarugir and D3DMetal is one, Steam with Wine Staging and DXVK another. Each is a Steam profile in a bottle of its own, shared by every game that uses it. A game's community recipe names the stage it runs in (and any launcher the game comes with, such as Baldur's Gate 3's Larian Launcher, as a **launch stage**) instead of a Wine setup of its own, so the same game under two Steam setups is two configurations. Adding such a recipe asks the Steam in your library that runs as the stage says to install the game. If you don't have that Steam setup yet, Distiller offers to set it up from Steam's installer in a new bottle; sign in there, and Steam installs the game. In a game's recipe workshop, **Runs through** adds the game's own launcher: its program in the game's folder, and the arguments that skip it if it has them.

Adding a Steam game's recipe (one that starts Steam with `-applaunch <app ID>`, as exported from a game under Steam) never makes a bottle of its own: Distiller asks the Steam in your library to install the game (Steam shows its install dialog), and when Steam has finished the game appears under Steam with the recipe's launch options, notes and name; if Steam already has the game, they're applied at once. Add Steam first. A game's recipe holds its own launch options; Steam's bottle settings (Wine, graphics layer, Windows version, components) are Steam's and shared by all its games. Steam's window needs a Wine build derived from CrossOver's source; standard Wine builds draw it black.

### Shortcut apps

Right-click a game ▸ **Create Shortcut App…** makes a Mac app with the game's icon (in /Applications unless you choose another folder), such as `Guild Wars 2.app`. Opening it starts the game without opening Distiller, so you can keep games in the Dock or find them in Spotlight and Launchpad. The shortcut runs in the background while you play (the game shows its own icon in the Dock) and records your play time when the game quits; opening it again while the game runs does nothing. If the game can't start (it's no longer in your library, its drive isn't connected), it says why and offers to open Distiller. It finds Distiller wherever it is, so moving or updating Distiller doesn't break shortcuts. Distiller shows a game started this way as running. From a terminal: `distiller games shortcut <game> [--to <folder>]`.

### Keyboard

Copy and paste work between your Mac and Windows programs: the clipboard is shared. **Settings ▸ Games ▸ Use ⌘ as Ctrl in Windows programs** (on unless you turn it off) makes ⌘C, ⌘V and other ⌘ shortcuts act as their Ctrl versions, as Windows programs expect; with it off, use Ctrl+C and Ctrl+V. **Use Option as Alt** (off unless you turn it on) is for games with Alt shortcuts. Distiller writes both into a game's bottle before it starts, so a change applies at its next start (for Steam's games, Steam's).

### Wine builds Distiller doesn't know yet

Recipes name the Wine build they were checked with by family: `winehq` (WineHQ's releases, built by Gcenx), `crossover` (built from CodeWeavers' published CrossOver sources) or `sikarugir`, optionally pinning an exact build and version. Installing a recipe, in the app or with `distiller install <recipe.yaml>`, first gets everything it needs that isn't on your Mac: the Wine build, the graphics layer (DXMT or DXVK) and winetricks, each a version listed in the community repository's sources (`components/`) with its download address and checksum, downloaded from its publisher and checked before it's used. Distiller never asks GitHub for anything to do this, so it works without a GitHub account; new versions reach those lists as reviewed pull requests, and Distiller picks them up with the catalogue (`distiller sources refresh`, `distiller sources list`). To find the setup a game runs best with, open its settings ▸ Bottle ▸ **Setups** and choose **Try Another Setup…**: pick a Wine build (installed, or one Distiller can download), a graphics layer (WineD3D, DXVK, DXMT, D3DMetal) and its **Build**: **Latest version** (follows updates), **Stay on** one version (installed or to download), or, when the Wine build ships its own copy of that layer, the one listed under **Included with** that Wine, which its publisher may have tuned for it; a line under the picker says whether the chosen Wine ships one. **Older Direct3D** adds a Direct3D wrapper, for games made for DirectDraw or Direct3D 8 or 9: it draws them with Direct3D 11, which DXMT or D3DMetal take to Metal, instead of Wine's slower OpenGL path (none is listed yet: one tried didn't run Guild Wars Reforged, so the choice appears once a wrapper that works is added to the community's sources). With DXVK, **Vulkan driver** swaps the MoltenVK the Wine build ships for another version. Both are in the recipe's settings too (they make a recipe schema 6, part of its configuration), download from their publishers when a game needs them, and are listed in Components; launchers' games can't use them yet. From a terminal: `distiller games setups try <game> --graphics dxvk --vulkan-driver moltenvk@1.4.2`. Recordings are kept per build, so two versions of DXMT compare side by side. Only the graphics layer changing uses the game's own bottle; another Wine gets a copy of it (free on APFS), or, if that Wine can't open it, the recipe installed again. Play each setup and choose **Record Performance…** to compare frame rates; **Use This Setup** makes it the game's (your local copy of its recipe changes too, ready to submit), and you can switch back until you keep it. Steam and Battle.net games share their launcher's bottle, so their setups are the launcher's: trying one from a game says so and names the games it would change, and using it moves the launcher and all its games to it (you can switch back until you keep it). A build you use stays the game's choice on this Mac (never part of the recipe), shown and changed in **Bottle ▸ Versions**, which lists a Wine's own layer too. From a terminal: `distiller games setups list|wines|builds|try|play|use|discard` (`try --build <version|bundled>`).

If a game in your library loses its Wine build (removed by mistake, say), its row offers **Get** the build it needs, and Components and the setup assistant list what your games need with **Get What Your Games Need** (`distiller games repair` from a terminal). A source labelled as including Apple's D3DMetal is downloaded only after you agree; D3DMetal itself is never downloaded (import it from your own Game Porting Toolkit download).

When a recipe names a family no source provides, Distiller asks where it comes from instead of failing: the publisher's GitHub repository (**Find Files** lists its release downloads; choose the one to install), its licence, and, for builds that leave out common libraries (GStreamer, FFmpeg, GLib), another Wine build to take them from (such as Wine Staging). **Download, Check and Install** downloads it only if GitHub publishes a checksum for the file and it matches, adds the missing libraries, makes sure every library it loads is there, and says whether it includes D3DMetal (its publisher answers for that) and whether it can run D3DMetal and DXMT. Then **Submit Source to the Community…** opens a pull request so other players' Distiller knows it too, and the recipe's install carries on. From a terminal: `distiller sources files <owner/name>`, `distiller sources add <file.yaml>`, `distiller sources install <tag>`.

### Recording performance

Choose **Record Performance…** from a game's menu in My Library. Distiller starts the game ready to record and opens a small panel that stays above it. Set the game's resolution and graphics detail first and get past loading screens (they lower the result), then click **Start Recording** and play for at least two minutes. The panel shows the frame rate as you play; **Stop Recording** shows the average, the 1% and 0.1% lows (the frame rate of the slowest frames, where stutter shows) and a per-minute chart, and saves the recording on this Mac. Fill in what only you know (detail preset, frame limit or vsync, the game's own resolution, upscaling); Distiller notes the window size and the screen's refresh rate itself.

Recording uses Apple's Metal performance HUD, kept invisible, so it works when a game draws with D3DMetal, DXMT or DXVK; WineD3D draws with OpenGL and can't be recorded yet, and games started through Steam aren't supported yet. The HUD only turns on when a game starts, so a game already running needs to be quit first, unless Settings ▸ Games ▸ **Always start games ready to record performance** is on. From a terminal: `distiller launch <game> --measure`, `distiller performance summary <launch log>` and `distiller performance list <game>`.

## Creating recipes

**Create Recipe…** in My Library (⌘N) walks through three starting points:

- **A game already on this Mac**: choose its folder and the program to launch. Distiller reads the program's imports to suggest a graphics layer, Windows version and winetricks. The recipe asks each player for their own copy of the folder (a `user_folder` step); you can copy the folder into the bottle (an instant APFS clone on the same drive) or use it where it is.
- **A Windows installer**: Distiller runs it in a new bottle, then you pick the program it installed.
- **An empty bottle**: set up the bottle yourself. Installers you run from Distiller are added to the recipe.

The community check records the installer's checksum and, when the installer is signed, its publisher (for example `signer: "Valve Corp."`). Players' copies then pass if either matches: the checksum while the publisher keeps serving the same file, the signature once they ship a new one (Distiller then notes that the installer changed, and the recipe's author sees it in the workshop). Signatures are checked as of their timestamp, so an installer signed while its certificate was valid stays valid after the certificate expires. For installers that must be signed (a game launcher's, such as Battle.net's), turn on **The installer changes with updates**. `distiller recipe check-signature` checks a file from a terminal.

The recipe's **official installer** link can be typed in, or found with **Get from Download Page…** in the workshop: browse to the publisher's download page in Distiller's private browser and click the Windows download, and Distiller records the page and the first of the download's links that works without the page (`distiller recipe check-link` tests links from a terminal). While a game installs, a window lists every step (the bottle, its settings, each component such as fonts, .NET Framework or the Visual C++ runtime, then the game's installer), checks them off as they finish and shows how long the current one has been running; some, such as .NET Framework, can take half an hour or more. **Cancel Install…** stops it and removes the new bottle. If none works on its own (some publishers' links need the page's cookies, or expire), choose **Use the Download Page**: the recipe keeps only the page, and each player downloads the installer there in Distiller's browser when they install it. Distiller checks the file is the same installer (by its checksum, or its publisher's signature) before using it. On the command line, `distiller install` asks for the path of the file you downloaded, or takes it with `--file installer=<path>`.

Every authored game opens in the **recipe workshop**: choose the program, adjust settings, edit the YAML directly (a plain-text editor: no curly quotes or other automatic changes) or in your own editor (**Open in Editor**; when you come back to Distiller your changes appear in the YAML tab, and **Save YAML** applies them), run installers and Wine tools, and play to test. Changes to the Windows version, registry, graphics layer or winetricks are applied to the bottle when you save.

**Configurations.** A game can have many recipes, its **configurations**: each a mix of a Wine build (and version, if pinned), a graphics layer (and version), winetricks components and, optionally, the Macs it's built for (**Built for** in the workshop: memory, chip). Distiller names a recipe from those, such as `guild-wars-2-3f9a1c07`, so you never type an ID and the same setup gets the same ID on every Mac; the workshop shows it. Change the Wine build or graphics layer (for example with **Try Another Setup…** and **Use This Setup**) and the recipe gets its new configuration's ID.

The CLI has the same steps: `distiller recipe inspect`, `recipe create`, `recipe programs`, `recipe set-launch`, `recipe edit`, `recipe reload` and `recipe run-installer`.

## Browsing community recipes

The **Community** tab lists the games in the [community catalogue](https://nullfx.github.io/distiller/games/). Search by title, publisher or description, filter by genre, graphics layer and score, and sort by title, score or most recently reported, as on the website. Click one to see its page before installing: screenshots from contributors' test runs (up to nine from all its recipes, each labelled with the setup it was captured with), the game's details and links, and each recipe with its score (0–100) and players' stars for Macs like yours, its settings, the recipe file and the reports behind its score. **Install…** confirms what will be installed and from where.

## Submitting recipes

Shared recipes must install the game from its publisher's official installer. Before submitting, run the **community check**: in a fresh bottle Distiller downloads that installer, applies your recipe's settings and starts the installer. A floating panel follows the test bottle from then on. It works the same whether the installer finishes or starts a launcher or the game itself: choose the game's program from what's running (or start an installed one), capture a few screenshots (with the panel, ⌃⌥⌘S from inside the game, the panel's Capture in 5 s, or `distiller capture` in Terminal for games that keep ⌃⌥⌘S for themselves; the panel also captures automatically, used only if you capture none, and for full-screen play on one display it shrinks to a small overlay with a capture button that you can drag anywhere; later, **Play and Capture…** in the Submit window starts the game, or attaches to it when it's running, for more) and confirm it reached its login screen or menu.

**Games a launcher installs.** A Steam or Battle.net game is shared as a recipe that names its launcher's setup (its bottle stage), submitted with that stage in the same pull request when the repository doesn't have it yet. Distiller keeps an **install log** for every bottle: what it installed from a recipe, what the launcher installed, and any program run in the bottle by hand. When the log shows that Distiller set the launcher up from its installer, the launcher installed the game, nothing else ran in that bottle, and you've played the game, the check passes from the log (**Use Install Log**) and there's nothing to set up again. Otherwise (a Steam folder copied from a Windows PC, programs run in the bottle by hand), **Run Community Check…** sets the launcher up in a new bottle from its installer alone: you sign in there, it installs the game, and you start it and capture as usual.

**Submit to Community…** (in the workshop or a game's context menu) opens a window with a checklist of the steps (details, installer, community check, pictures, report, then review and submit), each marked done, needed or out of date; Submit is enabled once nothing is needed. It sends the checked recipe to [distiller-recipes](https://github.com/nullfx/distiller-recipes) as a pull request: you sign in to GitHub with a one-time code (the toolbar's GitHub button, or Settings), the app forks the repository to your account (maintainers get a branch in the repository itself), commits the recipe, the game's catalogue entry if it's new, your chosen screenshots and the game's icon, and optionally a report from your Mac, and opens the pull request. Where it goes depends on what's published: a setup nobody has shared yet is a new configuration of the game; the same configuration with other settings (launch options, environment, registry) is added beside it as a **variant** (`…-2`, `…-3`), never replacing anyone's; your own published variant is revised; and settings that are already published exactly aren't sent again (report on that recipe instead). The window says which before you submit. A maintainer reviews it; once merged it appears in the catalogue and the app's Community tab. Submitting again while the pull request is open updates it. Browsing and installing community recipes don't need an account.

**Reports and scores.** A report is your rating (0 to 5 stars: how it was to play), whether the game crashed, your Mac, and, if you recorded a session of two minutes or more with **Record Performance…**, its measured frame rates. **Report How It Ran…** (right-click a game) files it on GitHub with your sign-in, or opens a pre-filled form if you're not signed in (not measured). A report is about the published recipe your game runs, and which version of it, so if your setup isn't published as it is (it's new, or you changed it) Distiller asks you to submit it instead, with the report. The Wine build and graphics layer in a report are the ones the recorded session ran with. Each report is scored 0 to 100: performance 60 (average frame rate and 1% lows), smoothness 20 (frames at 30 FPS or faster), stability 10 (no crash) and your rating 10; a report that wasn't measured (games drawing with OpenGL can't be measured yet) scores from stability and rating. A recipe's score is the average of its reports', weighted towards Macs like yours, and shows from the first report. Recipes are listed by score and by how many people reported them (many good reports outrank one perfect one), with those built for your kind of Mac first. After a game's first session, Distiller asks once whether to share it (submit your recipe, or report how it ran); Settings ▸ Games turns the question off.

**Reviewing (collaborators on the community repository).** When you're signed in to GitHub as a collaborator on the recipes repository, the Community tab has **Review Pull Requests**: open pull requests that add Wine versions, sources or recipes (including the ones the repository's update workflow opens for new versions). Choose one to see what it changes, with anything unusual pointed out (a new publisher, a different download, a changed checksum). **Check** downloads a new version, matches its checksum, checks its libraries and, for Wine, makes a bottle with it; **Install for Testing…** installs a recipe from the pull request and **Play** starts it. All of this happens apart from your own games and is removed with **Done Reviewing**. Then **Approve** or **Request Changes** posts your review on GitHub, with what you tested; merging stays on GitHub. From a terminal: `distiller review list|show|test|install|launch|approve|request-changes|done`.

From a terminal: `distiller github login`, `distiller recipe community-check <game-id>`, then `distiller recipe submit <game-id> --stars 4 --confirm` (with a report: your rating, and the latest recorded session if there is one). Report how a game ran with `distiller community report <game-id> --stars 4` (signed in; measured when you recorded a session) or `distiller community report-link` (a pre-filled form, not measured). A fork of Distiller that uses its own catalogue sets `CommunityRepository.default` in `Sources/DistillerCommunity/CommunityClient.swift` (its repository and the client ID of a GitHub OAuth app with Device Flow enabled).

## Logs

Every launch writes a log to `~/Library/Application Support/Distiller/Logs`, which **Show Log** opens and the AI assistant reads. A log keeps its first 20 MB and last 4 MB however much a game prints. Distiller removes logs older than 14 days, then the oldest beyond 1 GB, when it starts and once a day; change both in **Settings ▸ Storage ▸ Logs**, or with `distiller logs set --keep-days 7 --limit-mb 500` (`distiller logs` shows the usage, `distiller logs clean` cleans up now).

## Troubleshooting with an AI assistant

Distiller includes an MCP server (`distiller mcp`) with read-only tools that let an AI assistant read a game's setup, launch logs, crash dumps and program details, and suggest recipe settings while you build a recipe. It's **off until you turn it on** in the **AI Assistant** tab of Settings (or `distiller assistant on`). Distiller doesn't change other apps' settings: you add its command (`/Applications/Distiller.app/Contents/Helpers/distiller mcp`) to your AI app's MCP servers, and the app starts the server when it needs it. Turning the assistant on opens the **Connect an AI Assistant** window, with the steps and copyable settings for Claude Desktop, Claude Code, ChatGPT, LM Studio, Ollama and other MCP clients; `distiller assistant setup [client]` prints the same in a terminal. Online assistants send what the tools return to their service; models in LM Studio or Ollama keep it on your Mac. The [docs](https://nullfx.github.io/distiller/docs/#assistant) walk through building a recipe from scratch with it.

## Quick Start: run Notepad

An easy quick start test is to run a Windows program from the CLI.

1. **Get a Wine build.** `swift run distiller setup install wine winetricks` downloads one. To use a build you downloaded yourself, import its folder or archive (an app bundle such as `Wine Staging.app` works; Distiller finds the `bin/wine` inside):

   ```sh
   swift run distiller components import "/path/to/wine" --kind wine --id winehq --family winehq --version 11.0
   ```

2. **Create a bottle and run Notepad.** The first bottle per Wine build takes a minute while Wine builds a template prefix; later bottles are APFS clones and take seconds.

   ```sh
   swift run distiller bottles create "Test"
   swift run distiller bottles                    # copy the bottle ID
   swift run distiller run <bottle-id> notepad
   ```

3. **Optional: D3DMetal.** Download the Game Porting Toolkit from developer.apple.com, then:

   ```sh
   swift run distiller components import-gptk ~/Downloads/<GPTK disk image>.dmg
   ```

4. **Optional: winetricks.** Download the `winetricks` script and import its folder with `--kind winetricks --arch universal`.

## Layout

| Path | Contents |
| --- | --- |
| `Sources/DistillerCore` | Engine: hardware probe, components, recipes, bottles, Wine process handling. No UI. |
| `Sources/DistillerCommunity` | Reads the community index, game detail files and recipes; builds report links. |
| `Sources/distiller-cli` | The `distiller` command. Everything the app does, from a terminal. |
| `Sources/DistillerApp` | SwiftUI app. |
| `Tests/DistillerCoreTests` | Unit tests. Fixtures come from the distiller-recipes repository. |
| `site/` | The website (GitHub Pages): plain HTML, CSS and JavaScript that read the published catalogue. `node --test site/tests/*.test.mjs` tests its data code. |
| `Scripts/bundle-app.sh` | Wraps the build into a signed `dist/Distiller.app` (your Apple Development identity, or `DISTILLER_SIGN_IDENTITY`). |

The companion repository [distiller-recipes](https://github.com/nullfx/distiller-recipes) holds the recipe, game and report schemas, the community's recipes, reports and pictures, and the scripts and GitHub workflows that validate them and publish the catalogue.

## Working in VS Code

Open this folder in VS Code and install the recommended Swift extension (`swiftlang.swift-vscode`). It builds, tests and debugs SwiftPM packages using the toolchain from your Xcode install.

## Releases

Signed, notarized disk images are published on the [Releases](https://github.com/nullfx/distiller/releases) page by GitHub Actions. Versions are major.minor.revision: `VERSION` holds the major and minor, and each release (run by hand from Actions ▸ Release, then approved) takes the next revision. Each release has `Distiller-<version>.dmg` and the same image as `Distiller.dmg`, so [github.com/nullfx/distiller/releases/latest/download/Distiller.dmg](https://github.com/nullfx/distiller/releases/latest/download/Distiller.dmg) always downloads the newest release. [RELEASING.md](RELEASING.md) explains how releases are signed and how to set up the signing secrets in a fork.

## Contributing

Changes arrive as pull requests; `main` is protected, a maintainer reviews every pull request, and the test workflow must pass. Start with [CONTRIBUTING.md](CONTRIBUTING.md); everyone follows the [Code of Conduct](CODE_OF_CONDUCT.md), and security problems are reported privately as described in [SECURITY.md](SECURITY.md). [AGENTS.md](AGENTS.md) explains the architecture and the rules every change follows (licensing, the recipe security model, what may be shared); it's written for AI coding agents and people alike (`CLAUDE.md` simply imports it).

## License

MIT. Distiller is a clean-room implementation: other game launchers, including GPL-licensed ones, informed its design, but no code was copied from them. Wine and the graphics layers are downloaded as separate components under their own licences. D3DMetal is never bundled; players import it from their own Game Porting Toolkit download.
