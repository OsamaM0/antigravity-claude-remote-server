#!/usr/bin/env bash
# Installs the antigravity-claude-remote-server plugin (skills + rules) for Antigravity, and the
# `claude-task` and `agy-browser` commands.
#
#   curl -fsSL https://raw.githubusercontent.com/OsamaM0/antigravity-claude-remote-server/main/install.sh | bash
#   ./install.sh                     every project of this user (~/.gemini/config/plugins/)
#   ./install.sh --project DIR       one project only (DIR/.agents/plugins/, commit it to share with the team)
#   ./install.sh --no-commands       skip ~/.local/bin/claude-task and ~/.local/bin/agy-browser
#   ./install.sh --uninstall [--project DIR]
#
# Re-run to update: it pulls the latest version first. Nothing here needs root.
set -euo pipefail

NAME=antigravity-claude-remote-server
REPO=${AGY_PLUGIN_REPO:-https://github.com/OsamaM0/$NAME.git}
REF=${AGY_PLUGIN_REF:-main}
HOME_SRC=${AGY_PLUGIN_SRC:-$HOME/.local/share/$NAME}
BIN_DIR=${AGY_PLUGIN_BIN:-$HOME/.local/bin}
GLOBAL_DIR=$HOME/.gemini/config/plugins/$NAME

ok()   { printf '  ok   %s\n' "$*"; }
warn() { printf '  WARN %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

project=""; commands=1; uninstall=0
while [ $# -gt 0 ]; do
  case $1 in
    --project) project=${2:?--project needs a folder}; shift 2 ;;
    --no-commands) commands=0; shift ;;
    --uninstall) uninstall=1; shift ;;
    -h|--help) sed -n 2,12p "${BASH_SOURCE[0]:-$0}" 2>/dev/null || true; exit 0 ;;
    *) die "unknown option $1 (see --help)" ;;
  esac
done

# Where the plugin's files are: this checkout, or (curl | bash) a clone kept in ~/.local/share.
here=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "$(dirname "${BASH_SOURCE[0]}")/plugin.json" ]; then
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fi

if [ $uninstall = 1 ]; then
  if [ -n "$project" ]; then
    rm -rf "$project/.agents/plugins/$NAME" && ok "removed from $project/.agents/plugins/"
  else
    if command -v agy >/dev/null 2>&1 && agy plugin list 2>/dev/null | grep -q -- "- $NAME"; then
      agy plugin uninstall "$NAME" >/dev/null 2>&1 || true
    fi
    rm -rf "$GLOBAL_DIR"; ok "plugin removed from Antigravity"
    rm -f "$BIN_DIR/claude-task" "$BIN_DIR/agy-browser"; ok "commands removed"
    rm -rf "$HOME_SRC"
  fi
  exit 0
fi

command -v git >/dev/null || die "git is required"
if [ -z "$here" ]; then
  if [ -d "$HOME_SRC/.git" ]; then
    git -C "$HOME_SRC" fetch -q origin "$REF" && git -C "$HOME_SRC" checkout -q -B "$REF" FETCH_HEAD
  else
    rm -rf "$HOME_SRC"; mkdir -p "$(dirname "$HOME_SRC")"
    git clone -q --depth 1 --branch "$REF" "$REPO" "$HOME_SRC"
  fi
  src=$HOME_SRC
elif [ "$here" != "$HOME_SRC" ]; then
  # Keep a stable copy for the commands, so this checkout can be moved or deleted.
  rm -rf "$HOME_SRC"; mkdir -p "$(dirname "$HOME_SRC")"
  cp -a "$here" "$HOME_SRC"
  src=$HOME_SRC
else
  src=$here
fi
version=$(git -C "$src" rev-parse --short HEAD 2>/dev/null || echo local)
chmod +x "$src/skills/claude-build/scripts/claude-task.sh" "$src/skills/remote-headless-browser/scripts/agy-browser" 2>/dev/null || true

copy_plugin() {  # copy_plugin DEST: the plugin's own files, without git metadata, tests or this installer
  local dest=$1
  rm -rf "$dest"; mkdir -p "$dest"
  (cd "$src" && tar --exclude=.git --exclude=tests --exclude=install.sh -cf - .) | (cd "$dest" && tar -xf -)
}

if [ -n "$project" ]; then
  [ -d "$project" ] || die "no folder $project"
  copy_plugin "$project/.agents/plugins/$NAME"
  ok "plugin $version in $project/.agents/plugins/$NAME (commit it to share it with your team)"
else
  if command -v agy >/dev/null 2>&1; then
    if agy plugin list 2>/dev/null | grep -q -- "- $NAME"; then agy plugin uninstall "$NAME" >/dev/null 2>&1 || true; fi
    tmp=$(mktemp -d); copy_plugin "$tmp/$NAME"
    agy plugin install "$tmp/$NAME" >/dev/null || { rm -rf "$tmp"; die "agy plugin install failed (try: agy plugin validate $src)"; }
    rm -rf "$tmp"
  else
    copy_plugin "$GLOBAL_DIR"
    warn "agy (Antigravity CLI) not found: copied the plugin to $GLOBAL_DIR; the Antigravity IDE reads it from there"
  fi
  ok "plugin $version installed for every project (Antigravity: Additional options > Plugins)"
fi

if [ $commands = 1 ]; then
  mkdir -p "$BIN_DIR"
  printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$src/skills/claude-build/scripts/claude-task.sh" > "$BIN_DIR/claude-task"
  printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$src/skills/remote-headless-browser/scripts/agy-browser" > "$BIN_DIR/agy-browser"
  chmod 755 "$BIN_DIR/claude-task" "$BIN_DIR/agy-browser"
  ok "commands: $BIN_DIR/claude-task, $BIN_DIR/agy-browser"
  case ":$PATH:" in *":$BIN_DIR:"*) ;; *) warn "$BIN_DIR is not on your PATH: add it in ~/.profile" ;; esac
fi

# What the skills need; reported, never installed here (that would need root).
command -v jq >/dev/null || warn "jq is missing (claude-task needs it): sudo apt-get install -y jq"
if command -v claude >/dev/null || [ -x "$HOME/.local/bin/claude" ]; then ok "Claude Code CLI found (sign in once by running: claude)"
else warn "Claude Code CLI missing (claude-build needs it): curl -fsSL https://claude.ai/install.sh | bash"; fi
command -v google-chrome-stable >/dev/null || command -v google-chrome >/dev/null || command -v chromium >/dev/null ||
  command -v chromium-browser >/dev/null || warn "no Chrome/Chromium for /browser: sudo agy-browser install --user $(id -un)"
exit 0
