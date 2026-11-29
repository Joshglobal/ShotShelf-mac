# ShotShelf agent interface — schema 2

Local macOS commands for explicit capture and processing. No MCP or network listener. No uploads, AI requests, clipboard changes, display fallback, or automatic permission grants.

## Install and connect

Starting with 0.2.11, open ShotShelf Settings and enable **Allow local agent access** before connecting. This grants other local programs with mailbox access the ability to use ShotShelf’s capture permission and query its library. Turning it off closes the endpoint and ends an active agent recording. Manual capture and recording stay available.

```sh
./scripts/build.sh
# Quit ShotShelf normally, then:
./scripts/install.sh
~/.local/bin/shotshelf connect
~/.local/bin/shotshelf doctor
```

The installer copies the app into `~/Applications` and the launcher into `~/.local/bin`. It does not modify PATH; use the full launcher path or add that directory to your shell's PATH yourself. From a checkout, `scripts/shotshelf` also works. `SHOTSHELF_APP_PATH=/absolute/path/ShotShelf.app` explicitly selects a bundle. The launcher prioritizes your installed app, then the checkout build. `connect` (alias `launch`) opens the selected bundle normally and checks readiness. It never terminates or silently replaces another running version. For VERSION_MISMATCH, quit the old app and connect again.

Restricted agents need local read/write access to `~/Library/Application Support/ShotShelf/Automation`. This execution-environment access is independent of macOS Screen Recording permission for the ShotShelf app. Doctor never enumerates window titles and never opens a permission prompt. Enable Screen Recording yourself in System Settings when needed; rebuilding an ad-hoc signed app may require reapproval.

## Command contract

All commands emit one JSON object on stdout, including help and errors. Runtime diagnostics go to stderr. `--json` is accepted for readability; JSON is always the format. Every response has `schemaVersion`, `appVersion`, `requestID`, and `ok`. Packaged builds report the bundle version in response envelopes. The mailbox handshake retains its existing compatibility identifier. Successful payload fields remain at the top level for compatibility. Errors have `error: {code, message, nextAction, exitCode}`.

```sh
shotshelf capabilities
shotshelf doctor
shotshelf windows --app com.example.browser --title-contains Workshop
shotshelf windows --window-id 12345
shotshelf capture window --window-id 12345 --target-token TOKEN --format png
shotshelf start 12345 1080p --target-token TOKEN
shotshelf status
shotshelf status --session SESSION
shotshelf stop SESSION                 # waits for MP4
shotshelf stop SESSION --async         # returns jobID; poll owned status
shotshelf cancel SESSION
shotshelf request REQUEST_UUID
shotshelf library list --limit 20 --offset 0
shotshelf library get LIBRARY_UUID
shotshelf library search 'pricing design' --limit 20
shotshelf video frames --file /absolute/movie.mp4 --times 0,1.5,3 --contact-sheet
```

`capabilities` is available even while the app is closed; it describes the CLI build. `doctor` checks the live app, mailbox, version, capture permission and whether recording/export is busy. Direct PNG capture requires macOS 14+. Window recording requires macOS 15+. Quality options: 540p, 720p (default), 1080p, original. Audio remains disabled.

## Scoped discovery and explicit capture

Filters are applied inside ShotShelf before titles leave the app. `--app` is an exact bundle ID; `--window-id` is numeric; `--title-contains` is case-insensitive. Filters combine with AND. Output contains only matched windows' ID, bundle ID, title and target token. Multiple matches have `selectionRequired: true`; explicitly choose one ID/token pair. No match returns an empty list. ShotShelf never chooses a window on your behalf. Bare `windows` now returns SCOPE_REQUIRED. At least one nonempty filter is mandatory; app plus title is recommended. This deliberately tightens the old broad-discovery behavior.

Discovery tokens expire after five minutes and on app restart. Capture and recording start require both ID and token. The start/stop command names and session workflow are preserved, with this stricter target-selection requirement. Immediately before and after capture, ShotShelf checks ID, process, application launch time, bundle ID, title and dimensions. A disappeared, changed, resized or expired target is rejected. There is an unavoidable OS race between checking a window and acquiring its pixels; identical-title content changes and same-title browser tab switches cannot be identified from window metadata. Do not treat a browser tab as a separate OS window. Make the intended tab active yourself, then rediscover its window. Capture does not activate other browser tabs or inspect browser contents.

Capture uses ScreenCaptureKit's desktop-independent window filter and native pixel scale, with window shadow and cursor excluded. Covering windows are excluded by that API. Keep the target open and unminimized; protected/system content may be unavailable or blank. There is no whole-display fallback. A successful response means the PNG was atomically written and decoded successfully, not that its semantic contents were verified. Inspect the resulting image before sharing.

Success includes `status: completed`, stable `captureID`, absolute `path`, `width`, `height`, `fileSize`, UTC `timestamp`, and the selected `target`. It also returns `libraryID` when import succeeds. PNGs and capture metadata live under `Captures/`; the normal library keeps its own copy and performs local OCR. OCR is asynchronous; check `ocrComplete` before relying on text. Repeated identical images can deduplicate to the same library ID while retaining distinct capture IDs. Library get uses `libraryID`, not `captureID`.

## Ownership, retries and jobs

