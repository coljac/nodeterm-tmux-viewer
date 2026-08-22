#!/usr/bin/env bash
# Regression suite: drives the script against a throwaway tmux server and a fake
# nodeterm workspace, so nothing here can touch a real canvas session.
set -uo pipefail
SP="${1:-$(mktemp -d)}"
V="$(cd "$(dirname "$0")" && pwd)/nodeterm-tmux-viewer.sh"
fail=0
ok()  { echo "  PASS  $1"; }
bad() { echo "  FAIL  $1"; fail=1; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }

bash -n "$V" && ok "syntax"

# rebuild the fixture from scratch
rm -rf "$SP/fake"; mkdir -p "$SP/fake/node-terminal" "$SP/fake/projA/.nodeterm" "$SP/fake/projB/.nodeterm"
cat > "$SP/fake/node-terminal/workspace.json" <<EOF
{"entries":[{"id":"p1","name":"Alpha One","cwd":"$SP/fake/projA"},
            {"id":"p2","name":"beta","cwd":"$SP/fake/projB"},
            {"id":"p3","name":"gone","cwd":"$SP/fake/projA","closed":true}]}
EOF
cat > "$SP/fake/projA/.nodeterm/project.json" <<'EOF'
{"nodes":[{"id":"a1","data":{"kind":"terminal","title":"editor"}},
          {"id":"a2","data":{"kind":"terminal","agentId":"claude-x"}},
          {"id":"a3","data":{"kind":"terminal"}},
          {"id":"a4","data":{"kind":"note","title":"sticky"}}]}
EOF
echo '{"nodes":[{"id":"b1","data":{"kind":"terminal","title":"server"}}]}' > "$SP/fake/projB/.nodeterm/project.json"
export NODETERM_TMUX_SOCKET=ntviewtest NODETERM_SUPPORT_DIR="$SP/fake/node-terminal"
tmux -L ntviewtest kill-server 2>/dev/null
for n in a1 a2 a3 b1; do tmux -L ntviewtest new-session -d -s "nt-$n" 'sleep 3000'; done

L="$($V)"
chk "closed project hidden"  "$(grep -c gone <<<"$L")" "0"
chk "note node not counted"  "$(awk '$1=="Alpha"{print $3}' <<<"$L")" "3"
chk "no view yet"            "$(awk '$1=="beta"{print $4}' <<<"$L")" "-"
chk "listing builds nothing" "$(tmux -L ntviewtest list-sessions -F '#{session_name}' | grep -c '^proj-')" "0"

$V -a >/dev/null
chk "views built"            "$(tmux -L ntviewtest list-sessions -F '#{session_name}' | grep -c '^proj-')" "2"
chk "no placeholder window"  "$(tmux -L ntviewtest list-windows -t '=proj-alpha-one' -F '#{window_name}' | grep -c '^\(zsh\|bash\|sh\)$')" "0"
chk "names: title"           "$(tmux -L ntviewtest list-windows -t '=proj-alpha-one' -F '#{window_name}' | grep -c '^editor$')" "1"
chk "names: agentId"         "$(tmux -L ntviewtest list-windows -t '=proj-alpha-one' -F '#{window_name}' | grep -c '^claude-x$')" "1"
chk "names: auto (command)"  "$(tmux -L ntviewtest list-windows -t '=proj-alpha-one' -F '#{window_name}' | grep -c '^sleep$')" "1"
chk "view prefix"            "$(tmux -L ntviewtest show-options -t proj-alpha-one -v prefix)" "C-Space"
chk "canvas prefix untouched" "$(tmux -L ntviewtest show-options -t nt-a1 -v prefix)" ""
chk "view status on"         "$(tmux -L ntviewtest show-options -t proj-alpha-one -v status)" "on"
chk "canvas status untouched" "$(tmux -L ntviewtest show-options -t nt-a1 -v status)" ""

before="$(tmux -L ntviewtest list-panes -a -F '#{pane_pid}' | sort -u | tr '\n' ' ')"
$V -a >/dev/null   # idempotent re-run
chk "idempotent windows"     "$(tmux -L ntviewtest list-windows -t '=proj-alpha-one' -F x | wc -l | tr -d ' ')" "3"
chk "idempotent pids"        "$(tmux -L ntviewtest list-panes -a -F '#{pane_pid}' | sort -u | tr '\n' ' ')" "$before"

python3 -c "
import json;p='$SP/fake/projA/.nodeterm/project.json';d=json.load(open(p))
d['nodes']=[n for n in d['nodes'] if n['id']!='a2'];json.dump(d,open(p,'w'))"
$V -a >/dev/null
chk "removed node unlinked"  "$(tmux -L ntviewtest list-windows -t '=proj-alpha-one' -F '#{window_name}' | grep -c claude-x)" "0"
chk "its nt-session survives" "$(tmux -L ntviewtest has-session -t '=nt-a2' 2>/dev/null && echo yes)" "yes"
chk "its pty survives"       "$(tmux -L ntviewtest list-panes -t '=nt-a2' -F '#{pane_dead}')" "0"
chk "nt-* all alive"         "$(tmux -L ntviewtest list-sessions -F '#{session_name}' | grep -c '^nt-')" "4"

chk "prefix flag"            "$($V -n --prefix C-q beta >/dev/null; tmux -L ntviewtest show-options -t proj-beta -v prefix)" "C-q"
chk "prefix pair"            "$($V -n --prefix 'C-q,C-b' beta >/dev/null; tmux -L ntviewtest show-options -t proj-beta -v prefix2)" "C-b"
chk "prefix none unsets"     "$($V -n --prefix none beta >/dev/null; tmux -L ntviewtest show-options -t proj-beta -v prefix)" ""
chk "prefix env"             "$(NODETERM_TMUX_PREFIX=M-z $V -n beta >/dev/null; tmux -L ntviewtest show-options -t proj-beta -v prefix)" "M-z"
chk "--plain"                "$($V -n --plain beta >/dev/null; tmux -L ntviewtest show-options -t proj-beta -v status)" "off"
chk "--status on"            "$($V --status on >/dev/null; tmux -L ntviewtest show-options -t proj-beta -v status)" "on"
chk "fuzzy match"            "$($V --dry-run alph | head -1 | grep -c proj-alpha-one)" "1"
$V --dry-run nosuch >/dev/null 2>&1; chk "unknown name exits 1" "$?" "1"

tmux -L ntviewtest kill-session -t '=nt-b1'; tmux -L ntviewtest kill-session -t '=proj-beta'
$V -n beta >/dev/null 2>&1; chk "dead project exits 1" "$?" "1"

tmux -L ntviewtest kill-server 2>/dev/null
echo; [ "$fail" = 0 ] && echo "ALL PASS" || echo "SOME FAILED"; exit $fail
