#!/usr/bin/env bash
#
# nodeterm-tmux-viewer — build friendly per-project tmux sessions over nodeterm's
# per-node `nt-<id>` sessions, so you can attach from an SSH shell with named
# windows instead of a wall of `nt-term-<hash>` sessions.
#
# HOW IT WORKS
#   nodeterm runs one tmux session per canvas node on socket `-L node-terminal`,
#   named `nt-<nodeId>`. This script reads nodeterm's workspace/project JSON and,
#   for each OPEN project, ensures a session `proj-<slug>` exists on the SAME
#   socket, then `link-window`s each of the project's nodes into it under a human
#   name (node title -> agentId -> kind). link-window SHARES the same live pty,
#   so typing in the SSH view and typing on the canvas are the same terminal.
#
# SAFETY
#   - Only ever creates/kills sessions matching `proj-*`. It never kills `nt-*`
#     sessions (verified: killing a proj-* view leaves nt-* pids alive).
#   - Prunes gone nodes with `unlink-window` (drops the view copy only), never
#     `kill-window` (which would kill the shared pty).
#   - rename-window only changes the window *name*; nodeterm keys on the session
#     name, which is left untouched. (A manual rename also pins the name so the
#     running command's auto-rename won't clobber it.)
#   - Re-runnable / reconciling. Works on macOS bash 3.2 (no assoc arrays).
#
# USAGE
#   nodeterm-tmux-viewer               # LIST the open projects (changes nothing)
#   nodeterm-tmux-viewer NAME          # build/refresh NAME's view, then ATTACH to it
#   nodeterm-tmux-viewer -n NAME       # build/refresh, print the attach line, don't attach
#   nodeterm-tmux-viewer -a            # build/refresh every open project, don't attach
#   nodeterm-tmux-viewer --dry-run NAME  # show what it would link, change nothing
#   nodeterm-tmux-viewer --plain NAME  # build WITHOUT the status/tab bar
#   nodeterm-tmux-viewer --bottom NAME # stock-look bar: bottom, centred windows,
#                                      #   hostname left, date right, session colour
#   nodeterm-tmux-viewer --keys        # S-Left/S-Right switch windows (server-wide)
#   nodeterm-tmux-viewer --status on   # just toggle the tab bar on existing views
#   nodeterm-tmux-viewer --status off  # ...and off again (canvas never sees it)
#
# PREFIX KEY  (--prefix / $NODETERM_TMUX_PREFIX)
#   nodeterm starts its tmux server with `-f <userData>/tmux.conf`, so your own
#   ~/.tmux.conf is never read on this socket and the prefix there is stock C-b.
#   `prefix`/`prefix2` are per-SESSION options, though, so this script sets them on
#   the `proj-*` view sessions ONLY — exactly the same trick as the status bar. The
#   canvas keeps C-b; your SSH attach gets your key. Resolution order:
#     1. --prefix KEY[,KEY2]        (`default` = leave C-b alone, `none` = unset)
#     2. $NODETERM_TMUX_PREFIX
#     3. auto-detected from the last `set -g prefix <key>` in $TMUX_CONF,
#        ~/.tmux.conf or ~/.config/tmux/tmux.conf
#     4. tmux's C-b
#   The ONE server-wide thing it adds is `bind -T prefix <key> send-prefix`, so you
#   can type a literal <key> by pressing it twice. That is additive (it binds a key
#   nothing else uses) and harmless to the nt-* sessions, which stay on C-b.
#
# WINDOW DECORATION
#   A rebuild turns on a tab strip (window names) for the proj-* view sessions
#   ONLY: `--top` (default) is a compact strip above the terminal; `--bottom` is
#   a stock-look bar below it — centre-justified windows, hostname on the left,
#   date/time on the right, background coloured per project (polimap green,
#   work red, else blue) like a `set-hook` in ~/.tmux.conf, but set statically
#   per session. Window names come from the canvas node title, falling back to
#   the agent running in the node (claude/codex/... from $NODETERM_AGENT_ID,
#   deduped as claude, claude-2, ...). nodeterm's own nt-* sessions inherit the
#   global `status off` and are never given an override, so canvas terminals
#   stay clean. Because status is a per-SESSION option and the view is a
#   separate session from the ones the app attaches to, `--status on|off` flips
#   the bar at will with no effect on the canvas (it only toggles visibility —
#   position/style is whatever the last build chose). Use `--plain` to attach
#   bare. `--keys` adds S-Left/S-Right window switching; key tables are
#   server-wide, but prev/next are no-ops on the single-window canvas sessions.
#
#
set -euo pipefail

