# Greptile HUD

A hold-to-peek macOS control center for all your open PRs' Greptile reviews.

The repo also contains `backend/`: a Go + Postgres service ("vibecoders") that
tracks a devtime leaderboard for the crew, deployed on Render. See
`backend/README.md` for setup and API docs.

## Landing page and hosting

- `backend/site/` — the landing page (the funny one), embedded into the Go
  binary and served at `/` alongside the API. Its download buttons always
  point at the latest GitHub Release via
  `releases/latest/download/GreptileHUD.zip` and
  `releases/latest/download/GreptileHUD.dmg`.
- `goathud.com` is a CNAME to `greptile-hud.onrender.com`; add the domain in
  Render's Custom Domains settings and the TLS cert is issued automatically.
- `render.yaml` — a Render Blueprint that deploys the whole stack in one
  "connect repo" step: the Go backend (API + landing page) and Postgres.
  See `backend/README.md` for setup and API docs; the service requires only its
  database connection and uses self-chosen usernames.

**Hold Right Shift** → a translucent overlay appears showing every open PR you
authored, with its latest Greptile **Confidence Score**, whether it's **currently
re-reviewing** (👀), and **how long** it's been reviewing. Release Right Shift to
hide — *unless* you keep holding: **hold for 1.2 seconds and the HUD latches
open** and stays up after you let go. A ring around the pin icon in the header
fills as you hold, then stays lit while latched. Unlatching is a single click on
that pin (or Esc, or the ✕) — no holding required. Click a row to open the PR; click the ↻ button to trigger a fresh review
(posts `@greptile`); click **Merge** on a perfect-score PR to squash-merge it.

The HUD wears **Tokyo Night**, with a live clock in the header and the session
uptime along the bottom.

**Move it and size it.** Drag the HUD by any empty part of its background to
reposition it, and drag the ⤡ grip in the bottom-right corner (or any window
edge) to resize. It reopens exactly where and how you left it; menu-bar ▸ **Reset
Position & Size** puts it back to centred and default-sized. Width has a floor at
the default — the header and tab bar can't compress further without clipping —
but it grows freely, and height shrinks too.

Slow fetches show their work: first load draws shimmering placeholder cards in
the shape of the real rows, the Actions column runs a sweep line under its header
while re-fetching, and anything you click that needs data (refresh, merge, the
Mine/Everyone switch) shows a spinner in place.

No tokens to paste — it uses your existing `gh` CLI auth.

## What each card shows

Open PRs are grouped by repository: each repo gets a small header (name, owner,
PR count), and the repo with the most recent activity comes first. Click a
repo header to fold it; folded repos stay folded across launches. Stale PRs
(no activity in 14 days) stay folded under **Stale**, grouped the same way.

| Element | Meaning |
|---|---|
| Big number badge | Latest `Confidence Score: N/M` (green ≥80%, yellow ≥60%, orange ≥40%, red below). `—` = no review yet, spinner = first review running |
| `#123` (repo in the section header) | The PR, click anywhere on the row to open it in your browser |
| `· N reviews` | How many times Greptile has reviewed (from its summary footer) |
| Blue **reviewing · 2m 13s** + spinner | A 👀 reaction is live on a comment — Greptile is re-reviewing right now; timer counts from when the 👀 appeared |
| ↻ button | Posts an `@greptile` comment to re-trigger a review |
| Green **Merge** button | Only on a **perfect score** (e.g. 5/5) that GitHub will actually accept. Click once to arm, once more to confirm — it squash-merges the PR |
| Orange pill (`conflicts`, `blocked`, `draft`) | Why GitHub won't merge this one right now |

PRs that are actively re-reviewing sort to the top.

> **Latest review, not duplicate reviews.** Re-tagging `@greptile` sometimes makes
> it post a *second* review comment instead of editing the first, leaving two
> Greptile comments on the PR. The HUD reads the score/review-count from whichever
> Greptile comment was **edited (`updated_at`) most recently** — Greptile revises its
> review in place — so you always see the current one, not whichever was posted last.

## Your Actions column (GitHub Actions / CI)