Generate a UUID once per logical operation and pass `--request-id UUID`. Reuse exactly the same ID and arguments after an uncertain response. A UUID used for different arguments returns IDEMPOTENCY_CONFLICT. For mutating/processing commands (capture/start/stop/cancel/video), the server writes intent before executing, persists completed results, and returns the saved result on replay. Read-only queries are evaluated fresh and are not permanently logged; use fresh request IDs for polling. Concurrent duplicates return either the completed result or `status: running` with `jobID`; use `request UUID` to retrieve the eventual result. Receipt lookup propagates the original success/error and exit status; an asynchronous stop receipt is its original snapshot, so poll owned status for current export progress. Omit the option only when a new operation is intended. Request IDs are capability secrets: a holder can retrieve the corresponding result, including a start session token. Do not publish them.

Receipts for mutating/processing requests are retained under Automation/Requests across app restarts. Window discovery, library query results, doctor and status responses are not retained in that ledger. An incomplete receipt after restart returns APP_RESTARTED and is never automatically executed again. Completed still captures can be replayed across restarts. Recording start/stop/cancel receipts from another process instance return APP_RESTARTED because their ownership session is no longer active. Fresh discovery is required after restart. Intentionally deleting receipts removes their retry guarantee; back up the data folder and do not routinely purge receipts.

Start responds only after stream startup reports ready. Its random `session` token controls that recording and its export job. General status reveals only phase/readiness/busy, never the ownership token or recording path. `status --session TOKEN`, stop and cancel require ownership of the current recording. UI-started recordings cannot be stopped through this interface; a new manual recording invalidates prior ownership. This is capability isolation among cooperative agents, not security isolation from other processes running as the same macOS user with full access to the mailbox.

`stop --async` requests a stop and returns the recording job ID. Poll `status --session TOKEN` using fresh request IDs; `progress` is AVFoundation export progress from 0 to 1 and is meaningful during compression only. Phases are idle/capturing/stopping/compressing. Owned status includes running/completed/error/cancelled and a finished path or recording error. Synchronous stop waits up to 16 minutes. Doctor waits five seconds; other CLI calls wait 40 seconds. A CLI timeout does not cancel a request or a recording: inspect its request receipt and owned status first.

Cancel is explicit and recording-session scoped. It stops capture if needed, cancels compression, and preserves raw input under Recordings/Unfinished. Cancellation is a request, not proof that the native stream has already stopped; poll until idle. Partial MP4s are never published as successful outputs. If the app quits/crashes, ownership tokens and discovery tokens expire; inspect Unfinished for recovery. A force-quit can leave an unplayable raw movie. Library and frame commands are read/processing operations; frame jobs have no cancellation command in this version and continue after a client timeout. Retrieve their result with `request UUID`.

## Library and local video

Library list/get/search return exact IDs, original filenames, absolute image paths, dates, OCR text/completion, tags, notes and collection IDs/names. Listing defaults to 20 with a maximum of 100. Search matches the same local searchable text as the app. There are no agent edit/delete or automatic AI commands. Request library access only when the user intends to expose those records to the agent.

Video frames accepts an explicitly supplied local absolute path and 1–40 nonnegative timestamps within the duration. It decodes actual frames with AVFoundation and preserves orientation and dimensions. Each output includes requested and actual timestamps; a request exactly at duration selects a frame just before the end. Seeking may return an earlier decodable frame; always use `actualTimestamp` for labels. Out-of-range/nonfinite timestamps are rejected. Optional contact sheets use aspect-fit, labelled real frames; there is no cropping, retouching, facial editing or thumbnail selection by AI. The agent can inspect the images and the user chooses a thumbnail. Outputs are under Frames/REQUEST_UUID. Originals are untouched.

## Stable errors / exits

| Exit | Codes | Meaning |
|---|---|---|
| 2 | INVALID_ARGUMENT, IDEMPOTENCY_CONFLICT, TIMESTAMP_OUT_OF_RANGE, SCOPE_REQUIRED, REQUEST_REJECTED | Fix arguments or retry key |
| 3 | APP_NOT_INSTALLED, APP_NOT_RUNNING, VERSION_MISMATCH, LAUNCH_FAILED, LIBRARY_UNAVAILABLE | Fix installation/connection |
| 4 | AGENT_ACCESS_DISABLED, MAILBOX_INACCESSIBLE, SCREEN_PERMISSION_MISSING | Distinct local access vs macOS capture permissions |
| 5 | CAPTURE_IN_PROGRESS, DISCOVERY_REQUIRED, STALE_TARGET, TARGET_CHANGED, SESSION_NOT_OWNED, NOT_FOUND, UNSUPPORTED | Explicit action or target selection required |
| 6 | APP_UNRESPONSIVE, REQUEST_TIMEOUT, REQUEST_EXPIRED, APP_RESTARTED, CAPTURE_START_FAILED, EXPORT_TIMEOUT | Inspect state before retrying |
| 7 | CAPTURE_FAILED, OUTPUT_WRITE_FAILED, EXPORT_FAILED, CANCELLED, INVALID_VIDEO | Capture/processing did not complete |
| 1 | INTERNAL_ERROR | Unexpected failure; inspect message and state |

## Validation boundaries

`python3 tests/automation.py` runs the full transport against an isolated synthetic window backend. It discovers only the intended synthetic title, writes/decodes a 1280×720 PNG, exercises permissions, mismatch, unresponsive host, stale/changed targets, ambiguous candidates, concurrent retries, durable receipts and library IDs. Its PNG is visually inspectable in test-artifacts. It does **not** demonstrate OS-level window capture or prove Screen Recording permission.

`ShotShelf --recording-test` generates real local video, checks four MP4 modes, decode timestamps at zero/near-end/end, frame dimensions, labelled contact sheet output, cancelled export and invalid-source preservation. Live native capture/start/stop, covering-window exclusion, Retina scale on a real window, physical gestures and UI use require separate manual validation.