# The socket nodeterm's PtyManager uses (src/core/tmux-naming.ts: TMUX_SOCKET).
# Overridable so the test harness can drive a throwaway server.
SOCKET="${NODETERM_TMUX_SOCKET:-node-terminal}"
tm() { tmux -L "$SOCKET" "$@"; }

# The header comment IS the help text. Bounded by "first non-comment line" rather
# than a line number, so editing the header can't truncate it or leak code into it.
usage() { awk 'NR==1{next} !/^#/{exit} {sub(/^# ?/,""); print}' "$0"; }

# nodeterm's userData dir = Electron's app.getPath('userData'), which differs per
# platform. Pick the first candidate that actually holds a workspace.json.
find_support() {
  local c
  for c in "${NODETERM_SUPPORT_DIR:-}" \
           "${XDG_CONFIG_HOME:-$HOME/.config}/node-terminal" \
           "$HOME/.config/node-terminal" \
           "$HOME/Library/Application Support/node-terminal"; do
    [ -n "$c" ] && [ -f "$c/workspace.json" ] && { printf '%s\n' "$c"; return 0; }
  done
  return 1
}

# Last `set[-option] [flags] prefix <key>` in the user's OWN tmux config. Ignores
# comments, `prefix2`, and `bind -T prefix ...` (where `prefix` is a table name,
# not an option name — hence the $1 anchor).
detect_prefix() {
  local f
  for f in "${TMUX_CONF:-}" "$HOME/.tmux.conf" "${XDG_CONFIG_HOME:-$HOME/.config}/tmux/tmux.conf"; do
    [ -n "$f" ] && [ -f "$f" ] || continue
    awk '$1=="set"||$1=="set-option" { for(i=2;i<NF;i++) if($i=="prefix") p=$(i+1) } END{ if(p!="") print p }' "$f"
  done | tail -1
}

# Apply (on) or remove (off) the tab-bar decoration on ONE view session.
# Every option is set on the view session only; the nt-* sessions are never
# touched, so they keep inheriting the global `status off`.
#
# Two looks:
#   --top   (default) compact tab strip at the top of the terminal
#   --bottom          a stock ~/.tmux.conf-style bar: bottom, centre-justified
#                     windows, hostname left, date/time right — with the same
#                     session-colour trick as the user's set-hook (per-session,
#                     so no hook needed: polimap green, work red, else blue).
decorate() {
  local sess="$1" mode="$2"
  if [ "$mode" = off ]; then
    tm set-option -t "$sess" status off
    return
  fi
  tm set-option -t "$sess" status on
  if [ "$BOTTOM" = 1 ]; then
    local bg=colour25
    case "$sess" in
      *polimap*) bg=colour28 ;;
      *work*)    bg=colour88 ;;
    esac
    tm set-option -t "$sess" status-position bottom
    tm set-option -t "$sess" status-justify centre
    tm set-option -t "$sess" base-index 1        # both session options, like the
    tm set-option -t "$sess" pane-base-index 1   # user's ~/.tmux.conf
    tm set-option -t "$sess" status-bg "$bg"
    tm set-option -t "$sess" status-fg white
    tm set-option -t "$sess" status-left ' #[bg=colour17] #h #[default]#[fg=colour230,bold] #S '
    tm set-option -t "$sess" status-left-length 40
    tm set-option -t "$sess" status-right '#[fg=green][#[fg=blue]%d %h #[fg=white]%H:%M#[default]]'
    tm set-option -t "$sess" window-status-format '#[fg=cyan,dim]#I#[fg=blue]:#[default]#W#[fg=grey,dim]#F'
    tm set-option -t "$sess" window-status-current-format '#[bg=blue,fg=cyan,bold]#I#[bg=blue,fg=cyan]:#[fg=colour230]#W#[fg=dim]#F'
  else
    tm set-option -t "$sess" status-position top
    tm set-option -t "$sess" status-style 'bg=colour236,fg=colour250'
    tm set-option -t "$sess" status-left ' #[bold]#S #[nobold]#[fg=colour244]| '
    tm set-option -t "$sess" status-left-length 40
    tm set-option -t "$sess" window-status-format ' #I:#W '
    tm set-option -t "$sess" window-status-current-format '#[bg=colour24,fg=colour255,bold] #I:#W #[default]'
    tm set-option -t "$sess" status-right '#[fg=colour244]%H:%M '
  fi
}

