# CLAUDE.md

Guidance for AI agents working in this repository.

## What this is

ClaudeMeter is a native macOS **menu-bar app** (Swift, SwiftPM — no Xcode project) that shows
Claude subscription usage (% remaining + reset countdown) by calling Anthropic's undocumented
usage endpoint, authenticated via the app's own OAuth login. See [README.md](README.md) for the
product overview and [docs/anthropic-endpoints.md](docs/anthropic-endpoints.md) for the API
reference.

## Architecture

Two SwiftPM targets, strict separation:

- **`ClaudeMeterCore`** — pure, no AppKit, fully unit-tested. Models (`UsageBucket`,
  `UsageSnapshot`, `AuthTokens`), parsing (`UsageResponseDecoder`, `ISODate`), crypto (`PKCE`),
  formatting. **Put logic here** so it can be tested without a GUI.
- **`ClaudeMeter`** — the AppKit + SwiftUI shell. Networking, Keychain, the status item, the
  popover, view-models (`UsageStore`, `AuthModel`). No business logic that could live in core.

Data flow: `AccountStore` (token in own Keychain item) → `UsageClient` (`GET /api/oauth/usage`)
→ `UsageResponseDecoder` → `UsageSnapshot` → `UsageStore` (`@Published`) → `MenuBarLabel`
(NSImage pill) + `MenuContentView` (dropdown). `UsageStore` polls every **5 min** (300 s), plus
a refresh on popover-open and on wake, all behind a **≥ 30 s** minimum fetch interval
(`PollGate`).

**Limit alerts are one pipeline for both tools:** `LimitEvents.detect` → `LimitAlertTracker.ingest`.
Claude's live readings reach it through `UsageStore.onLiveReading` (never the launch-time cache;
`isFirst` re-seeds the baseline silently, the old `hasLiveBaseline` rule), Codex's through
`SessionMonitor.onCodexLimits`. `ingest` returns the events, and `LimitEvents.isRunningLow`
decides the low-usage Shortcut (a session/weekly crossing ≥ 90%, once per reading). Extra-usage
alerts have their own callback (`onExtraUsageAlerts`).

**History files** (`history.json`, `codex-history.json`) share one recording rule,
`SampleHistory`: a changed figure is always recorded, an unchanged one at most every 5 min,
4000 samples kept. They are written **atomically** (`SampleHistoryFile.save` throws; the app
logs a failure in category `history`) — decoding is all-or-nothing, so a truncated write would
wipe the history. `UsageInsights` (burn, pace, sparkline trend, maxed-this-week) is computed
when a history changes and published by `UsageStore.insights` / `SessionMonitor.codexInsights`;
`UsageInsightsView` only reads it (the dropdown re-renders every second).

**Server numbers never reach `Int(_:)` unchecked:** `Int(_:)` traps on a finite out-of-range
`Double`, and a trap while decoding the cached body is a crash loop. `Money` range-checks and
uses `Int(exactly:)` (out of range = no reading); `UsageBucket` drops a reset outside
1970…2286 (it would trap the countdown).

### Which limit windows exist depends on the account

Anthropic removed the 5-hour window for **verified Ultra** accounts on 2026-10-30 (the renamed
Max 20x); Pro, Max and an unverified Ultra account keep it, and the API says so by reporting
`five_hour: null`. **Never branch on a plan name, and never assume a session window**:
`UsageSnapshot.limitWindows` is what the account has right now, and `LimitWindow.id` is the only
valid comparison key. The rollout flips accounts mid-run, so comparing "the primary figure" across
two readings turned a vanishing 80% session into a phantom drop to a 30% weekly reading.
Consequences: `UsageStats.refilledWindows` / `crossedWindows` compare each window with itself; a
window with no prior reading crossed nothing; `UsageSample` tracks the session window or, without
one, the weekly window, and `isSameWindow` keeps the two apart (weekly `resets_at` is matched with
an hour's tolerance, not `==`). Its stored fields may only gain optionals: `UsageHistory` decodes
all-or-nothing, so a new required field would silently wipe `history.json`.

### Live Sessions feature (local token usage per Claude Code session)

A second subsystem reads local Claude Code transcripts and shows per-session token usage:

- **Core** (`ClaudeMeterCore`, pure/TDD, **Swift 6 strict mode**): `TranscriptParser` (lenient
  JSONL → usage records; `<synthetic>` placeholder entries skipped), `SessionAccumulator`
  (incrementally foldable aggregate; headline total = input+output+cacheCreation, cache-reads
  tracked separately; **deduped by `message.id`, keeping the LARGEST reading per id** —
  Claude Code writes one JSONL entry per content block, each repeating the same id, so
  counting every entry inflates totals 2–4x; but the entries are NOT identical: the first
  carries the streaming-partial `output_tokens` (often `1`) and a later one the final count,
  so keeping the first entry undercounted output by ~50% on a real corpus (2026-09-03:
  17k of 57k ids differed, 15.8M vs 32.5M output tokens)), `RunningResolver` (which sessions are live — ranks by transcript file
  **mtime**, not the last assistant record), `SessionScanner` (actor orchestrating
  discover→parse→resolve→snapshot; **incremental**: caches (mtime, byteOffset, accumulator) per
  file and folds only appended lines, restarting on truncation; canonicalizes session cwds with
  `realpath(3)` to match libproc's kernel-resolved cwds; probes the process table once per scan
  and computes the armable set itself), `TranscriptSource` (scan roots; **subagent transcripts
  anywhere under `<sessionId>/subagents/` are discovered with a `parentID`** and their usage
  folds into the parent session — walked recursively, because Workflow-tool agents write to
  `subagents/workflows/wf_*/agent-*.jsonl`, which a one-level listing missed: 40% of all
  local transcript tokens went uncounted until 2026-09-03), `LibprocProcessProbe` (live CLI cwds via libproc), `SnapshotStore`,
  `SessionSnapshot`.
- **App**: `SessionMonitor` (@MainActor, scans every 10s, publishes), Sessions window
  (`SessionsView` — all sessions + "Active only" toggle), Settings window (`SettingsView`),
  `DesktopAppProbe`.
- **Widget** (`Widget/`, WidgetKit extension): reads the snapshot and shows active sessions.

Scan roots: `~/.claude/projects` (CLI) **and** `~/Library/Application Support/Claude/
local-agent-mode-sessions/**/.claude/projects` (desktop agent/Cowork). Plain desktop chat is
server-side and not trackable.

**Scan cost — don't revert these** (cold scan of a 3.9 GB corpus: 11.6 GB → 385 MB peak RSS,
42.7 s → 18.6 s; warm scan ~300 ms → ~20 ms):
- One `IncrementalFileCache` serves both scanners (Claude and Codex): files are read in 4 MB
  blocks as byte slices (`TranscriptFileReader.forEachLine`), never whole, with an
  autorelease pool per file and per block — without them a cold scan held every file's
  Foundation temporaries until it ended.
- `TranscriptParser` JSON-parses only lines that can hold `assistant` (`JSONLine.Probe`): the
  literal bytes **or any `\u006`/`\u007` escape** (the only way JSON can spell those letters),
  so the prefilter never drops a record a full parse would keep. A line that fails the byte
  parse is retried lossily decoded and trimmed, as the old `String` path did.
- A file whose **inode** changed (an atomic rewrite) restarts from byte 0 even when it grew;
  resuming at the old offset folded the new file's middle onto the old state.
