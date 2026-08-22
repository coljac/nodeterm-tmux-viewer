bin := justfile_directory() / "nodeterm-tmux-viewer.sh"
dest := env_var('HOME') / ".local/bin/nodeterm-tmux-viewer"

# List the open nodeterm projects (the default)
default: list

# List the open nodeterm projects and their view sessions
list:
    @{{bin}}

# Build a project's view and attach to it:  just run polimap
run project:
    @{{bin}} {{project}}

# Build/refresh every open project's view without attaching
build:
    @{{bin}} -a

# Show what would be linked, change nothing:  just plan polimap
plan project:
    @{{bin}} --dry-run {{project}}

# Symlink into ~/.local/bin (on PATH) as `nodeterm-tmux-viewer`
install:
    @mkdir -p {{parent_directory(dest)}}
    @chmod +x {{bin}}
    @ln -sfn {{bin}} {{dest}}
    @echo "installed: {{dest}} -> {{bin}}"

# Remove the symlink
uninstall:
    @rm -f {{dest}} && echo "removed {{dest}}"

# Drop every proj-* view session. Never touches nodeterm's own nt-* sessions.
stop:
    #!/usr/bin/env bash
    set -euo pipefail
    sock="${NODETERM_TMUX_SOCKET:-node-terminal}"
    for s in $(tmux -L "$sock" list-sessions -F '#{session_name}' 2>/dev/null | grep '^proj-' || true); do
        tmux -L "$sock" kill-session -t "=$s" && echo "killed $s"
    done

# Shell-check the script (needs shellcheck)
check:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{justfile_directory()}}
    bash -n nodeterm-tmux-viewer.sh && bash -n test.sh && echo "syntax ok"
    # Prefer a system shellcheck; otherwise borrow one via uv (no install needed).
    if command -v shellcheck >/dev/null; then
        shellcheck nodeterm-tmux-viewer.sh test.sh && echo "shellcheck clean"
    elif command -v uvx >/dev/null; then
        uvx --from shellcheck-py shellcheck nodeterm-tmux-viewer.sh test.sh && echo "shellcheck clean"
    else
        echo "(no shellcheck and no uvx — lint skipped)"
    fi

# Run the regression suite (uses a throwaway tmux server + fake workspace)
test:
    @bash {{justfile_directory()}}/test.sh