# Home-style navigation keys. Key TABLES are server-wide in tmux (unlike
# prefix/status), so this is the one truly global touch — but prev/next cycle
# the CURRENT session's windows and every nt-* canvas session has exactly one
# window, so on the canvas these binds are no-ops.
apply_keys() {
  tm bind-key -n S-Left previous-window \; bind-key -n S-Right next-window
}

# Decorate, set the prefix, then either attach or print the attach line. Shared by
# the normal path and the "view exists but no node is open right now" path, so the
# two cannot drift on what an attach implies.
finish_session() {
  local sess="$1"
  if [ "$DECORATE" = 1 ]; then decorate "$sess" on; else decorate "$sess" off; fi
  apply_prefix "$sess" "$PREFIX"
  if [ "$ATTACH" = 1 ]; then
    case "$PREFIX" in
      ''|default|none) : ;;
      *) echo "    prefix:  $PREFIX  (canvas keeps C-b)" ;;
    esac
    echo "    attaching..."
    # A different tmux SERVER, so nesting is legitimate — tmux still refuses while
    # $TMUX is set, hence the unset.
    if [ -n "${TMUX:-}" ]; then exec env -u TMUX tmux -L "$SOCKET" attach -t "=$sess"; fi
    exec tmux -L "$SOCKET" attach -t "=$sess"
  fi
  echo "    attach:  tmux -L $SOCKET attach -t $sess"
}

# Per-SESSION prefix, so only the view sees it. See the PREFIX KEY note above.
apply_prefix() {
  local sess="$1" spec="$2" key second
  case "$spec" in
    ''|default) return 0 ;;
    none) tm set-option -t "$sess" -u prefix; tm set-option -t "$sess" -u prefix2; return 0 ;;
  esac
  key="${spec%%,*}"
  second="None"; [ "$spec" != "$key" ] && second="${spec#*,}"
  tm set-option -t "$sess" prefix "$key"
  tm set-option -t "$sess" prefix2 "$second"
  # The one server-wide touch: press <key> twice to send a literal <key>.
  tm bind-key -T prefix "$key" send-prefix 2>/dev/null || true
}

