# Safe Storage Cleaner

A macOS menu bar app that shows how much space you can reclaim from caches, temporary files and
build output — and deletes **only what you pick**. Nothing is ever cleaned automatically.

## How to use it

### 1. Open the panel

Click the disk icon in the menu bar. The header shows free space, how much of it is reclaimable,
and how much macOS is holding in Time Machine snapshots and iCloud files that it frees on its own.

The first launch asks for **Full Disk Access** (System Settings → Privacy & Security → Full Disk
Access). Without it several directories read as empty and the total comes out too low — the app
says so rather than quietly under-reporting.

### 2. Clean with a profile

A profile is a saved selection with its own size and its own button. One ships by default —
**Bezpieczne czyszczenie**, every safe-tier rule — and you can add as many as you like. The **⋯**
button on each card edits or deletes it; double-click and right-click do the same thing.

Pressing **Wyczyść** shows the exact list of what will be removed before anything moves, and lets
you choose between the Trash and deleting outright.

### 3. Or pick individual rules

The **Reguły** tab is the whole catalog, grouped by application, with a checkbox per rule. Click a
row to expand it: what you lose, the paths involved, and a link to the source that documents the
directory as regenerable.

Rows that cannot be acted on right now say why — an app that must be quit first, a cache that was
written minutes ago, or a daemon that has to be **started**. That last one is `requiresRunning`,
the mirror image of `requiresQuit`: `docker system prune` asks the Docker engine to clean up, it
does not delete files, so with Docker Desktop closed the row reads *Uruchom Docker Desktop*
instead of offering gigabytes it has no way to reclaim.

Process presence turned out not to be enough on its own. Docker Desktop can be open, its backend
process alive and its socket accepting connections while every API route answers `500` because the
engine inside the VM has not come up — the app said the rule was ready and the cleanup failed
anyway. So a rule may also declare `requiresReady`: a read-only command whose exit status is the
answer. For Docker that is `docker version --format '{{.Server.Version}}'`, run with a five-second
timeout. Both checks run again immediately before acting, in case the daemon went away after the
scan.

### 4. Add your own project folders

This is the part that replaces commands like

```bash
find . -type d \( -name ".next" -o -name ".turbo" \) -exec rm -rf {} +
find . -name "node_modules" -type d -exec rm -rf {} \;
```

Edit a profile, switch to **Projekty**, add a folder such as `~/code`, and tick which build
artifacts to remove. The app finds the projects itself and shows the total; you never type a path
or a command.

**What makes it safe.** The sweep never searches for a directory *by name*. It first locates
**projects** — directories holding a marker file such as `package.json`, `Cargo.toml` or
`angular.json` — and only then looks at a fixed relative path inside them. A folder of holiday
photos called `node_modules` is untouched, because nothing next to it says "npm package". The
rules are:

| | |
|---|---|
| **Closed list of artifacts** | Checkboxes, not free text. There is no way to type `src` |
| **Marker required** | `target` is only swept next to a `Cargo.toml`, `.next` next to a `package.json` |
| **Home directory only** | Not `~` itself, not `~/Library`, nothing outside your home directory |
| **Denylist applies** | Documents, Desktop, iCloud Drive and the rest are refused as folders |
| **Depth capped** | Six levels below the folder you picked, with a hard budget on directories visited |
| **Never descends into artifacts** | `node_modules` is not walked, so a dependency's `package.json` is never mistaken for a project |
| **Symlinks refused** | Both the folder you pick and the artifact itself must be real directories |
| **Re-checked at deletion** | The marker file, the path and the folder are all verified again immediately before anything moves |

Optionally skip projects touched in the last N days, for when you would rather not re-install
dependencies for something you are working on today.

The artifacts currently offered, each citing the documentation that calls it regenerable:

`node_modules` · `node_modules/.vite` · `.next` · `.turbo` · `.nuxt` · `.svelte-kit` ·
`.parcel-cache` · `.angular/cache` · `target` (Cargo)

`dist` and `build` are deliberately absent: plenty of projects commit them, and a marker file
cannot tell the difference.

### 5. Undo

Everything goes to the **Trash** by default, and the app never empties the Trash — that would take
your unrelated files with it.

The confirmation sheet has one opt-out: **Usuń od razu, z pominięciem Kosza**. Ticking it deletes
outright, with no way back through this app or through Finder. It is off every time the sheet
opens and nothing stores it — an irreversible default is one forgotten checkbox away from losing
work you meant to keep. The same five safety layers run either way; only the last step differs.
The Enter key stays bound to the Trash button, so the destructive one has to be aimed at. Rules
that shell out to the tool's own command (`docker system prune`, `pnpm store prune`) are
unaffected — those tools decide for themselves what happens to what they clear.

