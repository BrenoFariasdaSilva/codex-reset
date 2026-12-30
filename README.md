# CodexReset

<img width="1280" height="258" alt="CodexReset red reset button logo" src="https://github.com/user-attachments/assets/766c58f1-5264-469b-b641-bfe8787caefa" />

**An app that keeps Codex on the job.**

CodexReset is a small macOS menu-bar companion for the **Codex** desktop app.
When a usage limit interrupts your work, it can send **Continue** or a custom
command to selected chats once usage is available again.

> Not an official OpenAI product. CodexReset is an independent, open-source
> utility that only talks to the local Codex app on your own machine.

---

| Overview | Settings |
| --- | --- |
| <img src="Resources/Screenshots/command.png" width="380" alt="Overview with a usage-limited chat selected automatically, another paused chat unchecked and Command set to Continue" /> | <img src="Resources/Screenshots/settings.png" width="380" alt="Settings with automatic selection enabled, Dark appearance and English selected" /> |

The checked chat can resume when quota is available. Turn off
**Automatically select usage-limited chats** in Settings to choose chats
yourself, or turn off **Auto-continue after usage resets** in Overview to
stop automatic sends.

<details>
<summary>Usage History and Log after a simulated reset</summary>

| Usage History | Log |
| --- | --- |
| <img src="Resources/Screenshots/history.png" width="380" alt="Usage History showing four five-hour windows and the next reset" /> | <img src="Resources/Screenshots/log.png" width="380" alt="Log showing a queued recovery, preflight and acceptance of a new turn by a mock server" /> |

</details>

*Screenshots use sample chats and simulated usage. No live messages were sent.*

## Why

When a Codex session hits its usage cap, Codex pauses the active conversation
and says something like:

> You've reached your usage limit. Upgrade your plan or top up to continue, or
> try again at 13:18.

You can return to each paused chat and type `Continue` yourself. If several
projects hit the same limit, you may have to repeat that step in every project.

**CodexReset does it for you.**

## Features

- **Menu-bar status** — see usage and the reset countdown when available.
  Open the panel for your plan and credit balance when Codex reports them.
- **Usage windows** — Overview shows the windows Codex reports for your plan.
  For example, a weekly limit can appear without a five-hour bar. If no windows
  are available, usage is unknown. Stale readings are marked while the app retries.
- **Usage-limited chats** — Overview lists unresolved interruptions with recovery
  metadata first, including those from before launch. **Other paused chats**
  lack details needed for automatic selection. Recovery hints reflect what
  Codex reported at failure and may already be out of date.
- **Auto-resume** — CodexReset checks quota and eligibility before sending your
  command. It skips active and completed conversations. Reported percentages
  remain visible when backend usage permission is unavailable, but overall
  availability stays unknown. Confirmed recovery also requires account identity.
- **All chats** — expand the list to select chats for future interruptions.
  Chats are grouped by project, excluding archived and subagent threads.
- **Double-click to jump** — opens the conversation in Codex via its deep link.
- **Usage History** — review observed five-hour windows, their start times,
  the next reset and usage at the time of recording.
- **Log** — check the activity log for connection and recovery events.
- **Pause detection** — the app looks for `usageLimitExceeded` failures and
  shows the recovery hint when available.
- **CLI mode** — `--query` prints usage, `--continue <thread_id>` resumes one
  thread from the terminal.

### Which chats are selected?

**Automatically select usage-limited chats** defaults to on in Settings, including
after an upgrade. Existing checks remain manual. Deselecting a chat, individually
or with **Deselect all**, opts out for that failed turn across refreshes and restarts.
A new interruption can be selected again. Manually checking a chat keeps it
selected for future interruptions, even with automatic selection off.

Disabling the preference removes only automatic checks. If a read fails, the last
list stays visible and automatic checks pause until the next successful refresh.
The separate **Auto-continue after usage resets** switch controls automatic sends.
If both switches are on, a newly discovered interruption can resume as soon as
available quota and eligibility are verified, including on launch.

### How auto-resume works

Automatic recovery requires a selected conversation whose **latest** turn failed with
`usageLimitExceeded`. Selection and interruption-scoped recovery outcomes survive relaunch.
Before each automatic send, CodexReset rechecks account ownership, local metadata,
the current turn, all reported quota constraints and the auto-continue switch.
A reset timestamp alone never permits submission.
Startup, wake and reconnect use the same reconciliation path.

The local app-server is the submission channel. Current CLIs expose an existing desktop
control socket through `app-server proxy`. If desktop control is unavailable,
CodexReset starts a private instance. Stored permissions and working directories are not overridden. The Log
reports waiting, preflight, confirmed acceptance, retry, failure and uncertain outcomes.
Acceptance confirms that Codex acknowledged a new turn. The task can still fail.

A request with an unknown outcome is **not automatically retried**, including after a
restart. Inspect the original conversation before continuing manually in the desktop app.
There is no documented atomic compare-and-start operation or idempotency key in the
inspected protocol, so concurrent external activity cannot provide an exactly-once guarantee.