When you have CI runs you kicked off — a **merge**, push, PR, or manual dispatch — a
**Your Actions** column appears on the right listing them:

| Element | Meaning |
|---|---|
| Workflow name + commit/PR title | The run; click to open it on GitHub |
| Blue **running** + spinner + timer | In-flight — the timer counts up from when the run started |
| Cyan **↳ step · 8/14** + bar | Which step it's on right now, and how far through the job |
| Red **⊘ step · 5/7** | For a failed run, the step it died on |
| **@login** chip | Who owns the run — blue for yours, yellow for other people's. Always shown in **Everyone** mode, and on other people's runs in either mode |
| **› 3** badge | Repeat runs of the same workflow file, stacked into one row — click to list them |
| `deploy.yml` | The workflow's YAML file, next to the run state |
| Green **success** / red **failure** + duration | Finished — shows how long it took (kept ~30 min) |
| Tooltip | `job — step` on the step line, `file · branch · event` on the row |
| Search box | Filters by workflow/run name, job or step, YAML file, title, branch, repo, or actor. Every word must match |
| **⇅** menu | Sort by **Status** (default), **Newest first**, **Oldest first**, or **Workflow name**. Sticks across launches |

**Mine / Everyone toggle.** By default the column shows only runs you set off.
Flip it to **Everyone** to watch the whole queue — useful when your deploy is
stuck behind someone else's. The toggle then reads **Queue · N** with the number
of other people's runs currently in flight, and their rows carry an `@login`
chip. Your own runs still sort first. The choice sticks across launches.

Step detail costs one extra API call per run, so it's only fetched for runs that
are in flight or failed (capped at 10 per refresh, in-flight first).

**Stacked duplicates.** Busy repos fire the same workflow over and over, one per
push. Runs are matched by their **workflow YAML file** (e.g. `deploy.yml`), not
their display name, so a workflow whose `run-name` changes every time (say
`deploy:production:<sha>`) still counts as one workflow. Repeat runs of the same
file *in the same state* collapse into a single row showing the **oldest** of the
bunch — the one furthest along and nearest the front of the queue — badged `› 3`.
When the stacked runs have different names, the row is titled by the YAML file.
Click the badge to list every run in the stack, and click one to open it.
Failures never merge into the running pile, so a red run can't hide inside a blue
one. With the default **Status** sort, rows go in flight first, then failures,
then successes; yours ahead of other people's within each.

**While the HUD is open** it polls every 20 seconds instead of once every 5
minutes, so run state and steps stay live. Only the Actions column re-fetches on
that cadence — the much more expensive PR sweep still re-runs only once its data
has gone stale (about every 45 seconds), and hidden sweeps slow back to every 5
minutes, which keeps the whole thing well inside GitHub's rate limit.

Running actions sort to the top. Cron/`schedule` and other non-you triggers are
filtered out, so it's only the work you set off.

**Which repos it watches:** every repo with an open PR of yours, *plus* the repos
you recently merged into — the CI from a merge is the run you most want to watch,
and by then the PR that named the repo is closed. If you have neither (you pushed
straight to a branch), it falls back to the repos in your recent push events. The
list is capped at 8 repos per refresh.

## Statuses

The **Crew** tab includes your activity stopwatch alongside the crew. Pick a
preset to start immediately: 🏋️ Workout, 🍽️ Meal, ☕️ Coffee, 🎯 Focus, 🚶 Walk,
or 🚽 Toilet. Click the active preset again to stop and save it; choosing another
saves the current activity and starts the new one. Activities start with fixed
labels and no custom emoji entry, but you can rename any activity's label
inline (pencil icon on the running card or a history row) afterwards.

**Auto-stop rules** keep accidentally-left timers from running forever:
- **Focus** stops on its own once you're idle (no keyboard/mouse input) past
  the presence window, so a walk-away doesn't keep accruing focus time.
- Any activity (Focus, Coffee, etc.) auto-stops after **8 hours** and must be
  restarted explicitly.

Timers run until stopped, survive relaunches, and appear in the HUD footer and
menu bar, where the eyes change to the active emoji.