- Each session's parent + subagent totals are merged once and cached against the files'
  entry versions (`SessionScanner.mergedByParent`): an unchanged session does no merge work.
- `ScanResult` carries each session's transcript URL (auto-resume reads its tails from it,
  never by re-discovering) and the terminal kinds, computed once in the scan.

### Extra usage feature (paid overage tracking, read-only)

The **extra usage** allowance that bills on top of the subscription comes free with the
usage reading `UsageStore` already makes (every 5 min, ≥ 30 s apart) — `extra_usage` and `spend` in the
same body. `UsageResponseDecoder` turns whichever reads cleanly into `ExtraUsage`
(**`spend` wins**, mirroring `limits[]` over `seven_day_<model>`); it reaches the
dropdown (`ExtraUsageSection`) and the widget (through `SessionSnapshot.extraUsage`,
the *same* file as `usageGauges` — same producer, so they cannot race, unlike
`api-spend.json`).

**Read-only on purpose; don't add writes.** Enabling, raising the cap and buying credits
all open `https://claude.ai/settings/usage` (`ClaudeLinks`). The write endpoints exist
(see [docs/anthropic-endpoints.md](docs/anthropic-endpoints.md)) but Claude Code itself
has **no off switch** — every write in its binary sends `is_enabled: true` and its own
"manage" option opens the browser — and the server reports `can_toggle: false` /
`can_purchase_credits: false` for this account. `Buy credits` only renders when
`canPurchase` is true, so it is never a dead button.

**Money is minor units plus the server's exponent** (`{7509, "EUR", 2}` = €75.09).
`Money` carries all three; nothing hardcodes 2 (JPY is 0) or assumes USD — the same
class of bug as the Cost API's cents trap. A block whose amount, currency or exponent
doesn't parse yields **no reading**, never a zero: the section hides and the cached
value stands.

**There is no reset date for the monthly window** (`daily`/`weekly` null, no
`resets_at`), so a *drop in spend* is the only signal a new billing period began —
which is what `ExtraUsageAlerts.decide` keys on, the same shape as
`UsageStats.didRefill`. `ExtraUsageAlerts.State` is deliberately **in memory only**:
the first reading of each run re-seeds it from the live figure, so a mid-month restart
neither re-notifies nor goes silent, and no persisted set can be invalidated by a
month boundary. **Its baseline is the last reading that *parsed*, never the previous
snapshot** — `decide` reads `previous == nil` as "first reading, seed silently", so
feeding it a snapshot whose `spend` block failed to parse would make one glitchy poll
mark a genuine 80% crossing delivered *without notifying*, for the rest of the month.
`advance` is what keeps a gap and a fresh start apart; don't collapse them again. Three alerts, on by default, one Settings checkbox
(`extraUsageNotificationsEnabled`): spending started · 80% of cap · cap reached.

### Auto-Resume feature (type `continue` into armed sessions after a quota refill)

When a limit window refills, each **armed** session that's sitting at a usage-limit cutoff
gets `continue` typed into its iTerm2 tab. Pipeline:

- **Core** (`AutoResumePlanner`, pure/TDD): given the usage reading + armed set + live processes
  + transcript tails, returns a `ResumePlan` (targets to fire, skips with reasons, updated window).
  Detection is `AutoResumePlanner.gate` → `UsageStats.refilledWindows`: any window, compared with
  itself, whose utilization **drops ≥25** on a 0–100 scale (the only reliable reset signal),
  unless an account-wide window is still exhausted (`blockingWindow`). Eligibility is `CutoffDetector` (`.eligibleCutoff` only — last
  meaningful transcript entry is a `<synthetic>` `isApiErrorMessage` containing "limit").
- **App**: `AutoResumeCoordinator` (@MainActor) runs the planner each ~10s scan and performs the
  side effects — scheduling (staggered), the `ITermDriver` (`NSAppleScript` `write text`, matched
  by `tty`), the tty-reuse defense (`LibprocProcessProbe`), and notifications. The session →
  (unique process, tty, drivable terminal) gate is `AutoResumePlanner.resolve`, shared by the
  planner and the Sessions window's test resume; both produce a core `ResumeTarget`.
