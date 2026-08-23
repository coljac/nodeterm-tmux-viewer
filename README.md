# nodeterm-tmux-viewer

Attach to a [nodeterm](https://github.com/coljac/nodeterm) project's terminals from an SSH
shell, with named windows instead of a wall of `nt-term-<hash>` sessions.

```
$ nodeterm-tmux-viewer
PROJECT                   NODES   LIVE  VIEW
bhante_online                 3      3  -
polimap                       3      3  proj-polimap (attached)

attach:  nodeterm-tmux-viewer <project>

$ nodeterm-tmux-viewer polimap     # builds the view, then attaches
```

## How it works

nodeterm runs one tmux session per canvas node on socket `-L node-terminal`, named
`nt-<nodeId>`. This reads nodeterm's `workspace.json` (plus each project's
`.nodeterm/project.json`) and, for the project you name, ensures a session
`proj-<slug>` exists **on the same socket**, then `link-window`s each of that project's
nodes into it under a human name (node title → agentId → the running command).
Window names come from the canvas node title, falling back to the agent running
in the node (`claude`, `codex`, … via `$NODETERM_AGENT_ID`; duplicates become
`claude-2`, `claude-3`, …).

`link-window` *shares* the pty — typing in the SSH view and typing on the canvas are the
same terminal.

## Install

```sh
just install     # symlinks into ~/.local/bin
```

## Usage

| Command | What it does |
| --- | --- |
| `nodeterm-tmux-viewer` | List the open projects. Changes nothing. |
| `nodeterm-tmux-viewer NAME` | Build/refresh `NAME`'s view, then attach. |
| `nodeterm-tmux-viewer -n NAME` | Build/refresh, print the attach line, don't attach. |
| `nodeterm-tmux-viewer -a` | Build/refresh every open project. |
| `nodeterm-tmux-viewer --dry-run NAME` | Show what it would link. |
| `nodeterm-tmux-viewer --plain NAME` | Build without the status/tab bar. |
| `nodeterm-tmux-viewer --bottom NAME` | Stock-look bar: bottom, centred windows, hostname left, date right, per-project colour. |
| `nodeterm-tmux-viewer --keys` | Bind S-Left/S-Right to prev/next window (server-wide). |
| `nodeterm-tmux-viewer --status on\|off` | Toggle the tab bar on existing views. |

`NAME` matches the project name or its slug exactly, else a unique case-insensitive
substring — `poli` finds `polimap`.

## Your prefix key

nodeterm starts its tmux server with `-f <userData>/tmux.conf`, so **your `~/.tmux.conf`
is never read on that socket** and the prefix there is stock `C-b`.

`prefix`/`prefix2` are per-**session** options, though, so this sets them on the `proj-*`
view sessions only — the same trick it already uses for the status bar. The canvas keeps
`C-b`; your SSH attach gets your key. Resolution order:

1. `--prefix KEY[,KEY2]` — `default` leaves `C-b` alone, `none` unsets the override
2. `$NODETERM_TMUX_PREFIX`
3. auto-detected from the last `set -g prefix <key>` in `$TMUX_CONF`, `~/.tmux.conf`,
   or `~/.config/tmux/tmux.conf`
4. tmux's `C-b`

The one server-wide thing it adds is `bind -T prefix <key> send-prefix`, so you can type a
literal `<key>` by pressing it twice. That's additive (it binds a key nothing else uses)
and harmless to the `nt-*` sessions, which stay on `C-b`.

## Safety

- Only ever creates or kills sessions matching `proj-*`. It never kills an `nt-*` session.
- Prunes gone nodes with `unlink-window` (drops the view's copy), never `kill-window`
  (which would kill the shared pty).
- `rename-window` changes the window *name* only; nodeterm keys on the *session* name,
  which is left untouched.
- Re-runnable and reconciling. Works on macOS bash 3.2 (no associative arrays).

## Environment

| Variable | Purpose |
| --- | --- |
| `NODETERM_SUPPORT_DIR` | nodeterm's userData dir. Auto-detected: `~/.config/node-terminal` (Linux), `~/Library/Application Support/node-terminal` (macOS). |
| `NODETERM_TMUX_SOCKET` | tmux socket name. Defaults to `node-terminal`. |
| `NODETERM_TMUX_PREFIX` | Prefix key for the view sessions. |