**Stop** records the exact start time, end time, and elapsed duration in
the collapsible **History** row inside Crew. The menu-bar menu also shows the
running status and can stop it without opening the HUD. Statuses are never sent
to GitHub. If you have joined Vibecoders, the active emoji, activity label, and
start time are shared with the Crew tab until you stop it—even after you leave the
five-minute Online list. Completed statuses (emoji, label, start and end time) are
also stored on the Vibecoders server, so your history follows you to another Mac
and your profile can show time per activity and recent statuses. Without a Crew
username, the entire feature stays local.

## Requirements

- `gh` CLI, logged in (`gh auth status` should show ✓) — already set up on this machine
- macOS 13+

## Build

```bash
./build.sh
open GreptileHUD.app
```

`build.sh` produces two artifacts:

- `GreptileHUD.app` — the app bundle (run with `open GreptileHUD.app`).
- `GreptileHUD.dmg` — a real drag-to-Applications installer disk image for
  first-time installs: double-click it, then drag **Greptile HUD** into
  **Applications**.

The bundle ships a Tokyo-night app icon (`Resources/GreptileHUD.icns`,
generated from `Resources/icon.svg` via `scripts/make-icon.sh`), a classic
`Contents/PkgInfo` marker, and is ad-hoc signed like every build. The built-in
updater consumes each release's `GreptileHUD.zip` (the same bundle,
compressed) so it can verify and hot-swap on every update.

## Vibecoders (the social layer)

The **Crew tab** in the HUD overlay (and a section in the menu-bar menu) is the
vibecoders integration with the `backend/` service:

- **Pick a username** — no GitHub sign-in, no OAuth, no tokens. You choose the
  name shown on the leaderboard and we take your word for it (there's no
  authentication or code tracking at all; identity lives only in
  UserDefaults, cleared by "Forget username").
- **Online now** — avatars for who's been active in the last 5 minutes, with
  today's devtime and their running status emoji. Click one for their profile.
- **Crew statuses** — activity cards with preset accents, elapsed timers, and
  separate Online/Away indicators remain visible even while someone is away from
  their keyboard.
- **Shout-out banners** — wish someone happy birthday (or congrats, welcome,
  thanks, "shipped it") from Crew ▸ Shout-outs: pick a preset, optionally type
  or click a recipient, tweak the text, **Post**. The banner rides across the
  top of every crew member's HUD for 24 hours. Banners addressed to you come
  first with a **For you** badge. ✕ hides one on your Mac; the author or the
  recipient can right-click ▸ **Remove for Everyone**. Each person can have up
  to 3 live banners.
- **Profile photos** — click your avatar in Crew ▸ Devtime to pick a photo
  (right-click to remove). It's cropped to a square and shrunk to 256 px on
  your Mac before upload, then shown everywhere your initials used to be.
- **Where the time goes** — app & site time for the whole crew, by category and
  by app, for the selected period; each profile has its own breakdown, a
  devtime-by-day chart (Week / Month), and time per activity. See *App & site
  tracking* below for exactly what's collected.
- **Leaderboard and profiles** — one Today / Week / Month control drives your
  stats row and the leaderboard (your row is highlighted; people with no devtime
  in the period are hidden). Activity comes with visible
  Central Time date ranges, rankings, sprint maps, exact sprint rows, join dates, and
  last-online times. Hovering a sprint-map block shows its active duration and
  every overlapping sprint's exact boundaries. Data refreshes every 5 minutes,
  and as soon as the HUD opens.
- **Devtime tracking** — while Cursor, VS Code, iTerm2, Terminal, Ghostty, etc.
  are running, the app sends a heartbeat every 60s so the backend accrues
  devtime (this replaces the standalone `backend/client/devtime.sh` agent if
  you run the HUD app). The heartbeat sends only your username, the app name,
  and a timestamp — no code, no keystrokes, no repo data. If you explicitly start
  a status, its emoji, activity label, and start time are also shared until you stop it.