- **iTerm2 scripting** (`ITermScript`, core, tested): the scripts address **only iTerm2, never
  System Events** — that needs a second Automation consent, and a declined one made every resume
  fail. Whether iTerm2 runs is `NSRunningApplication` (bundle id `com.googlecode.iterm2`), checked
  in Swift. The resume block is wrapped in `with timeout of 5 seconds` (it runs on the main
  thread; AppleScript's default is ~2 min); a timeout (`-1712`) is `ResumeError.timedOut`, a
  retryable failure the retry window re-attempts. The authorize script (`get version`) has no
  timeout — it waits on the consent prompt.
- **Master switch off** = each scan drops the tool's baseline and open window and cancels
  scheduled resumes (`cancelPending`, same as a hidden tool), so re-enabling later can't read
  the gap as a refill or post a late "window ended"; the sleep assertion is held only while
  auto-resume is on *and* something is armed. "window exhausted" logs once per blocking window.

**Retry window (critical).** A refill is detected on a *single* scan, but the gates (live process,
eligible tail) may not all hold at that instant — and a reset during sleep is only seen on wake. So
a refill opens a **5-min retry window** (`resumeWindowSeconds`); every scan re-attempts armed
sessions that haven't fired, and a *failed* attempt un-marks the session so it retries. Without this
the feature was a fragile one-shot that silently missed. Don't revert it to fire-once.
A **timeout** is the exception: iTerm2 may have typed `continue` and answered late, so the
session is retried only after `ResumeWindow.unconfirmedHoldSeconds` (20 s, at least one skipped
scan, `retry(_:notBefore:)`) — by then the transcript shows the `continue` and the session is
no longer eligible, instead of getting it twice.

**Diagnosing a miss.** Every decision logs at `.notice` (persisted, unlike `.info`):
`/usr/bin/log show --last 6h --predicate 'subsystem == "com.jakubzak.claudemeter" AND category == "autoresume"'`
(the full path matters: in zsh `log` is a shell builtin and `log show …` fails with
"too many arguments" — silently if stderr is redirected).
A successful resume posts a "▶︎ Resumed X" notification (the only way to tell an auto-`continue`
from a manual one — both write an identical `user:"continue"` transcript entry). The window-close
summary notifies if armed sessions never became eligible.

### Codex support (OpenAI Codex CLI next to Claude, same app)

Everything is tagged with `AgentTool` (`.claude`/`.codex`); `SessionUsage.tool` is optional
(nil = Claude, so old snapshots still decode). Codex never touches Claude's pipeline state.

- **Sources:** `~/.codex/sessions` rollout JSONL (`CodexTranscriptParser`, `CodexScanner`, same
  incremental mtime/offset folding), titles from `session_index.jsonl`. Each rollout's ~28 KB
  `session_meta` first line is read once per path and the index only when its mtime/size change
  (`CodexSourceCache`) — discovery runs every 10 s. `RunningResolver.resolve` takes a `tool` and
  only touches that tool's sessions, so one tool's process counts can't mark the other's live. Sessions listed in
  `external_agent_session_imports.json` are imports of *Claude* transcripts and are skipped.
  **Never read or write `~/.codex/auth.json`** — the live-limits sign-in below is ClaudeMeter's own.
- **Tokens:** Codex logs *cumulative* `total_token_usage`, so a session's figure is the last
  reading, never a sum (summing inflates it quadratically).
- **Limits: live from ChatGPT when signed in, transcripts otherwise.** `CodexLimits` turns a
  `CodexLimitReading` into a `UsageSnapshot`: one entry per `limit_id`, window id from
  `window_minutes` (never a plan name), a window whose `resets_at` already passed reads as
  *full*, and the reading carries its age ("as of …", hidden while a live reading is < 2 min
  old). Transcript readings only refresh when a Codex turn runs. `SessionMonitor` takes
  `CodexLimitSource.pick(live:transcript:)` — the newer `observedAt` wins — so gauges, pill,
  history, alerts and the auto-resume gate all see one reading; signed out = transcripts only.
- **Live limits = ClaudeMeter's own ChatGPT OAuth** (Settings → General → Codex). PKCE S256
  against `auth.openai.com` with the Codex CLI's public client id `app_EMoamEEZ73f0CkXaXp7hrann`
  (`ChatGPTAuth`); the redirect must be `http://localhost:1455/auth/callback` (the only one
  registered), so `LoopbackCallbackServer.start(port: 1455)` binds 127.0.0.1:1455 without
  address reuse and a busy port (a `codex login` running) is `ChatGPTError.portBusy`, never
  another port. Code exchange is form-encoded, refresh is JSON (as Codex sends them). Tokens +
  `chatgpt_account_id` (id-token claim `https://api.openai.com/auth`) live in Keychain item
  `com.jakubzak.claudemeter.chatgpt`; the UI uses only the metadata `exists` check and the
  email cached in UserDefaults. Like the Claude token, the item is in the **legacy login
  keychain** — the same accepted trade-off as the admin key (see API spend), don't reopen it.
  **Refresh-token rotation rule** (`ChatGPTTokenVault` + `ChatGPTRotation`, core, tested
  with a fake item/endpoint; `ChatGPTAccountStore` only adapts Keychain + endpoint): OpenAI
  rotates the refresh token on every refresh and the item is shared by every ClaudeMeter
  process, so every refresh re-reads the item. A forced refresh (the server refused an access
  token) uses stored tokens whose access token is unexpired and *differs from the refused
  one* instead of refreshing again. Refreshed tokens go into memory first; a failed write marks
  them pending with `staleStored` = the spent token the item still holds. While pending, memory
  wins and the write is retried each poll **only over that stale item**: an item replaced
  elsewhere is adopted, and one deleted by a sign-out elsewhere is never recreated (signed
  out). Only a *missing* item means signed out (refresh then tells the auth model); other read
  errors back off and keep everything. On a dead grant a newer stored token is adopted (valid),
  retried once (expired) or kept (retry spent) — never deleted; the login is cleared only when
  the dead token is ours (`stored == used` or `stored == staleStored`); a dead grant is a 401,
  or a 400/403 with `invalid_grant` / `refresh_token_*` (`ChatGPTAuth.isDeadGrant`), and it
  signs out with "sign in again". A 401 from the usage endpoint after a successful refresh keeps the login and backs off 10 min. `--codex-usage-dump` **never
  refreshes** (expired token → message, exit 1). `CodexLiveLimits` polls
  `GET chatgpt.com/backend-api/wham/usage` (`Authorization: Bearer` + `chatgpt-account-id`,
  ephemeral `URLSession`, nothing cached to disk) every 60 s (≥ 30 s throttle, `Retry-After`
  on 429 clamped to 1 s…1 h, refresh-and-retry once on 401);
  `WhamUsageDecoder` is lenient (`rate_limit.primary_window`/`secondary_window` with
  `used_percent`, `limit_window_seconds`, `reset_at`/`reset_after_seconds`, or the transcript
  shape) and an unknown body is **no reading**, never zeros; out-of-range numbers (window
  outside 1…525600 min, absurd resets) drop the window or its reset before any `Int`
  conversion. Unchanged figures are recorded in
  `codex-history.json` at most every 5 min. The response shape is unverified until a real
  sign-in: `ClaudeMeter --codex-usage-dump` prints its key paths and types (no values). Logs:
  category `chatgpt` at `.notice`, never tokens.
- **Refill rule:** past-reset **or** a ≥25-point drop (`CodexLimits.gate`). Unlike Claude's 5-h
  on-disk carry-over, a Codex baseline is **not** carried across an app restart, by design: a
  restart reseeds from the live transcript, so a stale reading can't fire `continue`.
- **History:** `codex-history.json` (beside `history.json`, never mixed with it, survives a Claude
  sign-out) feeds the Codex section's burn/pace lines and green sparkline (`UsageInsights`,
  `UsageInsightsView`, shared with Claude). `CodexHistory.samplesToRecord` adds one sample per
  reading (`observedAt`), never per scan (an unchanged figure at most every 5 min), plus **one**
  0% reset point (in a new window) once the tracked window's reset passes unseen. **Backfill:**
  after the first scan of a run, if the history lacks the tracked window's start,
  `CodexHistory.backfilled` replays the readings already in the rollouts (kept per session,
  one per minute, `CodexScanner.limitReadingHistory`, imports excluded) through the same rules
  and merges them in — recording only began at install, so a fresh graph was ~20 min of 10→11%.
  Sparklines (both tools) scale to the data (`SparklineScale.top`: 10…100, +15%, round 5), and
  "N× your usual pace" hides under 24 h of history (`UsageInsights.paceRatio`).
- **Processes:** only Codex CLI binaries that own a tty count — the standalone installer
  (`~/.codex/packages/standalone`), npm's vendored binary (`node_modules/@openai/codex/`) and
  Homebrew (`Cellar/codex/`, `Caskroom/codex/`); the Codex `app-server-daemon` and anything in
  ChatGPT.app are excluded, and only originator `codex-tui` is armable.
- **Auto-resume:** `AutoResumeCoordinator` keeps state per tool; `ToolResumeGuard` skips a tty
  shared by a Claude and a Codex session, so one `continue` never lands in the wrong agent.
  Decisions log in category `autoresume`, prefixed `codex:`.
- **`CodexCutoffDetector` is PROVISIONAL.** No real limit hit has been observed; it treats an
  `error`/`stream_error` event containing "usage limit", or a `rate_limit_reached_type`, as the
  cutoff — judged over the **last turn** (since the last `task_started`), because Codex closes a
  cut-off turn with `task_complete`/`turn_aborted`; a later user message cancels it. A reached
  type also **blocks the gate** (`CodexLimits.reachedWindow`, the reading's fullest window until
  its reset), so a 5-h refill under a weekly limit reached below 100% doesn't resume. On the first real hit read the `codex:` lines in the `autoresume` log (`/usr/bin/log
  show --last 6h --predicate 'subsystem == "com.jakubzak.claudemeter" AND category ==
  "autoresume"'`; `logCodexTails` dumps the armed sessions' last records) and fix the detector
  against the real shape.
