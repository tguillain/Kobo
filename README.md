<p align="center">
  <img src=".github/readme/icon.png" width="128" alt="Kōbō icon">
</p>

<h1 align="center">Kōbō</h1>

<p align="center">
  <strong>A workshop for your projects and their Claude Code sessions.</strong><br>
  Every project on one canvas, every session in its own window, and workflows that run them for you.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-27%2B-black?logo=apple" alt="macOS 27 or later">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/SwiftUI-native-0A84FF" alt="Native SwiftUI">
</p>

<p align="center">
  <img src=".github/readme/toile.png" width="760" alt="The canvas: four projects with their sessions and idea notes hanging under each icon">
</p>

When you work on several small projects with Claude Code, the sessions pile up in terminals and you lose track of which one waits for you. Kōbō lays them out on a canvas, grouped by project. Each project has its colour and its companion, whose posture tells the state: standing on the edge of the card when Claude waits for you, half hidden behind it while Claude works, lying down when the session sleeps. You can answer Claude's question right on the card.

> Kōbō's interface is in French. The pictures here are taken on demo projects.

## What it does

### Talk to Claude in a real window

Open a session and you get a conversation, not a terminal: Claude's answers, the tools it used on one quiet line you can unfold, and the box it leaves at the end of a turn with the replies you're likely to send. Permission requests show up in the window, so you can allow or deny without hunting for the right terminal. Kōbō drives `claude` itself, so you can start new sessions from the canvas too. Several sessions of the same repository each get their own git worktree, and Kōbō helps you merge and clean them up afterwards.

<p align="center">
  <img src=".github/readme/session.png" width="640" alt="A session window: the request, the tools Claude used, its answer and the next-step box with two replies">
</p>

A preview panel beside the conversation shows the files the session changed, their earlier versions, and the HTML mockups it produced.

### Remember where each project stands

Click a project's icon for its page: its `CLAUDE.md` rules, its sessions, and a journal of what each one did. Apple's on-device model sums the journal up in two sentences, and the journal is passed to every new session so Claude picks up where the last one stopped. Nothing of it goes into your repository.

<p align="center">
  <img src=".github/readme/journal.png" width="760" alt="A project page on its Journal tab: a two-sentence summary by the local AI, then each session with its last answer and the files it touched">
</p>

### Keep ideas next to the work

Jot an idea on a sticky note, drop it on a project, and launch it as a session when you're ready. The local AI can turn a rough note into a clear request and sort a pile of loose ideas into themes. **⌘K** asks the local AI anything about your projects: "where was I on Atlas?"

### Let a workflow run it

Draw a project's workflow once, from blocks: a Claude step, a local AI step, a check, your approval, an action like `git merge`. Kōbō runs it in a fresh worktree, retries a failed check as many times as you allow, and waits for you at each approval. A workflow starts with a button, from an idea, every day at a set time, on each new commit, or when a session finishes. You can also describe a change in plain words and the local AI proposes it on the graph for you to accept.

<p align="center">
  <img src=".github/readme/workflow.png" width="760" alt="The workflow editor: eight blocks from an idea to the merge, with a dashed retry arrow from the tests back to the coding step">
</p>

### Tidy up

Rename a session, archive the ones you're done with, or put away every sleeping session of a project at once. An archived session comes back by itself if it moves again.

### Works with Island

With [Island](https://github.com/tguillain/Island) running, Claude's permission requests and the progress of each workflow show up under the notch, and a click opens the right Kōbō window.

## Install

Download `Kobo-<version>.zip` from the [latest release](https://github.com/tguillain/Kobo/releases/latest), unzip it and move **Kōbō** to `/Applications`. Kōbō isn't notarized by Apple, so macOS blocks the first launch: open **System Settings › Privacy & Security** and choose **Open Anyway** next to the message about Kōbō.

Kōbō checks GitHub Releases for a newer version every six hours and tells you with a notification. Click it, or **Kōbō › Installer la mise à jour**: Kōbō downloads the new version, checks that it is signed like the running copy, and restarts into it.

## Requirements

- macOS 27 or later.
- [Claude Code](https://docs.claude.com/en/docs/claude-code) installed and signed in. Kōbō looks for `claude` in `~/.local/bin`, Homebrew, npm and your login shell's `PATH`.
- Apple Intelligence turned on for the summaries, idea requests and **⌘K**. Everything else works without it.

## Build and run

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
xcodegen generate
open Kobo.xcodeproj
```

To build a Release copy, install it in `/Applications` and open it:

```bash
scripts/install.sh
```

A copy installed this way follows `main` of this checkout instead of the releases: **Installer la mise à jour** pulls `main` and runs the script again. The script signs with a local certificate called "Island Local Signing" when your keychain has one, so macOS keeps Kōbō's permissions from one install to the next; [Island's](https://github.com/tguillain/Island) `scripts/create-signing-identity.sh` creates it.

## Test

```bash
for package in Permissions GitWorktrees SelfUpdate; do swift test --package-path "Packages/$package"; done
```

`Permissions` holds what a permission request shows and when it can be answered, `GitWorktrees` what can be merged or removed.

## Release

```bash
scripts/release.sh 0.2.0 --publish
```

The script builds and signs Kōbō with the local certificate, zips it, tags the commit and creates the GitHub release with the commit list as notes. Without `--publish` it only builds the zip in `build/release`. Every release must be signed with the same certificate, since a copy only installs an update signed like itself.

The README pictures come from demo projects: `scripts/readme-demo.py <folder>` builds them, and Kōbō reads that folder instead of your home when started with `KOBO_HOME=<folder>`. `scripts/demo/demo.sh` does all of it in a separate copy, KoboDemo, which never touches your sessions, the `kobo://` links or Claude:

```bash
scripts/demo/demo.sh build
scripts/demo/demo.sh capture toile .github/readme/toile.png
scripts/demo/demo.sh capture fiche .github/readme/journal.png 1280x820
KOBO_DEMO_DO="wait 1; click 890,28; wait 1" scripts/demo/demo.sh capture bilan .github/readme/session.png 920x780
scripts/demo/demo.sh capture workflow-editeur .github/readme/workflow.png 1290x886
scripts/demo/demo.sh clean
```

## Privacy

Kōbō reads Claude Code's session files in `~/.claude/projects` and keeps its own data (ideas, journal settings, workflow history) in `~/Library/Application Support/Kobo`. The summaries and idea requests run on Apple's on-device model. Kōbō itself only goes online to check GitHub Releases for updates; your sessions talk to Anthropic through Claude Code as usual. When Island is running, Kōbō posts workflow progress to it on `127.0.0.1`.