- **Standalone agent (no HUD app)** — the same beats come from
  `backend/client/devtime.sh`, for anyone running the tracker without the app.
  Configure it with `VC_API_URL` (e.g.
  `https://greptile-hud.onrender.com`), `VC_USER` (a self-chosen
  username), and optionally `VC_INTERVAL` (seconds between checks, default
  60), `VC_APPS` (comma-separated process names to watch, with sensible dev-app
  defaults), and `VC_IDLE_CUTOFF` (stop beating after this many idle seconds,
  default 900, macOS only). A launchd agent example ships alongside it in
  `backend/client/launchd-example.plist`.

### App & site tracking

While you've joined Crew and **Share my app & site time** is on (Crew ▸ Where
the time goes), the app checks every 5 seconds which app is in front — and, for
Safari and Chromium browsers (Chrome, Arc, Brave, Edge, Dia, …), the active
tab's address. That's matched **on your Mac** against a fixed list of about
120 major apps and sites (`UsageCatalog` in `Sources/Usage.swift`: editors and
terminals, GitHub, AWS, Claude/ChatGPT, Slack, X, YouTube, Netflix, Spotify,
crew sites like kairos.trade, …). Anything not on the list is counted as
**Other**. Only the list key and seconds are uploaded, about once a minute —
never app names, window titles, URLs, or hosts. Nothing is counted while
you've been idle for 2 minutes.

The first time it reads a browser tab, macOS asks to let Greptile HUD control
that browser. Saying no just files that browser's time under Other. Turn the
switch off to stop tracking entirely.

Menu-bar: Vibecoders ▸ Join the devtime leaderboard, Online now, Leaderboard,
Refresh, Change username, Forget username.

## Screenshot Shelf (opt-in)

A replacement for macOS's floating screenshot thumbnail, aimed at multi-monitor
setups. Turn it on from the menu-bar icon ▸ **Screenshot Shelf ▸ Copy
Screenshots & Keep Them in the Corner**. From then on, every screenshot
(⌘⇧3, ⌘⇧4, ⌘⇧5):

- is **copied to the clipboard** right away, both as an image (for chats and
  docs) and as the file (for Finder, Terminal, uploads). It's still saved to
  your screenshot folder as usual;
- shows a thumbnail in the bottom-right corner of **the display it was taken
  on**, not your main display. New shots stack above older ones;
- **stays put** for 15 s, 30 s, 1 min (default), 5 min, or until you dismiss
  it (**Screenshot Shelf ▸ Keep on Screen**). Hovering pauses the countdown;
- **⌘V pastes the newest screenshot; ⌘⇧V pastes all of them.** Take a few
  screenshots, then press ⌘⇧V and every screenshot still on the shelf is
  pasted at once (oldest first) into Slack, Messages, Finder and the like.
  Afterwards the clipboard goes back to just the newest one. ⌘⇧V only
  belongs to the shelf while it holds two or more screenshots; the rest of the
  time it's the app's usual "Paste and Match Style". Pasting for you uses the
  Accessibility access the app already has; without it, ⌘⇧V puts the batch on
  the clipboard and you press ⌘V yourself;
- can be **dragged** onto any app or display (it drops a copy, so the original
  stays where it was saved), **clicked** to open it, or copied again, shown in
  Finder, moved to the Trash, or dismissed with the buttons under it.

While it's on, the shelf switches off macOS's own floating thumbnail (⌘⇧5 ▸
Options ▸ Show Floating Thumbnail). Otherwise macOS holds the file back until
its thumbnail goes away and you'd get two thumbnails in a row. Turning the
shelf off puts that setting back the way it was. The shelf follows the
**Save to** folder you pick in ⌘⇧5 ▸ Options. If that's your Desktop,
Documents, or Downloads, macOS asks once to let Greptile HUD read it.
Screenshots never leave your Mac. Screenshots taken straight to the clipboard
(⌃⌘⇧3/4) aren't saved as files, so the shelf doesn't see them.

## Dock & Window Switcher — Hatch (opt-in)

Greptile HUD bundles Hatch, a local,
open-source take on DockDoor + DockDoor Pro. It is **off by default**; turn it
on from the menu-bar icon ▸ **Dock & Window Switcher ▸ Enable Hatch**. The
first time, a setup window asks for Accessibility and Screen Recording (window
thumbnails need it; Greptile HUD may need a relaunch after granting it).