The way back is **Cofnij** in the app, which is verified against 400 MB of a real cache and
restored to the checksum. Do **not** count on Finder's "Put Back": testing shows that neither
`FileManager.trashItem` nor `NSWorkspace.recycle` records a put-back entry (identical extended
attributes, no `ptbN` record in the Trash's `.DS_Store`). Apparently only Finder writes that, and
only when Finder is the one moving the file. You can still drag items out of the Trash by hand;
what you lose is the automatic return to the original location.

### 6. The queue

Cleanups do not run inline. Pressing **Wyczyść** adds the work to the **Kolejka** tab and returns
immediately; the panel stays usable while it runs.

That is not a nicety. One measured run took **5 minutes 4 seconds** with the whole app frozen —
most of it a single `uv cache prune` waiting 300 seconds for a lock it never got. Work that can
block for minutes cannot share a thread with the window reporting it.

Items run **strictly one at a time**, not in a pool: these are package managers pruning shared
caches, and two racing on the same store is how a cleaner corrupts one. Each row shows the exact
command or path, and its result once it finishes.

**Zatrzymaj** in the footer holds the whole queue *after* the running item finishes — the tab says
so rather than leaving you to discover it.

Every row also has its own **⋯** menu: stop, resume, retry, move up, move down, remove. Stopping a
running item is a real interruption — the tool gets `SIGTERM`, not `SIGKILL`, so it can release its
locks, and file removal stops between items, where each move has already completed atomically. The
item comes back **parked** rather than finished, and resuming re-runs it from the top; anything
already gone is simply not there any more, which the executor treats as nothing to do rather than
an error. Reordering only moves items past other waiting items — the running one cannot be
overtaken.

### 7. The log

The **Dziennik** tab records what the app did and why anything failed: every scan, every cleanup
with the exact command or path it acted on, and the reason behind each failure and each refusal.
Written before acting, so the record survives a crash mid-run.

It exists because the panel is transient — it closes as soon as focus moves — and a report footer
that says "Nie udało się: 2" is unreadable twice. A cleanup whose rule shells out to `docker` and
finds the daemon stopped now logs the whole thing:

```
✗ Cache budowania obrazów: kod 1: ERROR: Cannot connect to the Docker daemon
  at unix:///Users/you/.docker/run/docker.sock. Is the docker daemon running?
```

It lives in `~/Library/Application Support/SafeStorageCleaner/activity.log`, keeps the last 500
lines, and the tab has **Kopiuj** and **Wyczyść dziennik**. Nothing leaves the machine.

### 8. Start at login

The **Ustawienia** tab has one switch: start the app at login. It goes through
`SMAppService.mainApp`, so the entry appears in System Settings → General → Login Items and the
user can revoke it there — the switch reads the system's answer back rather than trusting what it
last wrote.

macOS records the login item against the bundle's **path at the moment you flip the switch**.
Inside `dist/` that path is deleted by the next `bundle.sh` run and the login item dies silently,
so install the app first and the tab warns while it is anywhere else:

```bash
cp -R dist/SafeStorageCleaner.app /Applications/
```

Moving an ad-hoc signed app may invalidate its Full Disk Access grant; if the totals suddenly drop,
re-add it in System Settings.

## How it works

The app does not search your disk. It carries a **closed catalog of rules** (`rules.json`), each
naming one concrete path, citing a source that documents it as safe to delete, and saying in one
sentence what you lose.

Three tiers:

| | |
|---|---|
| **Safe** | Pure cache, regenerates on its own. Checked by default |
| **Caveat** | Regenerates at a cost: a large re-download, a slow rebuild. Never checked by default |
| **Protected** | Shown with its size only. No checkbox |

The protected tier exists so you can see where the space went even when the app will not touch the
directory — `~/.wp-env`, say, or `~/Library/Application Support/Claude`.

## Five layers of safety

A deletion candidate has to pass all five. Each layer can only refuse.

1. **Allowlisted roots** — the app never enumerates `~` or `~/Library`. Only paths from
   `rules.json`, and folders you explicitly nominated.
2. **Hard denylist** (`denylist.json`) — an assertion, not a setting. Not editable from the UI,
   re-checked immediately before deletion. Includes `~/Library/Mobile Documents` and
   `~/Library/CloudStorage` (deleting there deletes from iCloud on every device), keychains, mail,
   photos and the document folders.
3. **Path guard** — containment verified lexically (catches `../`) and through `realpath` (catches
   an escape via a symlinked parent). Symlinks, Finder aliases, mount points and firmlinks are
   refused, never followed.
4. **Process guard** — if the owner of a path is running, the row is **blocked**, not warned about.
   Re-checked immediately before deletion, because a verdict from a scan five minutes ago is stale.
   GUI apps through `NSWorkspace`, daemons through `libproc` — never through `ps` or `pgrep`.
5. **Age gate** — skips anything written in the last few minutes.

## Privacy

- **No network.** No `com.apple.security.network.client` entitlement. Check for yourself:
  `codesign -d --entitlements - dist/SafeStorageCleaner.app`
- **No file contents are read.** Metadata only, through `URLResourceValues`.
- **No shell.** Tool commands run through `Process` with an absolute path and a minimal
  environment. An app with Full Disk Access that hands a string to a shell is a privilege
  escalation vector.

## Building

No Xcode needed — Command Line Tools are enough.

```bash
swift test                      # 172 tests
swift format lint --strict --recursive Sources Tests
./Scripts/verify-sources.sh     # do all 77 citations resolve
./Scripts/bundle.sh             # → dist/SafeStorageCleaner.app
open dist/SafeStorageCleaner.app
```

The icon is drawn in code (`Scripts/make-icon.swift`, CoreGraphics) rather than authored in a
design tool, because a full Xcode — and with it `actool` and Icon Composer — is not available.
`Resources/AppIcon.icns` is committed so a fresh clone builds without running the generator;
delete it and `bundle.sh` draws it again, or run `swift Scripts/make-icon.swift` to change the
design.

`verify-sources.sh` exists because unit tests cannot catch this class of error: they can assert a
rule *has* an `https://` source, not that the page is real. One shipped rule cited a URL that had
never existed. The script checks reachability and warns when a cited address redirects elsewhere —
after `curl -L` a permanent redirect looks like a healthy 200 and hides a stale citation.

Whether a page **supports the claim** is a human's job. A rule reaches the safe tier only once
somebody has read the source and confirmed it says exactly what the rule claims; a 200 only means
the server answered.

Headless modes, useful for verifying the catalog and for CI:

```bash
swift run SafeStorageApp --scan                        # report
swift run SafeStorageApp --scan --dry-run              # + what it would do, without doing it
swift run SafeStorageApp --clean <id>                  # really runs ONE rule
swift run SafeStorageApp --clean <id> --undo           # …and undoes it immediately
swift run SafeStorageApp --projects ~/code             # what a project sweep would find
swift run SafeStorageApp --projects ~/code --sweep next.build --undo
```

`--clean` requires a rule identifier and refuses anything outside the safe tier. `--sweep` acts on
the single smallest candidate of its kind. Both exist so the executor can be exercised against real
data rather than only against a fixture directory built by a test — until something real has been
deleted, "it works" is a hypothesis. Everything still goes to the Trash.

## Architecture

```
Sources/SafeStorageCore/     all logic, zero UI → testable with swift test
  Safety/     FilePath, Denylist, FirmlinkBoundaries, PathGuard, ProcessGuard,
              AgeGate, FullDiskAccess, WorkspaceBridge
  Scanning/   DirectoryMeasurer, VolumeStats, Scanner
  Projects/   SweepTarget, ProjectRoot, ProjectSweeper
  Profiles/   CleanupProfile, ProfileStore, ProfilePlanner
  Logging/    ActivityLog
  Formatting/ Format
  Execution/  ItemRemover, CommandRunner, CleanupExecutor, CleanupQueue
  Rules/      Rule, RuleCatalog
  Resources/  rules.json, denylist.json, sweeps.json
Sources/SafeStorageApp/      NSStatusItem + NSPanel + SwiftUI views, LaunchAtLogin
```

The `Core`/`App` split is a requirement, not an aesthetic: the safety logic has to be testable
without an `NSApplication`.

Profiles live in `~/Library/Application Support/SafeStorageCleaner/profiles.json`. A profile can
only name rules that exist in the catalog and folders that pass validation; identifiers that no
longer exist are dropped on load rather than left to mean something else later.

## Why the numbers say "up to X"

APFS clones share blocks and no public API reveals that sharing, so a sum of sizes is by definition
an **upper bound**.

After a cleanup there are **two** numbers, because moving to the Trash frees nothing — the Trash is
on the same volume. "Do Kosza: 400 MB" is what moved; "Zwolnione teraz" is the measured change in
free space and is zero **by definition** when trashing. Space comes back when the Trash is emptied,
which the app never does on its own. A non-zero "Zwolnione teraz" comes from rules that run a tool's
own command (`brew cleanup`, `docker prune`), which delete permanently because they do it
themselves — and from a cleanup where you ticked **Usuń od razu**, which is reported on its own
line as "Usunięto trwale" precisely so it cannot be read as a trip to the Trash.

Free space is likewise reported as two numbers, because Finder and `df` disagree: the difference is
Time Machine snapshots and iCloud files that macOS reclaims by itself. The app explains this and
does **not** try to reclaim them — there is no public API for it.

## Extending the catalog

A new rule goes in `Sources/SafeStorageCore/Resources/rules.json`, a new build artifact in
`sweeps.json`. Tests enforce that each has an `https://` source, a unique identifier, a description
of the cost, and does not intersect the denylist. A rule pointing at a path that does not exist is
simply inactive — a tool that was never installed must never cause an error.

## License

[MIT](LICENSE) © Paweł Wywioł

The catalog cites third-party documentation; those pages belong to their respective owners. This
software is provided without warranty — read the five safety layers above and decide for yourself
whether you trust it with Full Disk Access before you grant it.