DRY=0
FILTER=""
DECORATE=1        # add the status/tab bar on rebuild
BOTTOM=0          # 1 = tab bar at the bottom (like a stock ~/.tmux.conf), else top
STATUS_ONLY=""    # "on" | "off" — just flip the bar on existing views, no rebuild
ATTACH=""         # "" = decide from args; 1 = attach after build; 0 = never
ALL=0             # rebuild every open project
LIST=0            # force the listing
KEYS=0            # install the S-Left/S-Right window navigation binds
PREFIX="${NODETERM_TMUX_PREFIX:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    -l|--list) LIST=1 ;;
    --dry-run) DRY=1 ;;
    -a|--all) ALL=1; ATTACH=0 ;;
    -n|--no-attach) ATTACH=0 ;;
    --plain|--no-status) DECORATE=0 ;;
    --bottom) BOTTOM=1 ;;
    --top) BOTTOM=0 ;;
    --keys) KEYS=1 ;;
    --status) shift; STATUS_ONLY="${1:-}";;
    --status=*) STATUS_ONLY="${1#--status=}";;
    --prefix) shift; PREFIX="${1:-}";;
    --prefix=*) PREFIX="${1#--prefix=}";;
    -h|--help) usage; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 1 ;;
    *) FILTER="$1" ;;
  esac
  shift
done

case "${STATUS_ONLY:-}" in ""|on|off) : ;; *) echo "--status takes 'on' or 'off'" >&2; exit 1 ;; esac
[ -z "$PREFIX" ] && PREFIX="$(detect_prefix || true)"

SUPPORT="$(find_support)" || {
  echo "nodeterm workspace.json not found. Looked in:" >&2
  echo "  \$NODETERM_SUPPORT_DIR, ~/.config/node-terminal, ~/Library/Application Support/node-terminal" >&2
  exit 1
}
WORKSPACE="$SUPPORT/workspace.json"
command -v python3 >/dev/null || { echo "python3 required" >&2; exit 1; }
command -v tmux >/dev/null || { echo "tmux required" >&2; exit 1; }

# Fast path: just flip the tab bar on existing proj-* views, no rebuild.
if [ -n "$STATUS_ONLY" ]; then
  found=0
  for sess in $(tm list-sessions -F '#{session_name}' 2>/dev/null | grep '^proj-' || true); do
    [ -n "$FILTER" ] && [ "$sess" != "proj-$FILTER" ] && [ "${sess#proj-}" != "$FILTER" ] && continue
    # Only flip the bar; leave position/styles as the last build left them.
    tm set-option -t "$sess" "status" "$STATUS_ONLY"
    echo "status $STATUS_ONLY: $sess"
    found=1
  done
  [ "$found" = 0 ] && echo "No proj-* view sessions found. Run 'nodeterm-tmux-viewer -a' to build them."
  exit 0
fi

# Live nt-<id> sessions, so we only link ones that actually exist right now.
LIVE_NT="$(tm list-sessions -F '#{session_name}' 2>/dev/null | grep '^nt-' || true)"
LIVE_VIEWS="$(tm list-sessions -F '#{session_name} #{session_attached}' 2>/dev/null | grep '^proj-' || true)"

# Plan lines, two record types:
#   P\t<slug>\t<projectName>\t<cwd>                  — one per open project
#   N\t<slug>\t<nodeId>\t<windowName>                — one per terminal node
plan() {
  python3 - "$WORKSPACE" <<'PY'
import json, os, sys, re
ws = json.load(open(sys.argv[1]))
def slug(s):
    s = re.sub(r'[^a-z0-9]+', '-', (s or '').lower()).strip('-'); return s or 'project'
def nodes_of(entry):
    proj = entry.get('project')
    if proj and proj.get('nodes'): return proj['nodes']
    cwd = entry.get('cwd')
    if cwd:
        pj = os.path.join(cwd, '.nodeterm', 'project.json')
        if os.path.isfile(pj):
            try: return json.load(open(pj)).get('nodes', [])
            except Exception: return []
    return []
for entry in ws.get('entries', []):
    if entry.get('closed'): continue
    name = entry.get('name') or 'project'; s = slug(name)
    print(f"P\t{s}\t{name}\t{entry.get('cwd') or ''}")
    for n in nodes_of(entry):
        data = n.get('data', {}) or {}
        if (data.get('kind') or n.get('kind') or 'terminal') != 'terminal': continue
        nid = n.get('id')
        if not nid: continue
        wname = data.get('title') or data.get('agentId') or ''
        wname = re.sub(r'\s+', '-', str(wname))[:24]
        # Empty name => let tmux auto-name the window by its running command.
        print(f"N\t{s}\t{nid}\t{wname}")
PY
}

