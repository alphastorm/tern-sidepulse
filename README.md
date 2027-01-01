<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/logo.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/logo-light.svg">
  <img src="assets/logo-light.svg" alt="" width="72" height="72">
</picture>

# tern-sidepulse

**Your OMP sessions in Tern. On SidePulse.**

**Exercised on macOS 27.3.1 with Tern `1.0.8`, OMP `19.9.1`, agy `1.6.7`, and SidePulse revision `4fb9f1de` (oldest supported: `ad4a5217`).**

tern-sidepulse is a [Tern](https://stencil.so/tern) window plugin. It puts the [Oh My Pi](https://github.com/can1357/oh-my-pi) (OMP) and [Antigravity CLI](https://antigravity.google) (`agy`) sessions visible in your open Tern windows, including sessions on attached remote hosts, on [SidePulse](https://github.com/inteliwear/sidepulse) — one SidePulse row per session, named after its tab or pane: Tern supplies the window state, and SidePulse drives the LEDs and menu-bar status alongside your other monitored agents. The plugin never reads transcripts, submits prompts, approves actions, or changes window layouts.

<img src="docs/media/tern-sidepulse-demo.gif" alt="A stylized Tern window with two OMP panes beside SidePulse's eight-LED strip: one working pane shows the cyan roll; when the other pane asks a question SidePulse switches to waiting for input with a slow amber pulse; after both turns finish SidePulse shows completed in solid green, then the status clears to idle." width="900">

<sub>Synthetic illustration rendered from <a href="assets/demo.html">assets/demo.html</a>; not a capture and not LED evidence (<a href="docs/media/README.md">provenance</a> · <a href="docs/media/tern-sidepulse-demo.mp4">MP4</a>).</sub>

**[Get started](#install)** · **[What you see](#what-you-see)** · **[agy](#antigravity-agy)** · **[How it works](#how-it-works)** · **[Privacy](#privacy-and-hardening)** · **[Compatibility](docs/compatibility.md)** · **[Website](https://alphastorm.github.io/tern-sidepulse/)** · **[Changelog](CHANGELOG.md)**

[![CI][ci-badge]][ci]
[![Release][release-badge]][releases]
[![Tern baseline][tern-badge]][compatibility]
[![License][license-badge]][license]

[ci]: https://github.com/alphastorm/tern-sidepulse/actions/workflows/ci.yml
[ci-badge]: https://img.shields.io/github/actions/workflow/status/alphastorm/tern-sidepulse/ci.yml?branch=main&label=CI&color=1C232B&labelColor=0B0E11
[releases]: https://github.com/alphastorm/tern-sidepulse/releases
[release-badge]: https://img.shields.io/github/v/release/alphastorm/tern-sidepulse?filter=v*&label=release&color=70B3F7&labelColor=0B0E11
[compatibility]: docs/compatibility.md
[tern-badge]: https://img.shields.io/badge/Tern%20baseline-1.0.8-70B3F7?labelColor=0B0E11
[license]: LICENSE
[license-badge]: https://img.shields.io/github/license/alphastorm/tern-sidepulse?color=1C232B&labelColor=0B0E11

<sub><strong>Private by design:</strong> nothing listens on the network · eight fields read per agent row · no transcripts, prompts, or working directories · SidePulse reports carry salted scope hashes, never host keys or pane ids (<code>"labels": false</code> hides tab and pane titles too) · nothing installed on remote hosts</sub>

<sub>Community project; not affiliated with or endorsed by the Oh My Pi, Tern, or SidePulse maintainers.</sub>

</div>

## What you see

| Session in a visible Tern window | SidePulse row (`state` / mode) |
| --- | --- |
| Working | `working` (your configured working animation) |
| Waiting for input (an `ask`, an approval) | `blocked` / `waiting_for_input`; outranks `working` |
| A turn finished | `done` / `completed` for 15 s, unless the session resumes first |
| A turn failed | `error` / `blocked_error` for 30 s, unless the session resumes first |
| Open at the prompt | `idle` / `idle_ready` |
| Session ended: the agent exited, its block or tab closed, or the agent left a pane that stays open | `clear` marked `SessionClosed`: the row moves to SidePulse's recent sessions until its session timeout (60 min by default; SidePulse builds before 2026-11-18 remove it) |
| Host disconnected, plugin disabled, last window closed, or a block closed with `tern close` | `clear` (removes the row within about 20 s) |

Each session (`(host, pane)`) appears as its own row in SidePulse's **Agents** list, named after its user-given tab name or its pane title (`OMP in Tern` or `Antigravity in Tern` when unlabelled or when `"labels": false` is set in `config.json`; when a label contains `": "`, SidePulse displays the text before `": "` as the project). Any other agent you open as a Tern chat, such as Claude Code, gets a row the same way (`Agent in Tern` when unlabelled). Multiple Tern windows viewing the same session deduplicate into one row by highest-priority state and newest non-empty label, and at most 32 rows are sent (most urgent first).

## Antigravity (agy)

agy gets the same rows as OMP, whether it runs as a Tern chat or in its own terminal interface.

SidePulse can also watch agy through a hook it installs in agy. The hook only hears agy's turns and tools. While it reports agy, a row stays `working` when agy waits for an approval, when you stop a turn with Escape, and sometimes after a turn that used a subagent; a chat you close keeps its last state until SidePulse's session timeout; and every subagent gets a row of its own. Tern sees all of that correctly.

So that no session has two rows, this plugin leaves the agy sessions of this Mac to SidePulse's hook while the hook is on. To report agy from Tern instead, turn the hook off: add `"enabled": false` to the `sidepulse` group in `~/.gemini/config/hooks.json`.

```json
{
  "sidepulse": {
    "enabled": false
  }
}
```

Keep the rest of the group as it is. SidePulse then lists the integration as disabled in Antigravity, and its updates leave it off. Rows change over within seconds, except that an agy session that was already open keeps calling the hook until you restart it. `tern-sidepulse: doctor` shows a warning while sessions are being left to the hook.

- agy on an attached remote host is always reported from Tern: SidePulse's hook on this Mac never sees it.
- With the hook off, agy sessions outside Tern have no row. Neither have one-shot commands such as `agy -p` and `agy update`, nor a chat that goes on in agy's shared server after you close its window.
- Tern 1.0.8 and older tell plugins less about agy's own interface: only whether it is busy, and whether its pane has something you have not seen. There, an approval shows as waiting only if it opens while you look at another pane, and only until you look at it; otherwise the row stays `working`. A stopped turn reads as done, and changes can take 5 s. Tern's source after 1.0.8 passes on agy's exact state. agy as a Tern chat is exact on both.
- Tern 1.0.8 and older also give plugins a command as you typed it. If you start agy's own interface through a shell alias, begin its name with `agy` (`agyy`), or the session has no row. Tern's source after 1.0.8 recognizes agy under any name.

## Requirements

- macOS with Tern 0.9.12 or later (exercised versions are in [docs/compatibility.md](docs/compatibility.md)).
- SidePulse on the same Mac at a build that includes [inteliwear/sidepulse#72](https://github.com/inteliwear/sidepulse/pull/72) (merged 2026-11-10 as `ad4a5217`), installed or updated with `sidepulse update` on or after 2026-11-10 so the SidePulse service provides `program-status.sock`. Ended sessions move to SidePulse's recent sessions on builds installed on or after 2026-11-18; earlier `#72` builds remove them. For SidePulse builds before `#72`, use `tern-sidepulse` `0.1.0` (which reports one combined session).
- Python 3.10 or later at a known absolute path: Homebrew's `/opt/homebrew/bin/python3` or `/usr/local/bin/python3`, a versioned `python3.10`–`python3.14` in either prefix, the python.org framework's `python3`, or `/usr/bin/python3` only when the Command Line Tools provide it. Nothing is installed with `pip`.
- Remote hosts need nothing installed: no SidePulse, no helper, and no service.

## Install

Link a checkout for development (saving any file in the checkout reloads the plugin):

```sh
tern plugin link /absolute/path/to/tern-sidepulse
tern plugin reload tern-sidepulse
```

Or install a copy from the default branch:

```sh
tern plugin install github.com/alphastorm/tern-sidepulse
```

To pin a release, check out its tag and run `tern plugin install /path/to/checkout`. To update an installed copy, run `tern plugin install --force github.com/alphastorm/tern-sidepulse`; for a linked checkout, run `git pull`.

## Confirm it works

1. Wait about 5 s after installing or linking so the window registers and picks up any existing sessions (nothing needs restarting).
2. Open the Tern command palette and run `tern-sidepulse: doctor`. Expect a toast starting with `ok:` (`ok: 0 issue(s); an accepted report is not an LED check`). A toast starting with `warn:` or `error:` names a check that needs attention, such as `receiver` when SidePulse is stopped or predates `program-status.sock` (`sidepulse update`); `~/.local/state/tern-sidepulse/doctor.json` lists each check and its remedy.
3. Check SidePulse's **Agents** list in the menu-bar app (or run `sidepulse status` when running headless): each session in your open Tern windows appears as its own row from origin `Tern`, labelled by its tab or pane title (`OMP in Tern` or `Antigravity in Tern` when unlabelled or when `"labels": false` is set).

## Commands

From the Tern command palette:

| Command | Does |
| --- | --- |
| `tern-sidepulse: doctor` | Checks Python, the data and runtime directories, the coordinator, this window, and the SidePulse `program-status.sock` receiver (`receiver` check); shows a one-line toast and writes `~/.local/state/tern-sidepulse/doctor.json` |
| `tern-sidepulse: resync` | Re-registers this window and resends every current row to SidePulse |
| `tern-sidepulse: disable` | Persists the `disabled` latch file, drops every registered window, clears every row this plugin has shown on SidePulse, and stops the coordinator |
| `tern-sidepulse: enable` | Removes the `disabled` latch file; this window registers right away and other open windows on their next 5 s cycle |

The same operations, plus `status`, from a shell in the plugin directory with Python 3.10 or later:

```sh
python3 bridge.py status   --data-dir "$HOME/Library/Application Support/Tern/plugin-data/tern-sidepulse"
python3 bridge.py doctor   --data-dir "$HOME/Library/Application Support/Tern/plugin-data/tern-sidepulse"
python3 bridge.py disable  --data-dir "$HOME/Library/Application Support/Tern/plugin-data/tern-sidepulse"
python3 bridge.py enable   --data-dir "$HOME/Library/Application Support/Tern/plugin-data/tern-sidepulse"
```

Every CLI command prints one JSON object to stdout. An acknowledged report to SidePulse confirms local acceptance, not physical LED output.

## Configuration

To override Python discovery, SidePulse socket paths, or label delivery, create `config.json` in `$HOME/Library/Application Support/Tern/plugin-data/tern-sidepulse` (must be a regular file of at most 64 KiB, not a symlink; anything else is ignored):

```json
{
  "python": "/opt/homebrew/bin/python3.13",
  "program_sockets": ["/custom/path/program-status.sock"],
  "labels": false
}
```

- `python` sets the absolute path to a Python 3.10+ interpreter; reload the plugin (`tern plugin reload tern-sidepulse`) after changing it.
- `program_sockets` overrides SidePulse's default `program-status.sock` candidates in `$XDG_STATE_HOME/sidepulse/agent-monitor` and `~/.local/state/sidepulse/agent-monitor` (including SidePulse's `/tmp/sidepulse-status-<uid>/<sha256(path)[:16]>.sock` fallback when the socket path exceeds 96 bytes). For CLI and test launches, `TERN_SIDEPULSE_PROGRAM_SOCKETS` (`:`-separated) and `bridge.py coordinator --program-socket PATH` (repeatable) take precedence over `program_sockets`.
- `labels` defaults to `true`. Setting `"labels": false` stops sending tab and pane titles to SidePulse; every row then sends `"title": ""` and `"display_name": "OMP in Tern"` (`"Antigravity in Tern"` for agy, `"Agent in Tern"` for any other agent).

`program_sockets` and `labels` are read when the coordinator starts. A running coordinator keeps its startup setting until it exits: run `tern-sidepulse: disable` (which clears the rows and stops the coordinator) and then `tern-sidepulse: enable`; the next window snapshot starts a coordinator that reads the new setting.

## How it works

```mermaid
flowchart LR
    W1["Tern window 1<br/>window.luau"] -- register / snapshot --> C["coordinator<br/>(one per user)"]
    W2["Tern window 2<br/>window.luau"] -- register / snapshot --> C
    C -- program_status reports --> S["SidePulse service<br/>program-status.sock"]
```

- Each Tern window runs an *observer* (the per-window `window.luau` instance) that checks `cx.agents:list()` every 5 s and on `agent_state`, `agent_finished`, `pane_closed`, `session_ended`, and `budget` events (coalesced over 75 ms). On connected hosts it keeps the agents whose top surface role starts with `omp.` (OMP, and every agent Tern shows as a chat), tells them apart by the session name or chat surface Tern gives them, and finds agy's own interface in `cx.session:panes()` by its program and the status that program reports. It sends a complete snapshot (host key, pane id, agent, state, any 15 s completion or 30 s failure notice, and an optional tab or pane label) through `bridge.py` to the local coordinator socket. When it sees a session end (the agent exited, its block or tab closed, or the agent left a pane that stays open), it reports that pane as ended for 15 s.
- The first helper call spawns one background coordinator per user that holds a singleton lock, leaves this Mac's agy sessions to SidePulse's own hook while that hook is on (it checks `~/.gemini/config/hooks.json`), keeps one row per remaining session keyed by `(host, pane)` and deduplicated across windows in priority order (`blocked_error`, `waiting_for_input`, `working`, `completed`, `idle_ready`) with the newest non-empty label, and sends one `program_status` report per row (at most 32 rows, most urgent first) to SidePulse's `program-status.sock` receiver. Each row is addressed by a salted scope (`tern-sidepulse-<24 hex>`) and named by its tab or pane title (`OMP in Tern`, `Antigravity in Tern` or `Agent in Tern` when unlabelled or when `"labels": false` is set). Only changed rows are sent, active rows (`working`, `blocked`, `error`) are refreshed every 300 s, and withdrawn rows send `"state": "clear"`, marked with `"context": {"event_name": "SessionClosed"}` when a window reported that session as ended. Each window holds a 15 s *lease* (an expiry timer renewed by every complete snapshot); a closed window stops contributing when its lease expires, and the coordinator clears every shown scope and exits 5 s after the last lease ends (or after at most 60 s if SidePulse is unreachable).
- The plugin data directory (`$HOME/Library/Application Support/Tern/plugin-data/tern-sidepulse`) holds `identity.json` (whose `install_id` salts every scope hash), optional `config.json`, the `disabled` latch file, and `pycache/` for Python bytecode. The runtime directory (`~/.local/state/tern-sidepulse`) holds a write-ahead scope ledger (`program-scopes.json`, salted scope hashes only) written before a scope's first report and pruned when its clear is acknowledged; if a coordinator crashes, the next coordinator keeps those inherited scopes for one 15 s lease so still-open panes are overwritten in place and closed panes are cleared when the lease ends. Live observations stay in memory only, and the SidePulse wire contract is documented in [docs/compatibility.md](docs/compatibility.md).

## Privacy and hardening

The plugin reads `pane`, `state`, `kind`, `program`, `host`, `alive`, and `busy` from each `cx.agents:list()` row, and from `acp_session` only the agent's name before the colon, never the session id after it; `id`, `state`, `panes`, `kind`, `address`, and `name` from `cx.hosts:list()`; and `surface.role` and `surface.id` of each agent pane, plus `surface.title` where Tern shows the agent as a chat (there it is the agent's product name). Once per snapshot it calls `cx.session:panes()`: `pane`, `program`, `foreground_program`, `busy`, `alert`, and `status` find agy's own interface, and `tab` and `title` label sessions. When there is a session to label, it also reads `id` and `name` from `cx.session:tabs()`. The coordinator reads `~/.gemini/config/hooks.json` only to see whether SidePulse's hook group is on. Each session's pane is labelled with its user-given tab name (`TabInfo.name`) when non-blank, else the pane's own `PaneInfo.title` unless that is only the typed command line (`PaneInfo.running.line`, which can hold a prompt and is read for this comparison alone) (never `TabInfo.title`, which is whichever pane is focused in a split tab), cut to 256 bytes at a UTF-8 boundary in the window and sanitized in the coordinator (whitespace collapsed, control characters, lone surrogates, and private-use characters such as OMP's status glyph removed, trimmed, and capped at 96 characters). The plugin never reads working directories (`cwd`), model names, commands, prompts, assistant text, tool arguments, or transcript paths.

By default, sanitized labels are sent to SidePulse in each row's `program_status` report (`context.title`), and if you have configured a SidePulse relay or phone link, SidePulse forwards each row's latest update with `status.title` (cut to 192 bytes), `provider`, and `session_id` the same way it forwards Claude and Codex titles; with no relay or phone link configured, nothing leaves the Mac, and setting `"labels": false` in `config.json` stops sending labels to SidePulse altogether. When a session ends, its clear carries only `context.event_name` (`SessionClosed`); SidePulse then keeps that row's last label in its local recent-sessions list until its session timeout (the unlabelled name with `"labels": false`) and forwards a plain clear, so nothing new leaves the Mac. Host keys (`local`, or a remote host's `address`, else `name`, else `id:<n>`) never appear outside coordinator memory, and pane ids and host keys never leave the Mac: SidePulse scopes (`tern-sidepulse-<24 hex>`), `session_id`, and `program-scopes.json` hold only salted `sha256(install_id NUL host NUL pane)[:24]` hashes (local `status` and `doctor.json` list pane ids of active outcome notices). Labels and host keys never appear in `coordinator.log`, `doctor.json`, `bridge.py status` output, coordinator acknowledgements, or `program-scopes.json`, and a rejected report logs fixed text only, never SidePulse's error string (`status` and `doctor` report row counts — `rows` by mode, `rows_total`, `rows_labelled` — and allow-listed integer window diagnostic counters in `doctor.json`, including `label_tab`, `label_title`, `label_none`, `labels_unavailable`, `labels_dropped`, `host_fallback`, and `encode_failed`; `tests/test_privacy.py` and `tests/test_rows.py` pin this). Report a vulnerability privately through [SECURITY.md](SECURITY.md).

- **Private local files and sockets**: Nothing listens on the network. `~/.local/state/tern-sidepulse` (mode `0700`, ownership checked, symlinks refused) holds `coordinator.sock`, `coordinator.lock`, `coordinator.log`, `doctor.json`, and `program-scopes.json`; those files, `identity.json`, and `disabled` are written with mode `0600` under `umask 077`, and `coordinator.sock` is published by atomic rename after `listen(32)`, so a burst of clients up to the 32-connection cap waits for the coordinator instead of being refused.
- **Bounded requests and state**: Coordinator requests must be strict UTF-8 JSON (no `NaN`/`Infinity`, deep nesting rejected), capped at 1 MiB, EOF-framed within a 2 s read deadline, and answered within a 0.5 s write deadline across at most 32 concurrent connections; the window keeps each encoded snapshot under 192 KiB by dropping labels and retrying once (`labels_dropped`). State is capped at 64 windows, 512 panes per window, 256 registration tokens, and 32 delivered SidePulse rows, with printable window keys of at most 64 characters, host keys of at most 128 bytes in the window and 128 characters in the coordinator, and labels of at most 96 characters after sanitizing (a malformed label is dropped without rejecting the snapshot).
- **Isolated helper execution**: Helpers run as argument vectors (never through a shell) with `python3 -I -S -X pycache_prefix=<data>/pycache` and a 4 s timeout; running `python3 bridge.py …` from a shell sets `sys.dont_write_bytecode = True` so no `__pycache__` is written into the plugin directory. Failed helper calls back off at `500 * 2^n` ms (capped at 30 s), and interpreters below Python 3.10 (exit status 3, `python_too_old`) are skipped for the life of the window.

## Diagnostics

- `~/.local/state/tern-sidepulse/coordinator.log` (rotated to `coordinator.log.1` at 1 MiB) records lease expiries, enable/disable, delivery failures and recoveries, rejected reports, scopes inherited from a crashed coordinator, 5 s clock jumps, and errors, never payloads, labels, or host keys. When `$HOME` is so deep that the socket path plus its 11-byte bind suffix would exceed 100 bytes, the runtime directory falls back to `$TMPDIR/tern-sidepulse` and then `/tmp/tern-sidepulse-<uid>-<digest>`; `doctor` prints the active path.
- `~/.local/state/tern-sidepulse/doctor.json` holds the full JSON report from the last `doctor` run, and `program-scopes.json` lists the salted scope hashes currently registered with SidePulse.
- `sidepulse status` (or `sidepulse live`) shows SidePulse's own view of the current rows.
- Tern's log (`tern::plugin` target) emits one `warn`-level line when helper calls start failing (`tern-sidepulse helper failing`) and one when they recover (`tern-sidepulse helper recovered`).
- Linked-checkout reloads: Tern watches a linked plugin directory and reloads on every file change inside it, including `.git/`. If `core.fsmonitor` is enabled globally, run `git config --local core.fsmonitor false` in the checkout so Git commands do not reload the plugin.

## Uninstall

1. Run **tern-sidepulse: disable** from the Tern palette (or `python3 bridge.py disable --data-dir "$HOME/Library/Application Support/Tern/plugin-data/tern-sidepulse"`). This persists the `disabled` latch, drops every registered window, and clears the plugin's status on SidePulse so a late helper cannot restore an old state.
2. Unlink or remove the plugin: `tern plugin unlink tern-sidepulse` for a development link, or `tern plugin remove tern-sidepulse` for an installed copy.
3. The coordinator stops on its own once its rows are cleared: within about 2 s, or at once if SidePulse is not running (`pgrep -f "bridge.py coordinator"` checks whether it is still running). Rows it could not clear stay listed in `program-scopes.json` for the next coordinator.
4. Tern keeps the plugin data directory (`$HOME/Library/Application Support/Tern/plugin-data/tern-sidepulse`, containing `identity.json`, `disabled`, and `pycache/`), so a later reinstall starts disabled until you run **tern-sidepulse: enable**. For a clean slate, delete `~/.local/state/tern-sidepulse` (or the fallback runtime path reported by `doctor`) and the plugin data directory after step 3 completes.

## Known limitations

- **Brief turns**: Tern samples agent state, so a turn that fails or completes within about 1 s may not emit an in-progress sample; the 15 s completion or 30 s failure notice still appears.
- **Crashed coordinator with no later window**: SidePulse keeps `program_status` rows in memory, and its session timeout covers only its built-in integrations, so these rows never age out on their own ([inteliwear/sidepulse#72 comment](https://github.com/inteliwear/sidepulse/pull/72#issuecomment-6676920089)). If a coordinator crashes (`SIGKILL`) and no Tern window ever starts another coordinator, its rows stay in SidePulse until SidePulse restarts or another coordinator starts and clears the scopes recorded in `program-scopes.json`.
- **Sessions that end out of Tern's sight**: A block closed with `tern close` from a shell sends the window no event, so its row leaves with a plain clear and does not appear in SidePulse's recent sessions. Neither does a session whose host disconnects or whose last window closes. An agent typed into a shell is seen to exit on the next 5 s pass.
- **32-row cap**: SidePulse shares a 64-row table across all providers and evicts the least recently updated row, so `tern-sidepulse` sends at most 32 rows, ordered by urgency (`blocked_error`, `waiting_for_input`, `working`, `completed`, `idle_ready`).
- **Done rows after a SidePulse restart**: When SidePulse restarts, the coordinator resubmits every current row except `completed` (`done`) rows so an older turn does not read as a fresh completion; those rows go out again when their state changes.
- **Label refresh interval**: Labels are read on the 5 s reconciliation pass (without a title-event subscription), so tab and pane renames take up to 5 s to appear on SidePulse.
- **Remote hosts follow open windows**: Remote sessions are observed through the Tern window connected to that host; nothing polls a remote host after all windows close.
- **Startup and surface role changes**: An OMP pane counts while the role of its top Tern surface starts with `omp.`, which includes wrapped commands such as `env … omp` and OMP's own pages (rewind, for example) over the session. The role is re-read every 5 s, so an OMP session still starting is picked up on the next 5 s pass, and a pane that exits OMP drops out within 5 s.
- **Sleeping chats**: Tern puts idle chats to sleep by default (Settings › Agents › Hibernate idle panes). A sleeping chat keeps its row, also when the window or the plugin starts while it sleeps. The exception is a chat started through a wrapper such as `env … omp`: after such a start it gets its row back once its tab is shown or it wakes.

## Development

```sh
python3 -B -m unittest discover -s tests -t . -v   # -B keeps bytecode out of a linked checkout
luau-lsp analyze --definitions=types/tern.d.luau window.luau
```

`types/tern.d.luau` is the `tern plugin types` output from Tern 1.0.8; regenerate it when targeting a newer Tern release. When the `luau` CLI is on `PATH` (or `LUAU=/path/to/luau` is set; `TERN_SIDEPULSE_REQUIRE_LUAU=1` fails instead of skipping), `tests/test_luau_harness.py` runs `window.luau` headlessly against the test drives in `tests/luau/`. `tests/test_sidepulse_contract.py` runs against SidePulse's own `program_status` implementation from the installed SidePulse or from `SIDEPULSE_SRC=<sidepulse checkout>/src` (with `TERN_SIDEPULSE_REQUIRE_CONTRACT=1` to fail instead of skipping; CI runs it at `ad4a5217` and `4fb9f1de`), and `TERN_SIDEPULSE_SLOW_TESTS=1` includes the 20 s default-limits timing test in `tests/test_e2e.py`.

Artwork and demo media are rendered by `python3 scripts/render_assets.py` (requires headless Chrome, `ffmpeg` with `libx264`, and network access for the webfonts; `--check` compares the committed PNGs on the same machine; render from a checkout that is not `tern plugin link`ed, because Tern reloads the plugin on every file write). [docs/BRAND.md](docs/BRAND.md) is the brand spec, and `tests/test_site.py` keeps `README.md`, `plugin.toml`, `window.luau`, `site/`, and `.github/workflows/pages.yml` coherent.

## The OMP family

tern-sidepulse shares its presentation with four sibling projects:

- [OMP Session Gateway](https://github.com/carrythroughsystems/omp-session-gateway) — every live OMP session on one private page
- [OMP NInfer](https://github.com/alphastorm/omp-ninfer) — qualified local inference on an RTX GPU you own
- [OMP Oracle](https://github.com/alphastorm/omp-oracle) — send the hard question to ChatGPT or Grok and keep working
- [OMP Strata](https://github.com/alphastorm/omp-strata) — stock OMP on a stock, local Strata server

## License

MIT, see [LICENSE](LICENSE).