Safe targeting requires account ownership (`creator_account_id` in state metadata and
`workspaceRouting.chatgptAccountId` in `account/read`), signed-in user ownership
(`creator_user_id` / `userId`), the latest rollout turn, and the
protocol's `canAcceptDirectInput` capability. Missing metadata or incompatible schemas defer
recovery rather than guessing, including a user change within the same workspace. Existing
interruption journal keys are retained so upgrading does not replay accepted work. A private server may reject a thread owned by the desktop. Private turns that request
permission can remain pending. This app reports the request and never grants approval.
Live approval routing back to the desktop has not been verified.
GUI typing is disabled because the existing coordinate-based fallback cannot verify the
conversation, active turn or user draft. Accessibility permission alone does not make it safe.

**Continue Now** works even when automatic sending is off. It checks quota and
thread identity and can also resume manually selected idle conversations.
`--query` never dispatches. `--continue <thread_id>` targets only that
conversation without changing selection. With a private server, it stays running until
the accepted turn ends so that exiting does not kill the resumed task.

Compatibility investigation used desktop 26.1209.22210 (`ChatGPT.app`, bundle
`com.openai.codex`) and bundled CLI 0.177.1. That CLI marks the old `remote_control` feature
as removed, and the legacy control socket was absent locally. Enabling the legacy setting
or restarting the desktop app is not assumed to restore it. Live message delivery was not
used for testing. Synthetic SQLite, quota and protocol fixtures validate the recovery path.

## Requirements

- macOS 14+
- The [Codex desktop app](https://openai.com/codex/) (this is a companion, it
  doesn't bundle Codex itself)
- Swift 5.9 or later and the macOS 14 SDK or later. Install Xcode or the
  Command Line Tools for Xcode (`xcode-select --install`).

## Install & run

### Build

```bash
git clone https://github.com/BrenoFariasdaSilva/codex-reset.git
cd codex-reset
swift build -c release
```

### Use as a menu-bar app (recommended)

```bash
./make_app.sh
```

Open **CodexReset** from `/Applications` (or `~/Applications` if the system
folder isn't writable). Click the menu-bar item to open **Overview**, then
click the gear to open **Settings**. Choose **Language** → **English** to
follow these examples.

To start CodexReset now and at login, run the following instead of opening
it manually. This optional step installs a LaunchAgent for your user account.

```bash
./install_launchagent.sh
```

The panel shows Accessibility status and a shortcut to System Settings.
GUI submission is disabled even if you grant permission. Recovery never
enables desktop control or restarts Codex automatically.

### CLI only

Run these commands from the project directory after the release build.
The query prints usage and paused chats, including thread IDs and project
paths. Review the output before sharing it.

```bash
.build/release/CodexReset --query
```

To send your command to one chat, set `THREAD_ID` to its ID first. This
starts a real turn if accepted.

```bash
.build/release/CodexReset --continue "${THREAD_ID:?Set THREAD_ID to the target chat ID}"
```

## Configuration

| Control | Where to find it |
|---|---|
| Language | Settings → **Language** defaults to **System**. Choose **English** or Simplified Chinese to override it. |
| Appearance | Settings → **Appearance** follows macOS by default. **Light** and **Dark** take effect immediately and persist across launches. |
| Automatic selection | Settings → **Automatically select usage-limited chats** is on by default. Turn it off to select chats manually. |
| Chat list | Enable **Show all chats** in Settings to see **All chats** in Overview. Expand it to select conversations. |
| Automatic sending | Overview → **Auto-continue after usage resets** is on by default. Turn it off to keep your selections without sending automatically. |
| Command | In Overview, expand **Command** to edit the message. The built-in default follows the language (`Continue` in English). Custom text is preserved. |
| Manual sending | **Continue Now** attempts to resume selected chats immediately. |
| `remote_control` | The switch in Settings writes to `config.toml`. Restart Codex for changes to take effect on versions that support this feature. Newer versions may ignore it. |
| `CODEX_HOME` | Set this environment variable before launch to override the default Codex directory (`~/.codex`). |

## Privacy

CodexReset reads local Codex state and history databases in read-only mode
and communicates with the local Codex app-server. It has no separate account
or telemetry. Commands sent through Codex use your normal Codex connection.

## Building the .app icon

Replace `logo.png` and run `./make_app.sh` again. With Pillow installed,
`Resources/generate_icon.py` centers the logo on a transparent square canvas
and uses Lanczos scaling to create `Resources/AppIcon.icns`. The fallback uses
`sips` and works best with a square logo.

## Contributing / disclaimer

PRs and issues are welcome. This project was reverse-engineered from local
behavior and may break when Codex updates — please open an issue with the
error and version. Use at your own risk. Sending `Continue` automatically counts
toward your normal plan usage.

## License

[MIT](LICENSE) © 2026 BOYSO

### Recovery regression tests

```bash
swift test
swift build -c release
preview=$(mktemp -d) && INSTALL_DIR="$preview" ./make_app.sh
```

Create the packaging destination first. The script falls back to
`~/Applications` when the requested directory does not exist or is not writable.
The regression suite uses temporary synthetic databases and isolated preferences. It
does not resume installed conversations or require a real quota reset.