- **Menu bar:** the default display mode is the **battery** (`DisplayMode.battery`, in core;
  `DisplayMode.fromStored` gives it to anyone with no stored mode — **no migration**: a mode
  someone explicitly picked, Classic included, is respected). Without a reading a signed-in
  label shows `…` while loading and a red `⚠︎` on error (`NoReading`), in every mode. A rounded body (no terminal nub), figures in **white**
  with a dark halo. **The battery shows only CONNECTED, shown tools**
  (`ToolVisibility.limitTools(claudeSignedIn:codexConnected:)`, test table in
  `ToolVisibilityTests`; Codex "connected" = signed in to ChatGPT, transcripts don't count):
  Claude alone → the mode's own label (battery: the whole body orange, filled from the left
  and draining from the right); Codex alone → a whole-body **green** battery whatever the mode
  (`BatteryPill.single(left:tool:)`); both → the split battery whatever the mode — a divider
  splits the body, Claude (orange) on the left, Codex (green) on the right, each fill
  **anchored at the divider** and draining from its outer edge; neither → the "Sign in" pill. The figure per tool is its session window, else
  weekly (`snapshot.primary`; Codex's past-reset window reads as full); no reading = empty
  track and "—", never a fake 0%. The drained track is the tool colour darkened at half alpha
  so white stays legible in light and dark bars. Geometry is pure in `BatteryPill` (tested);
  drawing in `MenuBarLabel+Battery`. **Width follows the figures:** each
  cell is as wide as its own figure (`5%`, `89%`, `100%`, `—`) with a minimum of `00%`'s width,
  and the status item is the image plus 1 pt either side (no extra padding, so gaps to
  neighbours are macOS's own). `AppDelegate.applySlotLength` applies a new `statusItem.length`
  **only while the popover is closed** (otherwise it waits for `popoverDidClose`) and skips
  no-ops, since resizing under an open popover misaligns it. The other modes keep a fixed slot and render as before,
  Claude only.
- **Dropdown = `DropdownPlan.make` (core, tested).** Connected tools' data first
  (`dataSections`, then API spend), then — directly above the footer — a compact connect
  button per disconnected tool (`connectSections`) (`ClaudeConnectSection`: "Connect Claude
  account" + "Paste code manually" + a failed login's error; `CodexConnectSection`: "Connect
  Codex account" = the ChatGPT login), then **one footer, always last**: Claude's status /
  "Updated …" + Refresh (only while Claude's usage shows), the "⋯" menu, and **Quit at the very
  bottom** whatever is signed in. Codex without ChatGPT is only the connect button in the
  dropdown — no transcript gauges there — while transcripts still drive Codex sessions, the
  Sessions window, auto-resume and the widget's session rows. The Codex button appears only
  once Codex is available (present or signed in).
- **Show Claude / Show Codex** (`Settings.showClaude` / `showCodex`, default on; Settings →
  General, shown once Codex is present or signed in). `ToolVisibility` resolves them: never
  both hidden (the last toggle on is disabled, and a hidden Claude comes back whenever Codex
  can't stand in for it — not available, hidden, or **not connected to ChatGPT**; the same
  condition `canHide(.claude, …)` asks for, so signing out of ChatGPT never leaves a signed-in
  Claude behind a "Sign in" pill with its alerts and auto-resume off). The app builds it in
  one place, `Settings.toolVisibility(codexPresent:codexConnected:)`. A hidden tool leaves the dropdown, the battery, the widget (gauges and
  session rows and the running-count chip, via the optional `SessionSnapshot.hiddenTools`),
  its limit alerts (Codex: `LimitAlertTracker.resetBaseline` while hidden, so the first reading
  after showing it again seeds silently; Claude: `ingest(notify: false)` — the baseline keeps
  advancing and the low-usage Shortcut still runs, as it always did) and auto-resume (`AutoResumeCoordinator.handleScan(tools:)`
  drops its baseline the same way and bumps a per-tool epoch that cancels already-scheduled
  staggered resumes); the Sessions window still lists everything.
  Widget gauges follow the battery's rule — only connected, shown tools.
- **UI/alerts:** colours only via `ToolPalette` (Claude `#D97757`, Codex `#10A37F`; the widget
  reads them through `WidgetToolColor`). Notification ids and titles are namespaced per tool
  (`LimitEvents`, "Codex · …"), so same-named alerts never replace each other. All Codex UI stays
  hidden until `codexPresent` — and so is the "Claude · " title prefix and the "Claude limit
  alerts" label (`NotificationIDs.title(_:tool:codexPresent:)`): a Claude-only user sees exactly
  the pre-Codex copy. Codex widget rings say "as of …" once their reading is over an hour old. The new widget kind `CodexGaugeWeekly` needs the chrono purge
  (see API spend gotchas). Widget rings carry the tool in their accessibility label ("Codex
  Weekly") without changing the visible one.

### Time format setting

`Settings.clockStyle` (`ClockStyle`: system / 12-hour / 24-hour) drives every clock time through
one formatter in core (`Formatting.clockTime`, `resetMoment`); nothing else formats a time of
day. The widget can't read app settings, so `clockStyle` is an optional field in `snapshot.json`
and `api-spend.json` (optionals only, since decoding is all-or-nothing).

### Self-update feature (daily GitHub check, background download, restart prompt)

Flow: check (every launch, throttled to 1 h, then daily + on wake) → a newer in-place-installable
release is **staged without asking** (download + sha256 + `BundleVerifier`, into
`Application Support/ClaudeMeter/Updates/<version>/` with a `staged.json` manifest, so it
survives a reboot) → `.ready` → one prompt (notification `UPDATE_READY` + dropdown banner +
Settings): **Restart now** / **Remind me in 2 hours** (`snoozedUntil`, timer re-notifies) /
**Install on next restart** (`Settings.pendingInstallVersion`; `applicationShouldTerminate` swaps
without relaunch, and `adoptStagedFromDisk()` at the next launch installs + relaunches if the quit
was missed). `UpdatePolicy.disposition(of:current:latest:)` decides what a stage found on disk is
worth (keep / discard / replace by a newer release). A stage is re-verified right before every
install. Download-only installs (`.available`) still open the release page.

- **Core** (pure/TDD): `AppVersion` (`MM.mm.pp`, numeric `Comparable`), `ReleaseDecoder` →
  `ReleaseInfo` (lenient parse of GitHub `releases/latest`; drafts/pre-releases/odd tags → `nil`),
  `Sha256Manifest`, `UpdatePolicy` (24 h cadence, `decide` → upToDate/available/skipped,
  `installMode` → in-place only from `/Applications` or `~/Applications`, not translocated, parent
  writable; otherwise download-only = open the release page).
- **App**: `UpdateService` (@MainActor; first check 60 s after launch, hourly tick that only
  checks when due, wake hook; `UpdateService+Choices` holds remind/defer/quit-time install;
  "Skip this version" persists and discards the stage),
  `GitHubReleaseClient` (unauthenticated API, streaming download), `UpdateInstaller` (download →
  sha256 → `ditto -x -k` → **`BundleVerifier`** → move next to the installed app →
  `replaceItemAt` swap (installed path never empty; old bundle trashed after) → `lsregister -f`
  + `killall chronod` → detached `open -n` with retries + terminate). Diagnostics:
  `ClaudeMeter --update-check` (headless check + download + verify only), `--update-install`
  (headless swap + relaunch; `pkill -x ClaudeMeter` first, run the binary inside
  `/Applications`), and `open -a ClaudeMeter --args --install-update-now` (the **real GUI
  path**: LaunchServices-launched app checks, installs and relaunches without a click).
- **Relaunch must be `open -n` + retry, never a plain `open`.** LaunchServices keeps the
  just-exited process on its running list for a few tens of ms after the kernel reaped it; a
  plain `open` in that window resolves to the dead instance, tries to send it `rapp`
  (reopen), fails with `-600 procNotFound` and launches nothing — the app "crashed and never
  restarted" (2026-08-29, v01.02.00). Diagnose with `/usr/bin/log show --predicate 'process ==
  "CoreServicesUIAgent" AND eventMessage CONTAINS "-600"'` around the relaunch time. UI: `UpdateBanner` in the dropdown,
  `UpdateSettingsSection` in Settings → General; notification with Install/Later actions routed
  through `UpdateNotificationResponder` (the `UNUserNotificationCenter` delegate).
- **Trust gate = `BundleVerifier`**: `SecStaticCodeCheckValidity` against a Developer ID
  requirement pinned to team `72K9YQF24J` + bundle ID, nested code checked, plus Info.plist
  version == release version. A dev-team (`./build.sh --install`) build fails this on purpose —
  only CI releases are ever installed. Logs: category `updater` at `.notice`.
- **A failed install keeps the stage only when the revocation check couldn't reach Apple.**
  Staging and "Restart now" enforce an online revocation check (the bundle is written without
  quarantine, so Gatekeeper never assesses it). `InstallFailure(signingStatus:)` (core) maps
  only the network/OCSP/CRL-unreachable `OSStatus`es (`errSecNetworkFailure`,
  `errSecOCSPUnavailable`, `errSecIncompleteCertRevocationCheck`, … and their
  `CSSMERR_APPLETP_*` spellings) to `UpdateError.revocationUnreachable`: the stage stays and
  "Try again" installs it offline-safe. A **real** revocation (`errSecCertificateRevoked` /
  `CSSMERR_TP_CERT_REVOKED`, a revoked notarization), any other signature/requirement failure,
  a version mismatch, a swap failure (the installer already removed the stage) and any unknown
  status discard it. Don't widen the keep list to "any signature error".
- **Sudden termination is disabled exactly while an install is deferred to the next restart**
  (`UpdateService+Stage`, observing `pendingInstallVersion`): `Info.plist` opts in, and with it
  logout / restart / shutdown would kill the app without `applicationShouldTerminate` and skip
  the quit-time swap. The quit-time install runs on the main thread, so it skips **only** the
  online revocation round-trip (the stage passed it when staged); signature, team, bundle id,
  nested code and version are still checked.
- **End-to-end test recipe:** `MARKETING_VERSION=01.00.00 ./build.sh --install` runs a build that
  believes it's older than the latest release, so the real download/verify/swap/relaunch path can
  be exercised against a genuine notarized release.

### API spend feature (Claude API cost, separate credential)

Subscription usage and **API spend** are different products with different logins. API spend
comes from the **documented** Admin API (`GET /v1/organizations/cost_report`), authenticated
with a Console **Admin API key** (`sk-ant-admin01-…`) held in ClaudeMeter's own Keychain item
`com.jakubzak.claudemeter.adminkey`.

- **Core** (pure/TDD): `AdminKey` (prefix validation), `CostReportDecoder` → `ApiSpendSnapshot`
  (`CostDay` / `ModelSpend`), `Formatting.usd`.
- **App**: `AdminKeyStore`, `CostClient` (paginating), `ApiSpendStore` (@MainActor, 15-min tick
  + dropdown-open refresh throttled to 5 min), `ApiSpendSection`, `ApiSettingsSection`.
- **Widget**: kind `ClaudeApiSpend` (`Widget/ApiSpendWidget.swift`), reading `api-spend.json`
  from its own container — the app cannot deliver into the App Group container a sandboxed
  widget can read, same constraint as `snapshot.json`. Kept a **separate file** because the two
  producers run on different cadences and would race on one.

**`amount` is a decimal string in CENTS, not dollars** — `"103.1554"` is $1.03. Reading it as
dollars overstates spend 100x. The division lives in `CostReportDecoder` alone, pinned by a
regression test. **`limit` defaults to 7 daily buckets** regardless of the date range and
silently truncates a month query, so `CostClient` always sends it and follows
`has_more`/`next_page`. Input and output arrive as separate rows per day and must be summed.

Buckets are UTC-aligned; we present UTC days so figures match the invoice, which means "Today"
can look off late in a local evening. The Admin API needs an **organization** — individual
accounts get nothing. There is **no documented balance endpoint**; when one ships it becomes
another field on `ApiSpendSnapshot`.

**The Cost API reports COMPLETED UTC days only.** `ending_at` is silently clamped to the start
of the current day, and a range that then collapses to zero length is rejected with **HTTP 400
"Invalid date range: ending date must be after starting date"** — a misleading message, since
the dates you sent really are in order. Verified 2026-09-01: `Aug 30 → Sep 02` returns only the
Aug 30 and Aug 31 buckets. Consequences: **there is no "today" figure** (the UI shows
*Yesterday* = most recent completed day), and month-to-date on the **1st of a month** is an
empty range that 400s. `CostWindow.trailing` spans from the start of the **previous** month (which
also feeds the "Last month" row and makes the range structurally non-empty), and `ApiSpendSnapshot.monthToDateUSD(now:)` / `previousMonthUSD(now:)` filter that window by UTC
month. A ~62-day span exceeds the API's **31-bucket cap**, so pagination is mandatory, not
optional — verified: Jul 1 → Sep 1 returns July, then August.

**Never call `AdminKeyStore.load()` from a SwiftUI body.** A Keychain read that returns the
secret (`kSecReturnData: true`) is authorization-gated and makes macOS prompt for the login
password; a **metadata-only** query is not. `MenuContentView` re-evaluates every second (the
countdown ticker), so a `hasKey` that loaded the secret produced a password prompt per second.
`hasKey` uses `Keychain.exists` (metadata only) and `ApiSpendStore` caches it in a `@Published`
property, mirroring how `AuthModel` caches `state` instead of re-reading the Keychain.

**The widget's bundle ID is `com.jakubzak.claudemeter.ClaudeMeterWidget`**, not
`…claudemeter.widget`. Always build the inbox path from `SessionMonitor.widgetBundleID` — a
hardcoded guess fails **silently**, because the non-sandboxed app cheerfully creates the wrong
container directory and writes there, so the delivery "succeeds" while the widget reads an
empty container forever. Verify with
`ls ~/Library/Containers/com.jakubzak.claudemeter.ClaudeMeterWidget/Data/Documents/` — both
`snapshot.json` and `api-spend.json` must be there.

**A NEW widget kind needs `~/Library/Caches/com.apple.chrono` purged.** Adding a widget to
`ClaudeMeterWidgetBundle` is not picked up by the documented recovery for *sizes*
(`pluginkit -r`/`-a` + `lsregister -f` + `killall chronod`) — chronod caches the enumerated
**descriptors** on disk, and that cache survives all of it, so the gallery keeps showing the old
set while the binary plainly contains the new one (2026-09-01, `ClaudeApiSpend`). Recovery:

```bash
killall chronod; rm -rf ~/Library/Caches/com.apple.chrono
pluginkit -r <appex>; pluginkit -a <appex>; killall chronod
```

Confirm with the kinds chronod actually knows — this is the diagnostic that ends the guessing:

```bash
/usr/bin/log show --last 2m --predicate 'process == "chronod"' \
  | grep -oE "ClaudeMeterWidget:[A-Za-z]+" | sort -u
```

Also worth clearing: the self-updater leaves `~/.Trash/ClaudeMeter.app.previous` registered with
LaunchServices, and `lsregister -u` cannot remove it once the file is gone. It appeared harmless
here (`pluginkit` still resolved to `/Applications`), but it is noise when diagnosing.

**The admin key stays in the LEGACY login keychain, and that is a known, accepted
exposure.** `AdminKeyStore` tries the data-protection keychain first
(`kSecUseDataProtectionKeychain` + `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) and falls
back to the login keychain. The fallback is **not optional**: the data-protection keychain
returns **-34018 `errSecMissingEntitlement`** for this app (verified 2026-09-01, on a dev
build that *does* carry `com.apple.application-identifier`), and a Developer ID release build
has no provisioning profile at all — so a data-protection-only store would work on a dev
machine and silently make the key unsaveable in every shipped build. Which store won is logged at `.notice`, category
`adminkey`.

**This is a decided trade-off, not an open bug — don't reopen it.** The key lives in
`login.keychain-db`, which Time Machine and Migration Assistant *do* carry (so it survives a
machine migration and the same signed app can still read it — keychain ACLs follow the code
signature, not the hardware). Jakub reviewed and accepted this on 2026-09-01: the exposure is
the macOS norm for a Developer ID app, and **Anthropic's own Claude Code and Claude desktop
app store their credentials in the same login keychain on the same machine**, as do Chrome,
Arc, VS Code and NordVPN. Closing it would need the `keychain-access-groups` entitlement plus
the Keychain Sharing capability on the App ID, and with it a provisioning profile —
feasible but not worth it for this (the App Group entitlement that once brought a profile in
was dropped as unused). If you want to reduce risk,
reduce the credential's *privilege* (a service-account key, or an expiring key), not its
storage tier.

**Never surface `UsageError` from the Cost API path.** Its copy is about the OAuth
subscription login ("Run `claude` and sign in"), a different credential; showing it for a
rejected admin key told users to re-authenticate something that was never broken. Cost paths
throw `CostError` (`invalidAdminKey` / `notAnOrganization` / `keyUnreadable` /
`unreadableReport` / …).

**A degraded cost report is an error, not a number.** `CostAmount.parse` rejects anything that
is not a complete decimal — `Decimal(string:)` alone **truncates** (`"1,234.5678"` → `1`, a
1000x understatement) — and accepts a JSON number as well as a string, so a shape change
degrades to a correct reading instead of a confident $0.00. `CostReportDecoder` counts skipped
rows/buckets, `CostPageAccumulator` dedupes days by `start` and refuses a repeated cursor or an
exhausted page budget, and `CostClient` throws `unreadableReport` if anything was skipped. The
previous good snapshot is kept; the cache and widget file are never overwritten with a partial
or zeroed reading.

**Every figure ships with its age.** `ApiSpendStore` publishes `lastUpdated` and `statusNote`
(mirroring `UsageStore.present(_:)`), the dropdown shows the fetch time and marks >24 h stale,
and the widget renders "as of …" plus `—` rather than `$0.00` when its snapshot predates the
month asked about. `Formatting.usd` rounds **half-up** (to match the invoice, not
`NumberFormatter`'s half-even default) and renders `<$0.01` for real sub-cent spend.

**Don't seed the key with `/usr/bin/security`.** An item created by another binary fails the
app's code-signature ACL, so `AdminKeyStore.load()` silently returns nil and the feature looks
dead with no log line. Paste the key in Settings so the app creates the item itself. Logs:
category `apispend` at `.notice` (failures only).

**`./build.sh` always builds the full app + widget extension** (XcodeGen project from
`project.yml`, dev-team signed). Jakub uses the widget — never install a widget-less build,
or macOS silently deletes his placed widgets. `./build.sh --spm` remains as the widget-less
SwiftPM fallback for toolchains without Xcode; `./build-xcode.sh` is a legacy alias for
`./build.sh --install`. Diagnostics: `ClaudeMeter --dump-sessions`, `ClaudeMeter --snapshot-test`.

## Commands

```bash
swift build -c release          # compile (SwiftPM targets only, quick check)
swift test                      # core unit tests (keep these green)
swiftformat .                   # format (config: .swiftformat); CI runs `swiftformat . --lint`
swiftlint --strict              # lint (config: .swiftlint.yml); every warning fails CI
scripts/coverage-gate.sh        # tests + ClaudeMeterCore line coverage >= 80% (what CI runs)
./build.sh --install            # app + widget → /Applications + launch (dev-team signed)
./build.sh --release            # app + widget, signed + notarized zip to ~/Desktop (env vars below)
./build.sh --notarize           # same, notarization mandatory; zip + .sha256 in dist/ (what CI runs)
./build.sh --spm                # widget-less SwiftPM fallback (no Xcode needed)
swift Resources/make_icon.swift && iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns
```

Release env vars: `CODESIGN_ID="Developer ID Application: Jakub Zak (72K9YQF24J)"` and
`NOTARY_PROFILE="mbx-notary"` (an account-level notarytool keychain profile; reusable across
projects — it authenticates the Apple **team**, not the app). See [docs/release.md](docs/release.md).

**Releases are automatic (`.github/workflows/release.yml`):** every PR merged into `main`
whose title starts with `feat` (minor) or `fix`/`perf` (patch) is built, notarized and
published to GitHub Releases as `vMM.mm.pp` (two-digit, e.g. `v01.02.03`). Other types
(`ci`, `docs`, `build`, `chore`, `refactor`, `test`, `style`) merge without a release.
**Majors are manual only** (Actions → release → Run workflow → bump: major). The version
comes from the plan (`scripts/release-plan.sh`) — don't hand-edit `MARKETING_VERSION` in
`project.yml` for a release, and never push `v*` tags by hand. See [docs/release.md](docs/release.md).

**Branch rules:** `main` takes squash-merged PRs only — the `ci` jobs `pr-title`, `tests`,
`lint`, `build-app` and `scripts` must pass (no bypass) and a code-owner approval is required
(repo admins — Jakub — can bypass). **PR titles must be Conventional Commits subjects**
(`type(scope): summary`, types listed above; `!`/BREAKING CHANGE is refused) because the
title becomes the commit on `main` and decides the release. **Name branches
`<type>/<short-topic>`** with the same type you'll put in the PR title (`feat/`, `fix/`,
`perf/`, `ci/`, `docs/`, `chore/`, `refactor/`, `test/`), so the branch already says whether
the merge releases and how; the title is what actually decides — keep them consistent. Never
push to `main` directly; branch, open a PR, let Jakub merge.

**Release notes (required for every `feat`/`fix`/`perf` PR; the `pr-title` check enforces
it).** Nobody works on ClaudeMeter without an AI agent, so **the agent doing the work writes
the release notes** — in the PR body, as a `## Release notes` section of 1–3 bullets, each
starting with an emoji. `release.yml` (`scripts/release-notes.sh`) turns the bullets of all
PRs since the previous release into the GitHub release body (grouped ✨ New / 🐛 Fixes /
⚡ Faster, `(#PR)` appended), and the app shows them in the update prompt next to the notes
of the version the user is on — so this is customer-facing copy, not a changelog:
- Warm, plain, human: say what the person gains or what stopped hurting, in their words
  (“✨ The dropdown now shows which version you're running”), never internals
  (“refactor UpdateService state machine”), file names, or PR jargon.
- One idea per bullet, sentence case, no trailing period needed, ≤ ~90 characters.
- Emoji vocabulary: ✨ new · 🐛 fix · ⚡ faster/lighter · 🎨 look & feel · 🔒 privacy/security ·
  🧹 tidy-up · ⚠️ behaviour change worth knowing · 🔄 updates/releases.
- Non-releasing PRs (`ci`, `docs`, …) don't need the section (they never reach a release
  body); a releasing PR without bullets falls back to its emoji-prefixed title.
- Preview locally: `scripts/release-notes.sh v01.03.00 v01.04.00` (uses `gh`).

**Quality gates (CI = local):** zero compiler warnings (`-warnings-as-errors` in both
`swift build` and the Xcode build), `swiftlint --strict`, `swiftformat --lint`, core line
coverage ≥ 80%, shellcheck + actionlint. Run `swiftformat . && swiftlint --strict &&
scripts/coverage-gate.sh` before pushing. Prefer fixing a violation over disabling a rule; a
`swiftlint:disable` must be scoped (`:next` or a `disable`/`enable` pair) with a reason.
CodeQL runs on `main` weekly as an advisory scan (Security tab).

## Conventions

- Swift style per the user's global rules: prefer `let`, value types, small focused files
  (<400 lines), immutability, explicit error handling, no `print()` (use the existing error
  types / `NSLog` sparingly).
- New testable logic goes in **`ClaudeMeterCore`** with tests in `Tests/ClaudeMeterCoreTests`.
- The usage endpoint is undocumented — parse **leniently** (key-by-key via `JSONSerialization`,
  unknown fields ignored, missing buckets become `nil`). Never hard-fail on shape changes.

## Gotchas (learned the hard way)

- **Sending Apple Events (auto-resume → iTerm2) requires BOTH
  `NSAppleEventsUsageDescription` in Info.plist AND the
  `com.apple.security.automation.apple-events` entitlement** (the app builds with the
  hardened runtime). Missing either one makes macOS deny with
  `Not authorized to send Apple events` **silently — the consent prompt is never shown**, so
  the Settings pre-authorize button and every resume just fail. Diagnose with
  `codesign -d --entitlements - /Applications/ClaudeMeter.app` and PlistBuddy; recover a
  recorded denial with `tccutil reset AppleEvents com.jakubzak.claudemeter` (+ app relaunch).
  The consent is requested proactively on first launch / first arm
  (`AppDelegate.requestITermAuthorizationIfNeeded`), and the Sessions window has a per-session
  right-click **test resume** that fires the real pipeline on demand.
- **Keychain re-prompts on every ad-hoc rebuild.** macOS ties "Always Allow" to the code
  signature; an ad-hoc signature changes each build, so `./build.sh --spm` builds re-prompt.
  The default `./build.sh --install` is dev-team signed (stable), so it prompts once. Don't
  "fix" this in code — it's expected for ad-hoc fallback builds.
- **The global ⌥⌘U hotkey is a setting** (`Settings.globalHotKeyEnabled`, default on, Settings →
  General). A Carbon hotkey shadows the combination in *every* app — ⌥⌘U is View Source in
  Safari and Chrome — so it must stay switchable: `AppDelegate.installHotKey` registers or
  releases it live from the setting, and a failed `RegisterEventHotKey` (another app owns the
  combination) is logged at `.notice`, category `hotkey`, instead of being ignored.
- **Agent apps (LSUIElement) have no menu bar**, so Cmd+V/C/X/A don't reach text fields. We
  install a minimal Edit menu in `AppDelegate.installEditMenu()`. Don't remove it.
- **`.transient` popovers don't auto-close for a background agent** (the window never becomes
  key). We add a global mouse-down monitor in `AppDelegate` to close on outside click. Keep it.
- **The menu-bar label must redraw on data changes**, not just on a timer — `AppDelegate`
  subscribes to `UsageStore`/`AuthModel`/`Settings`/`ChatGPTAuthModel` `objectWillChange`
  (Combine, `AppDelegate+Label`). Without this the pill is stale/blank until the next 30 s label
  tick (`labelTimer`; the usage itself is polled every 5 min). Also redraw via
  `effectiveAppearance` (KVO on the status button + the theme notification) so light/dark
  resolves correctly. The four publishers are merged and **coalesced** into one redraw on the
  next run-loop turn (`scheduleLabelUpdate`), and `updateLabel` skips the rasterisation when
  `MenuBarRenderKey` (what is drawn — the resolved `MenuBarContent` or battery figures — plus
  mode, text size and appearance name) is unchanged: one usage refresh used to rasterise the
  image ~9 times. Anything new the label draws must go into that key, or it won't redraw.
  The backing scale is deliberately *not* in it: `MenuBarLabel.draw` rasterises every image at
  1x **and** 2x, so moving the bar between displays stays sharp without a redraw.
- **`resets_at` is an ISO-8601 string with microseconds** (`...59.398499+00:00`). Swift's
  `ISO8601DateFormatter` only handles milliseconds, so `ISODate` strips fractional seconds. The
  CLI's own doc comment wrongly calls it epoch seconds — the decoder accepts both, but real data
  is the string.
- **Rate limiting (HTTP 429) is easy to hit** when iterating. `UsageStore` polls every 5 min
  (`refreshInterval` 300 s) and throttles every fetch — timer, popover-open, wake — to ≥ 30 s
  apart (`minFetchInterval`, `PollGate`), backs off honoring `Retry-After`, and serves the
  on-disk cache. Don't poll more aggressively.
- **`PollGate` (core) is shared by `UsageStore`, `CodexLiveLimits` and `ApiSpendStore`:**
  throttle, backoff (a missing or unusable `Retry-After` uses the store's own fallback — 120 s
  Claude usage / API spend, 60 s Codex), one fetch at a time, and a **generation** that a
  sign-out / key removal bumps so a fetch still in flight can't land its result afterwards.
- **Claude OAuth scope is `user:profile` only** (`AuthEndpoints.scope`, least privilege — the
  app only reads `/api/oauth/usage`). If the usage endpoint ever refuses a profile-only token,
  add back `user:inference` and nothing else.
- **Claude token rotation (`ClaudeTokenRotation`, core):** the refresh token rotates, so the
  fresh tokens are the only valid grant. After a refresh `AccountStore` re-reads the item: still
  the grant we renewed → save; **missing → signed out** (write nothing); a different stored
  token (refreshed elsewhere, a new sign-in) → it wins; unreadable, or a failed write → keep
  the fresh tokens in memory and retry the write later, only over the token the item still
  holds.
- **OAuth loopback redirect** (`http://localhost:<port>/callback`) is what enables the one-click
  login (`LoopbackCallbackServer`). The manual paste flow uses the hosted callback instead.
  The server binds **127.0.0.1 only** (an `NWListener` without `requiredLocalEndpoint` listens
  on every interface), accepts a redirect only when its `state` matches the one this login
  sent (anything else gets a 400 and the listener keeps waiting), and times out after 10 min.
- **Auto-resume compares against `UsageStore.snapshotForRefillDetection`, not the raw
  snapshot.** The launch-time on-disk cache can be days old; comparing the first live fetch
  against it looked like a refill, fired `continue` into stale sessions and burned the 1-h
  refill cooldown so a genuine refill minutes later was ignored. A cached reading counts only
  while younger than 5 h (an update relaunch, a quick restart). The planner also skips armed
  sessions that are no longer `.running` — their cwd may now host a *different* session's
  process — and `AutoResumePlanner.gate` discards a refill while an account-wide window is still
  exhausted, so a 5-h refill under a weekly cutoff doesn't type `continue` into a wall every
  5 hours; the blocking window's own reset then opens the resume window.
- **Widget reloads are budgeted (~40–70/day for a background app).** `SessionMonitor.publish`
  writes the snapshot file on every scan (the widget reads `generatedAt` to detect a dead
  app) but calls `reloadAllTimelines()` only when the
  running/armed/gauge structure changes, or at most every 5 min for token-count-only changes.
  Reloading on every 10 s scan while a session streamed (measured ~2,400/day) got the widget
  throttled and frozen. The widget marks a snapshot older than 15 min as stale ("as of …",
  nothing armable) rather than showing dead sessions as live.
- **`AdminKeyStore.clear()` must tolerate the data-protection delete failing.** In a
  Developer ID build that delete returns -34018 even when nothing is stored there; a thrown
  error made "Remove" impossible in every shipped build. The post-delete `hasKey` check is
  what guarantees the key is really gone.

- **Transcript `cwd` hops into `.claude/worktrees/` are NOT moves.** Worktree tools (EnterWorktree,
  agents with worktree isolation) stamp `<repo>/.claude/worktrees/<name>` as the `cwd` of records
  — thousands of them, interleaved with `<repo>` — while the CLI process keeps its cwd at
  `<repo>`. Following the newest record's cwd made the live session unmatchable for minutes at a
  time, so an *ended* 3-minute session in the same folder took the "running" slot in the widget
  with its own model and token count (2026-09-03: "mbx 90K fable-5" instead of the real 810K
  fable-5-1 session). `ClaudeWorktree.isHop` keeps `lastCwd` on the real folder; a session that
  *starts* inside a worktree still keeps the worktree path, and a real `cd` elsewhere is still
  followed. Diagnose with the transcript's cwd transitions vs `lsof -a -p <pid> -d cwd`.
- **Claude Code CLI processes are matched by executable PATH, not name.** The CLI runs
  versioned binaries (`~/.local/share/claude/versions/<v>`), so `proc_name` returns the version
  string (e.g. `2.1.195`), never `claude`. `LibprocProcessProbe` matches `proc_pidpath` containing
  `/claude/versions/` or `/claude-code/` (excluding `ClaudeMeter` itself).
- **A sandboxed widget CANNOT read what the non-sandboxed app writes into the App Group
  container** (`NSCocoaError 257 / EPERM`) — true for both raw files and `UserDefaults(suiteName:)`.
  The app can't be sandboxed (it needs libproc + `~/.claude` access), so the snapshot is delivered
  into the **widget's own container** (`~/Library/Containers/<widgetID>/Data/Documents/snapshot.json`),
  which the widget always reads. See `SessionMonitor.widgetInboxURL()`. Nothing uses an App
  Group any more, so neither target carries `com.apple.security.application-groups` — don't
  add it back "for sharing": it can't share anything here, and it is what pulled a
  provisioning profile into the signing.
- **Widget supported sizes are cached by `chronod`.** After changing `.supportedFamilies`, a plain
  reinstall won't show new sizes — re-register the appex (`pluginkit -r` then `-a`), `killall
  chronod`, and remove/re-add the widget.
- **The widget only has data while the app is running** (the app is the scanner). It refreshes on
  WidgetKit's timeline (~5 min) plus immediate `WidgetCenter.reloadAllTimelines()` when the
  published snapshot changes.
- **Blank chip icon next to ClaudeMeter in the widget gallery sidebar = unresolved macOS 26
  (Tahoe) cosmetic bug; do NOT keep chasing it.** The widget previews and placed widgets render
  their icon fine — only the gallery's left-sidebar app chip is blank. A long investigation
  (2026-06-29) ruled out every data/cache cause: the appex now carries its own `AppIcon`
  (asset catalog + `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon` on the `ClaudeMeterWidget` target
  in `project.yml` — keep that, it's correct), the app AND appex icons both resolve perfectly via
  `NSWorkspace.icon(forFile:)` (full 16→1024 rep set), the registration is a single `/Applications`
  entry, and the system IconServices store was purged (`sudo rm -rf
  /Library/Caches/com.apple.iconservices.store`) with chronod fully re-registered (`pluginkit -r`
  then `-a`, `killall chronod`). The chip stayed blank through all of it. **Removing `LSUIElement`
  (to clear the LaunchServices agent flag) does NOT fix it and makes a Dock icon appear** — tried
  and reverted; the runtime `.accessory` policy doesn't reliably suppress the Dock icon once
  `LSUIElement` is gone. Conclusion: accept the blank chip. If you must retry, the only untried lead
  is shipping the icon in the new Tahoe Icon Composer (`.icon`) format — low confidence.
  Verify the icon is actually embedded with `PlistBuddy -c "Print :CFBundleIconName"` on the appex
  Info.plist (should print `AppIcon`) and `assetutil --info <appex>/Contents/Resources/Assets.car`.
- **Missing from the widget gallery / stuck on the placeholder skeleton = duplicate appex
  registrations.** `xcodebuild` leaves the widget bundle ID registered from *two* shadow locations
  besides `/Applications`: (1) a **standalone** `ClaudeMeterWidget.appex` build product under
  `DerivedData/.../Build/Products/{Release,Debug}/`, and (2) the appex **embedded inside every
  stale `ClaudeMeter.app`** that xcodebuild leaves in `DerivedData` and `.build/xcodedd`.
  LaunchServices/chronod discover all of them for the one bundle ID and flip between them; when they
  pick a stale path the timeline provider is never called and the widget either freezes on its
  redacted placeholder or never appears in the gallery at all (the snapshot file is fine).
  Diagnose with `lsregister -dump | grep ClaudeMeterWidget.appex` (lists *every* registered path —
  there should be exactly one, in `/Applications`), plus `pluginkit -mAvvv -i <widgetID>` and `pgrep
  -lf ClaudeMeterWidget.appex` to see which path is running. `build.sh --install` (a) deletes the
  standalone copies, (b) `lsregister -u`'s every stale `ClaudeMeter.app` in DerivedData/`.build`
  (this is what clears the *embedded* registrations — deleting only the standalone appex is not
  enough), and (c) `lsregister -f /Applications/ClaudeMeter.app` + `killall chronod`. Manual
  recovery (lsregister lives at `/System/Library/Frameworks/CoreServices.framework/Frameworks/
  LaunchServices.framework/Support/lsregister`):
  `lsregister -u <each stale ClaudeMeter.app>` → `lsregister -f /Applications/ClaudeMeter.app` →
  `killall chronod`. NB: launching the appex binary by hand to "test" it is useless — it always
  prints `An XPC Service cannot be run directly` regardless of health.

## How the endpoints were obtained

By `strings`-grepping the installed Claude Code binary
(`~/.local/share/claude/versions/<v>`), not from public docs. If something breaks after a Claude
Code update, re-grep that binary for the new shape. Details + exact greps are in
[docs/development-notes.md](docs/development-notes.md).

## Do not

- Read or write Claude Code's `Claude Code-credentials` Keychain item (we deliberately moved off
  that to avoid cross-app prompts and refresh-token rotation risk).
- Commit secrets. The bundled `client_id`/beta header are public; real tokens live only in the
  Keychain.