PLAN="$(plan)"
[ -z "$PLAN" ] && { echo "No open projects in $WORKSPACE"; exit 0; }

is_live() { grep -qxF "nt-$1" <<<"$LIVE_NT"; }

# ── Resolve FILTER to exactly one project slug ────────────────────────────────
# Exact slug or exact name first; then a unique case-insensitive substring.
resolve() {
  local want="$1" hit
  hit="$(awk -F'\t' -v w="$want" '$1=="P" && ($2==w || $3==w){print $2}' <<<"$PLAN" | head -1)"
  [ -n "$hit" ] && { printf '%s\n' "$hit"; return 0; }
  hit="$(awk -F'\t' -v w="$(tr '[:upper:]' '[:lower:]' <<<"$want")" \
        '$1=="P" && (index(tolower($2),w) || index(tolower($3),w)){print $2}' <<<"$PLAN")"
  case "$(wc -l <<<"$hit")" in
    1) [ -n "$hit" ] && { printf '%s\n' "$hit"; return 0; } ;;
  esac
  if [ -n "$hit" ]; then
    echo "'$want' matches more than one project:" >&2
    # shellcheck disable=SC2001  # indenting EVERY line of a multi-line string; the
    # ${var//.../...} form would need an embedded newline literal and reads far worse.
    sed 's/^/  /' <<<"$hit" >&2
  else
    echo "No open project matches '$want'. Run 'nodeterm-tmux-viewer' to list them." >&2
  fi
  return 1
}

# ── LIST (the default with no args) ───────────────────────────────────────────
if [ "$LIST" = 1 ] || { [ -z "$FILTER" ] && [ "$ALL" = 0 ]; }; then
  printf '%-24s %6s %6s  %s\n' PROJECT NODES LIVE VIEW
  while IFS=$'\t' read -r _ s pname _cwd; do
    total=0; live=0
    while IFS=$'\t' read -r nid; do
      [ -z "$nid" ] && continue
      total=$((total + 1))
      if is_live "$nid"; then live=$((live + 1)); fi
    done < <(awk -F'\t' -v s="$s" '$1=="N" && $2==s{print $3}' <<<"$PLAN")
    view="-"
    att="$(awk -v v="proj-$s" '$1==v{print $2}' <<<"$LIVE_VIEWS")"
    if [ -n "$att" ]; then
      view="proj-$s"
      if [ "$att" != 0 ]; then view="$view (attached)"; fi
    fi
    printf '%-24s %6s %6s  %s\n' "$pname" "$total" "$live" "$view"
  done < <(grep '^P' <<<"$PLAN")
  echo
  echo "attach:  $(basename "$0") <project>"
  exit 0
fi

# ── BUILD (+ attach) ──────────────────────────────────────────────────────────
if [ -n "$FILTER" ]; then
  SLUGS="$(resolve "$FILTER")" || exit 1
  [ -z "$ATTACH" ] && ATTACH=1     # naming one project means "take me there"
else
  SLUGS="$(awk -F'\t' '$1=="P"{print $2}' <<<"$PLAN")"
  ATTACH=0
fi
[ "$DRY" = 1 ] && ATTACH=0
[ "$KEYS" = 1 ] && apply_keys
RC=0