- **Dock previews** — hover a Dock icon to see that app's windows, including
  minimized ones and windows on other Spaces; click to focus, close/minimize/
  tile from the preview. Folder Pop and music controls in the Dock too.
- **⌥⇥ window switcher** — every window with live thumbnails; type to search,
  ⌘W/⌘M/⌘Q/⌘H on the selection. While the macOS ⌘⇥ switcher is open, ⌘↓ or
  ⌘` lists the highlighted app's windows to pick one.
- **Window gestures & snapping** — snap halves/quarters/full from shortcuts or
  title-bar gestures; Dock-icon swipes to minimize/restore.
- **Hatch Dock** (separate opt-in, **Replace the macOS Dock**) — a Dock per
  display with app groups, folders, a file tray, profiles and 40+ widgets
  (clocks, calendar, weather, system stats, Pomodoro, clipboard…). Turning it
  off or quitting restores your macOS Dock exactly as it was.

Shortcuts Hatch takes while it's on: ⌥⇥ / ⌥⇧⇥, and — only while the macOS ⌘⇥
switcher is open — ⌘↓ / ⌘` to step through the highlighted app's windows and
⌘↑ / ⌘⇧↓ / ⌘⇧` to step back; swiping on a Dock icon minimizes (down) or restores (up)
its windows. Everything else is off until you turn it on, including ⌥` for
the current app's windows, snapping shortcuts, ⌘-right-click to quit from the
Dock and scrolling on Dock icons. If Greptile HUD is ever force-quit while the
Hatch Dock hides the macOS one, a small watcher restores it; by hand it's
`defaults write com.apple.dock autohide -bool false; defaults delete com.apple.dock autohide-delay; killall Dock`.

