# Nodeterm tmux viewer

Works with the unadulterated tmux config for [nodeterm](https://github.com/eneskirca/nodeterm) canvases, allowing easier interaction from the terminal.

```
nodeterm-tmux-view — build friendly per-project tmux sessions over nodeterm's
per-node `nt-<id>` sessions, so you can attach from an SSH shell with named
windows instead of a wall of `nt-term-<hash>` sessions.

HOW IT WORKS
  nodeterm runs one tmux session per canvas node on socket `-L node-terminal`,
  named `nt-<nodeId>`. This script reads nodeterm's workspace/project JSON and,
  for each OPEN project, ensures a session `proj-<slug>` exists on the SAME
  socket, then `link-window`s each of the project's nodes into it under a human
  name (node title -> agentId -> kind). link-window SHARES the same live pty,
  so typing in the SSH view and typing on the canvas are the same terminal.

SAFETY
  - Only ever creates/kills sessions matching `proj-*`. It never kills `nt-*`
    sessions (verified: killing a proj-* view leaves nt-* pids alive).
  - Prunes gone nodes with `unlink-window` (drops the view copy only), never
    `kill-window` (which would kill the shared pty).
  - rename-window only changes the window *name*; nodeterm keys on the session
    name, which is left untouched. (A manual rename also pins the name so the
    running command's auto-rename won't clobber it.)
  - Re-runnable / reconciling. Works on macOS bash 3.2 (no assoc arrays).

USAGE
  nodeterm-tmux-view              # rebuild views for all open projects
  nodeterm-tmux-view -l           # show what it would do, change nothing
  nodeterm-tmux-view NAME         # only the project whose name/slug matches NAME
  nodeterm-tmux-view --plain      # rebuild WITHOUT the status/tab bar
  nodeterm-tmux-view --status on  # just toggle the tab bar on existing views
  nodeterm-tmux-view --status off # ...and off again (canvas never sees it)
  then:  tmux -L node-terminal attach -t proj-<slug>

WINDOW DECORATION
  A rebuild turns on a top tab strip (window names) for the proj-* view
  sessions ONLY. nodeterm's own nt-* sessions inherit the global `status off`
  and are never given an override, so the canvas terminals stay clean. Because
  status is a per-SESSION option and the view is a separate session from the
  ones the app attaches to, `--status on|off` flips the bar at will with no
  effect on the canvas. Use `--plain` if you'd rather attach bare.
```