for s in $SLUGS; do
  sess="proj-$s"
  pname="$(awk -F'\t' -v s="$s" '$1=="P" && $2==s{print $3; exit}' <<<"$PLAN")"
  echo "▸ $sess  ($pname)"

  created=0
  want_ids=""   # space-separated node ids we linked/kept
  seen_names="" # window names used this build, so agent fallbacks stay unique
  while IFS=$'\t' read -r nid wname; do
    [ -z "$nid" ] && continue
    if ! is_live "$nid"; then
      echo "    skip $nid — no live tmux session (node not open on canvas)"
      continue
    fi
    want_ids="$want_ids $nid"
    # No canvas title: fall back to the agent running in the node (nodeterm
    # exports NODETERM_AGENT_ID into each nt-* session's environment), then
    # dedupe — two claude nodes become "claude", "claude-2", ...
    if [ -z "$wname" ]; then
      wname="$(tm show-environment -t "nt-$nid" NODETERM_AGENT_ID 2>/dev/null | cut -d= -f2- || true)"
      if [ -n "$wname" ]; then
        case " $seen_names " in
          *" $wname "*)
            i=2
            while case " $seen_names " in *" $wname-$i "*) true ;; *) false ;; esac; do i=$((i + 1)); done
            wname="$wname-$i"
            ;;
        esac
        seen_names="$seen_names $wname"
      fi
    fi
    if [ "$DRY" = 1 ]; then echo "    link nt-$nid  as  '$wname'"; continue; fi

    if ! tm has-session -t "=$sess" 2>/dev/null; then
      tm new-session -d -s "$sess" -x 200 -y 50
      tm set-option -t "$sess" destroy-unattached off >/dev/null
      created=1
    fi
    win_id="$(tm list-windows -t "nt-$nid" -F '#{window_id}' | head -1)"
    tm list-windows -t "=$sess" -F '#{window_id}' | grep -qxF "$win_id" \
      || tm link-window -s "$win_id" -t "$sess:"
    if [ -n "$wname" ]; then
      tm rename-window -t "$win_id" "$wname"      # manual name (also pins it)
    else
      tm set-window-option -t "$win_id" automatic-rename on >/dev/null  # track command
    fi
  done < <(awk -F'\t' -v s="$s" '$1=="N" && $2==s{print $3"\t"$4}' <<<"$PLAN")

  [ "$DRY" = 1 ] && continue
  # Nothing live: an existing view may still hold usable windows (a node can be
  # closed on the canvas while its pane's process runs on), so show it rather than
  # prune it down to nothing — an empty session is one tmux would destroy.
  if [ -z "${want_ids// }" ]; then
    if tm has-session -t "=$sess" 2>/dev/null; then
      echo "    no node open on the canvas right now — leaving the existing view as-is"
      finish_session "$sess"
      continue
    fi
    echo "    nothing to link — open the project on the canvas first"
    RC=1
    continue
  fi

  # Kill the placeholder window created by new-session: the one linked ONLY into
  # this view (real windows are shared with an nt-* session).
  # The separator is a single SPACE and IFS is left at its default: a window id is
  # `@<n>` and the linked list is comma-separated session names, so neither field
  # can contain one. (An earlier version formatted with spaces but read with
  # IFS=$'\t', so `linked` was always empty — the placeholder was never killed and
  # the prune below silently did nothing.)
  if [ "$created" = 1 ]; then
    while read -r wid linked; do
      if [ "$linked" = "$sess" ]; then tm kill-window -t "$wid" 2>/dev/null || true; break; fi
    done < <(tm list-windows -t "=$sess" -F '#{window_id} #{window_linked_sessions_list}')
  fi

  # Prune windows for nodes no longer wanted — UNLINK only (never kill the pty).
  # A window linked ONLY to this view (no nt-* sibling) is a placeholder/orphan:
  # remove it (kill-window is safe — nothing else shares it).
  while read -r wid linked; do
    ntname="$(tr ',' '\n' <<<"$linked" | grep '^nt-' | head -1 || true)"
    if [ -z "$ntname" ]; then
      tm kill-window -t "$wid" 2>/dev/null || true
      continue
    fi
    nid="${ntname#nt-}"
    case " $want_ids " in *" $nid "*) : ;; *) tm unlink-window -t "$wid" 2>/dev/null || true ;; esac
  done < <(tm list-windows -t "=$sess" -F '#{window_id} #{window_linked_sessions_list}')

  finish_session "$sess"
done

exit "$RC"