Everything is configured in **Hatch Settings…**. All of it runs on your Mac and
nothing it sees reaches your Crew. Three options go online, each off until you
turn it on: the weather widgets (your location or city to Open-Meteo), synced
lyrics (the playing track's title and artist to LRCLIB), and online Spotify
artwork (loaded from Spotify's own image server). Calendar, Reminders and
microphone are asked for only when you add a widget that needs them. Settings
live in `~/Library/Application Support/GreptileHUD/Hatch`. Window thumbnails
use ScreenCaptureKit on macOS 14 and later, and the older window-snapshot API on 13.

## Updates and releases

Greptile HUD checks GitHub Releases shortly after launch and every six hours
while it remains open. You can also use the menu-bar icon ▸ **Check for
Updates…**. Because updates are published to GitHub Releases, checking,
downloading, and installing needs no app server.

When an update is available the prompt shows the version range you're moving
between and the release's "What's new" notes as short bullets. **Later** keeps
background checks from asking again for a day, and **Skip This Version** stops
them asking about that release at all. Either way the update stays one click
away: the menu shows **Install Update x.y.z…** and the HUD footer shows an
**Update x.y.z** pill. While it downloads, the pill and menu show progress.
Choose **Install Update** and the
app downloads the release from GitHub (retrying transient failures with a
short backoff), verifies its SHA-256 checksum plus the bundle's identity,
version, and code signature, replaces itself safely, and relaunches. After the
swap it confirms the new build actually comes up — if it doesn't, it rolls
back to the previous version and relaunches that instead, so a bad release
can't leave you without a HUD. There is no zip extraction or manual app
swapping. If the app can't replace itself — it's running straight from the disk
image or a quarantined download, or its folder isn't writable — it says so
before downloading and offers the release page instead.

> Versions before 1.1.33 had a bug that made every update check report "up to
> date". If you're on one of those, install the latest DMG once by hand; from
> then on updates arrive in-app.

First-time installs don't rely on the updater: each release also publishes
`GreptileHUD.dmg`, a drag-to-Applications installer disk image. Download it
from the release (or the landing page), double-click, and drag **Greptile HUD**
into **Applications**. Existing installs just keep auto-updating.

Pull requests and non-main branches are compiled by `.github/workflows/ci.yml`.
When an app change reaches `main`, `.github/workflows/release.yml` automatically:

- chooses the next patch version after the latest GitHub Release;
- builds and validates the universal Intel/Apple Silicon app and its DMG;
- preserves `GreptileHUD.zip`, `GreptileHUD.dmg`, and their checksums as a
  30-day workflow artifact;
- creates the version tag and GitHub Release when release write access is
  available.

The workflow uses its repository token by default. If repository policy blocks
release publishing, configure a write-capable `RELEASE_TOKEN` secret. A denied
publish is reported as a workflow warning rather than discarding an otherwise
verified build; the automatic updater only sees builds that were successfully
published as releases.

Routine releases need no manual tagging. For an intentional major/minor release,
update both version values in `Info.plist` before merging; CI continues patch
versions within that release line automatically.

## First run — grant Accessibility (one time)

Detecting a global key-hold requires Accessibility access. On first launch the
app asks for it:

1. **System Settings ▸ Privacy & Security ▸ Accessibility**
2. Enable **GreptileHUD**
3. Quit and relaunch the app (menu-bar eyes icon ▸ Quit, then `open GreptileHUD.app`)

That's the only setup. After that, just hold Right Shift anywhere.

## Menu-bar icon (the 👀)

- **Show HUD (pinned)** — keep the overlay open so you can click around without
  holding Shift (Esc or the ✕ closes it)
- **Refresh now** — force a resync (it also auto-refreshes every 5 minutes and on every peek)
- **Check for Updates…** — check immediately; background checks also run every six hours.
  When an update is waiting this reads **Install Update x.y.z…** (or shows download progress)
- **Screenshot Shelf** — opt-in clipboard-and-corner screenshot thumbnails, and
  how long they stay on screen (see [Screenshot Shelf](#screenshot-shelf-opt-in))
- **Dock & Window Switcher** — opt-in Hatch: Dock previews, the ⌥⇥ switcher,
  and an optional Dock replacement (see [Hatch](#dock--window-switcher--hatch-opt-in))
- **About Greptile HUD…** — current version, a link to the repo, and signing status
- **Quit**

## How it works

Everything comes from the GitHub API via `gh`:

- `gh search prs --author=@me --state=open` → your open PRs
- per PR, the issue comments from `greptile-apps[bot]` are parsed for
  `Confidence Score: N/M` and the `Reviews (N)` footer
- any comment carrying a 👀 reaction marks the PR as "reviewing"; the reaction's
  timestamp drives the live clock
- one GraphQL call per PR fetches the head-commit time, the Greptile check-run
  state, and the merge metadata (base/head branch, `mergeable`,
  `mergeStateStatus`, changed files) behind the merge button and the
  `head → base` branch line on each card
- the ↻ button posts `@greptile` as an issue comment
- the merge button calls `PUT /repos/<repo>/pulls/<n>/merge` (squash)
- merge trains built by older versions are still remembered in `UserDefaults`
  (`hud.trains.active`) and reconciled on refresh via `GET /repos/<repo>/pulls/<n>`,
  so their source PRs and scratch branch get cleaned up when they land
- `repos/<repo>/actions/runs?actor=<you>` per open-PR repo → your CI runs for the
  **Your Actions** column (filtered to merge/push/PR/dispatch events)

## Tuning

- **Hotkey**: Right Shift is keyCode `60` in `Sources/main.swift` → `handleFlags`.
  Left Shift is `56`, Right Option is `61`, etc.
- **Hold-to-latch delay**: `HUDState.latchDelay` (1.2s) in `Sources/HUDView.swift`.
- **Actions step detail**: `GH.jobsJQ` / `fetchRunProgress` in `Sources/GitHub.swift`.
- **Refresh interval**: 5-minute background timer in `applicationDidFinishLaunching`;
  20s while the overlay is open (`startLiveRefresh` → `PRStore.refreshLive`).
- **Score regex / parsing**: `commentsJQ` in `Sources/GitHub.swift`.
- **Colors**: the whole palette lives in `Sources/Theme.swift` (`Tokyo`), so a
  re-tint is a one-file change.
- **Merge method**: `GH.mergePR` squash-merges; change `merge_method` there for
  merge commits or rebases.
- **Stack detection**: `PRStore.detectedStacks` — drives the "stacked on #N"
  base chip on PR cards.
