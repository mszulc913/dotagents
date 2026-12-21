#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTRUCTIONS_SRC="$REPO_DIR/AGENTS.md"
SKILLS_SRC="$REPO_DIR/skills"
SBX_SRC="$REPO_DIR/sandbox/sbx/maki"
NONO_SRC="$REPO_DIR/sandbox/nono"
MAKI_MCP_SRC="$REPO_DIR/config/maki/mcp.toml"
TARGET_NAMES=(skills mcp sbx nono)
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"

usage() {
  cat <<'USAGE'
Usage: install.sh [target...] [-f|--force] [-v|--verbose] [-H|--home <dir>] [-h|--help]

Targets:
  skills  links AGENTS.md and each skill into the claude, codex, pi, maki and
          opencode config folders; other skills there stay
  mcp     copies the Maki MCP config to ~/.config/maki/mcp.toml
  sbx     builds the maki sandbox image, sets the openrouter secret from
          $OPENROUTER_API_KEY, removes the existing maki sandboxes, and adds a
          maki-sbx alias sourced from ~/.zshrc. SBX_NO_CACHE=1 rebuilds all
          layers and upgrades maki.
  nono    copies the nono profiles, the claude-nono and maki-nono launchers and
          the nono-approval helper, links AGENTS.md and skills for the
          sandboxed Claude, and starts the nono-approval socket.
          The copies keep the sandbox from editing its own policy. The
          sandbox can write the cwd, not the rest of ~/git, and keeps its
          tool caches in ~/.cache/dev-nono.
          Launcher flags: --gpu (CUDA), --push, --android, --allow-all-domains.
          --push lets git push and gh use one GitHub token. Make a
          fine-grained token for only the repos the agent needs. Give it
          read and write access to Contents and Pull requests. Store it in
          the nono keystore:
            secret-tool store --label=nono service nono username github_token target default
          The proxy adds the token to requests to github.com and
          api.github.com, so the sandbox never sees it. Git uses HTTPS also
          for git@github.com: remotes. The sandbox has no SSH access, so it
          cannot push to other hosts. --android lets the sandbox read
          ~/develop/android-sdk and run an emulator with KVM. Its adb server
          uses port 5038 and its emulator ports 5580-5581. The sandbox cannot
          install SDK packages, so install them on the host. The launcher
          copies new Gradle distributions from ~/.gradle/wrapper/dists. A
          Gradle init script in ~/.cache/dev-nono/gradle/init.d gives Gradle
          the proxy settings of each session. If ~/develop/flutter exists,
          --android copies it to ~/.cache/dev-nono/flutter when its git
          revision changes and puts the copy first in PATH. The copy needs as
          much disk as the SDK. The sandbox cannot read or write the original.
          A host outside the allowlist opens a dialog: allow once, deny, or
          allow for the session.
  all     all of the above

Without a target, install.sh asks about each one; an empty answer installs it.

  -f, --force       Replace changed files without asking
  -v, --verbose     Also list items that are up to date
  -H, --home <dir>  Install into <dir> instead of $HOME
  -h, --help        Show this help

Without --force, install.sh asks before it replaces a file and shows the diff
of a copied file. An empty answer or no terminal keeps the file. A replaced
file moves to <dest>.bak.<timestamp> without its exec bit.

Exit status: 0 success, 1 error, 2 an existing file was kept.
USAGE
}

die() {
  echo "error: $*" >&2
  exit 1
}

die_usage() {
  echo "error: $*" >&2
  usage >&2
  exit 1
}

GROUP=""
DETAILS=""
BACKUP=""
CHANGED=0
UNCHANGED=0
KEPT=0
SKIPPED=0
FAILS=0
FAILED=false
DECLINED=false

begin_group() {
  GROUP="$1"
  DETAILS=""
  BACKUP=""
  CHANGED=0
  UNCHANGED=0
  KEPT=0
  SKIPPED=0
  FAILS=0
}

end_group() {
  local summary=""

  if [ "$CHANGED" -eq 0 ] && [ "$KEPT" -eq 0 ] && [ "$SKIPPED" -eq 0 ] && [ "$FAILS" -eq 0 ]; then
    echo "$GROUP: up to date"
  else
    [ "$CHANGED" -eq 0 ] || summary="$CHANGED changed"
    [ "$UNCHANGED" -eq 0 ] || summary="${summary:+$summary, }$UNCHANGED unchanged"
    [ "$KEPT" -eq 0 ] || summary="${summary:+$summary, }$KEPT kept"
    [ "$SKIPPED" -eq 0 ] || summary="${summary:+$summary, }$SKIPPED skipped"
    [ "$FAILS" -eq 0 ] || summary="${summary:+$summary, }$FAILS failed"
    echo "$GROUP: $summary"
  fi
  [ -z "$DETAILS" ] || printf '%s' "$DETAILS"
  [ "$FAILS" -eq 0 ] || FAILED=true
  [ "$KEPT" -eq 0 ] || DECLINED=true
}

short_path() {
  case "$1" in
    "$DEST_HOME") echo "~" ;;
    "$DEST_HOME"/*) echo "~${1#"$DEST_HOME"}" ;;
    *) echo "$1" ;;
  esac
}

detail_label() {
  if [ "$1" = "$GROUP" ]; then
    printf '%s' "$2"
  else
    printf '%s %s' "$1" "$2"
  fi
}

add_detail() {
  DETAILS="${DETAILS}  $(detail_label "$1" "$2"): $3"$'\n'
}

report_changed() {
  CHANGED=$((CHANGED + 1))
  add_detail "$1" "$2" "$3${BACKUP:+ (backup: $BACKUP)}"
  BACKUP=""
}

report_unchanged() {
  UNCHANGED=$((UNCHANGED + 1))
  [ "$VERBOSE" != true ] || add_detail "$1" "$2" "$3"
}

report_kept() {
  KEPT=$((KEPT + 1))
  add_detail "$1" "$2" "$3"
}

report_skipped() {
  SKIPPED=$((SKIPPED + 1))
  add_detail "$1" "$2" "$3"
}

report_failed() {
  FAILS=$((FAILS + 1))
  BACKUP=""
  echo "[$GROUP] $(detail_label "$1" "$2"): $3" >&2
}

ask() {
  local prompt="$1" default="$2" answer=""

  if { exec 3<>/dev/tty; } 2>/dev/null; then
    printf '%s ' "$prompt" >&3
    read -r answer <&3 || answer=""
    exec 3<&-
  fi
  case "${answer:-$default}" in
    y|Y|yes|YES) return 0 ;;
  esac
  return 1
}

show_diff() {
  { exec 3>/dev/tty; } 2>/dev/null || return 0
  diff -u -- "$1" "$2" >&3 || true
  exec 3>&-
}

describe_target() {
  case "$1" in
    skills) echo "AGENTS.md + skills for claude, codex, pi, maki and opencode" ;;
    mcp)    echo "Maki MCP config" ;;
    sbx)    echo "maki-sbx, maki in a Docker Sandboxes microVM" ;;
    nono)   echo "claude-nono and maki-nono, agents in a nono sandbox" ;;
  esac
}

TARGETS=()
add_target() {
  local target
  for target in "${TARGETS[@]}"; do
    [ "$target" != "$1" ] || return 0
  done
  TARGETS+=("$1")
}

FORCE=false
VERBOSE=false
DEST_HOME="$HOME"
while [ $# -gt 0 ]; do
  case "$1" in
    skills|mcp|sbx|nono) add_target "$1" ;;
    all)
      for target in "${TARGET_NAMES[@]}"; do
        add_target "$target"
      done
      ;;
    -f|--force) FORCE=true ;;
    -v|--verbose) VERBOSE=true ;;
    -H|--home)
      [ $# -ge 2 ] || die_usage "missing value for $1"
      DEST_HOME="$2"
      shift
      ;;
    --home=*) DEST_HOME="${1#--home=}" ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) die_usage "unknown option: $1" ;;
    *) die_usage "unexpected argument: $1" ;;
  esac
  shift
done
[ $# -eq 0 ] || die_usage "unexpected argument: $1"

[ -n "$DEST_HOME" ] || die_usage "--home needs a non-empty value"
[ -f "$INSTRUCTIONS_SRC" ] || die "$INSTRUCTIONS_SRC not found"
[ -d "$SKILLS_SRC" ] || die "$SKILLS_SRC not found"

if [ ${#TARGETS[@]} -eq 0 ]; then
  for target in "${TARGET_NAMES[@]}"; do
    if ask "Install $target ($(describe_target "$target"))? [Y/n]" y; then
      add_target "$target"
    fi
  done
fi
[ ${#TARGETS[@]} -gt 0 ] || { echo "nothing to install"; exit 0; }

for target in "${TARGETS[@]}"; do
  case "$target" in
    mcp)  [ -f "$MAKI_MCP_SRC" ] || die "$MAKI_MCP_SRC not found" ;;
    sbx)  [ -d "$SBX_SRC" ] || die "$SBX_SRC not found" ;;
    nono) [ -d "$NONO_SRC" ] || die "$NONO_SRC not found" ;;
  esac
done

mkdir -p "$DEST_HOME" || die "cannot create $DEST_HOME"
DEST_HOME="$(cd "$DEST_HOME" && pwd)" || die "cannot resolve $DEST_HOME"

path_exists() {
  [ -e "$1" ] || [ -L "$1" ]
}

is_current_link() {
  [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ]
}

confirm_replace() {
  local tool="$1" label="$2" dest="$3" src="${4:-}"

  [ "$FORCE" != true ] || return 0
  if [ -n "$src" ] && [ -f "$dest" ]; then
    show_diff "$dest" "$src"
  fi
  ask "[$GROUP] $(detail_label "$tool" "$label"): $(short_path "$dest") exists. Replace? [y/N]" n && return 0

  report_kept "$tool" "$label" "kept existing"
  return 1
}

clear_dest() {
  local dest="$1" backup="$1.bak.$TIMESTAMP" attempt=1

  BACKUP=""
  if [ -L "$dest" ]; then
    rm -f "$dest"
    return
  fi

  while path_exists "$backup"; do
    backup="$dest.bak.$TIMESTAMP-$attempt"
    attempt=$((attempt + 1))
  done

  mv "$dest" "$backup" || return 1
  [ -d "$backup" ] || chmod a-x "$backup" || return 1
  BACKUP="$(basename "$backup")"
}

replace_dest() {
  local tool="$1" label="$2" dest="$3" src="${4:-}"

  confirm_replace "$tool" "$label" "$dest" "$src" || return 1
  clear_dest "$dest" || {
    report_failed "$tool" "$label" "failed to replace $(short_path "$dest")"
    return 1
  }
}

install_link() {
  local tool="$1" label="$2" src="$3" dest="$4" action="linked"

  if is_current_link "$dest" "$src"; then
    report_unchanged "$tool" "$label" "already linked ($(short_path "$dest"))"
    return 0
  fi

  if path_exists "$dest"; then
    action="replaced"
    replace_dest "$tool" "$label" "$dest" || return 0
  fi

  mkdir -p "$(dirname "$dest")" && ln -s "$src" "$dest" || {
    report_failed "$tool" "$label" "failed to link $(short_path "$dest")"
    return 0
  }
  report_changed "$tool" "$label" "$action"
}

install_copy() {
  local tool="$1" label="$2" src="$3" dest="$4" mode="$5" action="installed"

  if [ -f "$dest" ] && ! [ -L "$dest" ] && cmp -s "$src" "$dest"; then
    report_unchanged "$tool" "$label" "already installed ($(short_path "$dest"))"
    return 0
  fi

  if path_exists "$dest"; then
    action="replaced"
    replace_dest "$tool" "$label" "$dest" "$src" || return 0
  fi

  mkdir -p "$(dirname "$dest")" && install -m "$mode" "$src" "$dest" || {
    report_failed "$tool" "$label" "failed to copy $(short_path "$dest")"
    return 0
  }
  report_changed "$tool" "$label" "$action"
}

install_generated() {
  local tool="$1" label="$2" content="$3" dest="$4" mode="$5" file

  file="$(mktemp)" || {
    report_failed "$tool" "$label" "failed to create a temp file"
    return 0
  }
  if printf '%s\n' "$content" > "$file"; then
    install_copy "$tool" "$label" "$file" "$dest" "$mode"
  else
    report_failed "$tool" "$label" "failed to render"
  fi
  rm -f "$file"
}

install_skills() {
  local tool="$1" dest="$2" entry

  if is_current_link "$dest" "$SKILLS_SRC"; then
    report_unchanged "$tool" skills "already linked ($(short_path "$dest"))"
    return 0
  fi

  if path_exists "$dest" && { [ ! -d "$dest" ] || [ -L "$dest" ]; }; then
    replace_dest "$tool" skills "$dest" || return 0
  fi

  mkdir -p "$dest" || {
    report_failed "$tool" skills "failed to create $(short_path "$dest")"
    return 0
  }

  for entry in "$SKILLS_SRC"/*; do
    [ -e "$entry" ] || continue
    install_link "$tool" "skills/$(basename "$entry")" "$entry" "$dest/$(basename "$entry")"
  done
}

install_tool() {
  local tool="$1" instructions_dest="$2" skills_dest="$3"
  install_link "$tool" instructions "$INSTRUCTIONS_SRC" "$instructions_dest"
  install_skills "$tool" "$skills_dest"
}

install_all_tools() {
  install_tool claude   "$DEST_HOME/.claude/CLAUDE.md"           "$DEST_HOME/.claude/skills"
  install_tool codex    "$DEST_HOME/.codex/AGENTS.md"            "$DEST_HOME/.codex/skills"
  install_tool pi       "$DEST_HOME/.pi/AGENTS.md"               "$DEST_HOME/.pi/agent/skills"
  install_tool maki     "$DEST_HOME/.config/maki/AGENTS.md"      "$DEST_HOME/.config/maki/skills"
  install_tool opencode "$DEST_HOME/.config/opencode/AGENTS.md"  "$DEST_HOME/.config/opencode/skills"
}

install_mcp() {
  install_copy mcp config "$MAKI_MCP_SRC" "$DEST_HOME/.config/maki/mcp.toml" 644
}

build_sbx() {
  command -v docker >/dev/null || {
    report_skipped sbx build "skipped: docker not found"
    return 0
  }
  command -v sbx >/dev/null || {
    report_skipped sbx build "skipped: sbx not found"
    return 0
  }

  local args=()
  [ -z "${SBX_NO_CACHE:-}" ] || args=(--no-cache)
  "$SBX_SRC/build.sh" "${args[@]}" || report_failed sbx build "failed"
}

set_sbx_secret() {
  command -v sbx >/dev/null || {
    report_skipped sbx secret "skipped: sbx not found"
    return 0
  }
  if sbx secret ls --global --service openrouter --json 2>/dev/null | grep -q '"scope": "global"'; then
    report_unchanged sbx secret "already set"
    return 0
  fi
  if [ -z "${OPENROUTER_API_KEY:-}" ]; then
    report_skipped sbx secret "skipped: OPENROUTER_API_KEY not set"
    return 0
  fi
  if printf '%s' "$OPENROUTER_API_KEY" | sbx secret set openrouter; then
    report_changed sbx secret "set"
  else
    report_failed sbx secret "failed"
  fi
}

remove_maki_sandboxes() {
  command -v sbx >/dev/null || return 0

  local names list
  names="$(sbx ls 2>/dev/null | awk '$2 == "maki" { print $1 }')"
  [ -n "$names" ] || return 0
  list="$(printf '%s' "$names" | tr '\n' ' ')"
  list="${list% }"

  if [ "$FORCE" != true ] && ! ask "[sbx] remove the maki sandboxes $list so they use the new image? [y/N]" n; then
    report_kept sbx sandboxes "kept $list"
    return 0
  fi
  if printf '%s\n' "$names" | xargs -r sbx rm --force >/dev/null; then
    report_changed sbx sandboxes "removed $list"
  else
    report_failed sbx sandboxes "some removals failed"
  fi
}

install_sbx_rc() {
  local alias_dest="$1" rc="$DEST_HOME/.zshrc"
  local source_line="source $alias_dest"

  if [ -f "$rc" ] && grep -qF "$source_line" "$rc"; then
    report_unchanged sbx zshrc "already sources the alias"
    return 0
  fi

  if [ -f "$rc" ]; then
    printf '\n# maki sandbox alias\n%s\n' "$source_line" >> "$rc" || {
      report_failed sbx zshrc "failed to update $(short_path "$rc")"
      return 0
    }
  else
    printf '%s\n' "$source_line" > "$rc" || {
      report_failed sbx zshrc "failed to write $(short_path "$rc")"
      return 0
    }
  fi
  report_changed sbx zshrc "source line added"
}

install_sbx() {
  local alias_dest="$DEST_HOME/.config/dotagents/maki-sbx.zsh"

  build_sbx
  set_sbx_secret
  install_generated sbx alias "alias maki-sbx='$SBX_SRC/run.sh'" "$alias_dest" 644
  install_sbx_rc "$alias_dest"
  remove_maki_sandboxes
}

install_approval_profile() {
  local runtime="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" content

  content="$(sed 's|\$XDG_RUNTIME_DIR|'"$runtime"'|g' "$NONO_SRC/approval-nono-base.json.in")" || {
    report_failed nono "profile approval-nono-base" "failed to render"
    return 0
  }
  install_generated nono "profile approval-nono-base" "$content" \
    "$DEST_HOME/.config/nono/profiles/approval-nono-base.json" 644
}

start_approval_socket() {
  local units_changed="$1" unit=nono-approval.socket

  if [ "$DEST_HOME" != "$HOME" ]; then
    report_skipped nono "approval socket" "skipped: systemd reads units only from \$HOME"
    return 0
  fi
  command -v systemctl >/dev/null || {
    report_skipped nono "approval socket" "skipped: systemctl not found"
    return 0
  }
  if [ "$units_changed" = false ] && systemctl --user is-enabled --quiet "$unit" 2>/dev/null \
    && systemctl --user is-active --quiet "$unit"; then
    report_unchanged nono "approval socket" "already running"
    return 0
  fi
  if systemctl --user daemon-reload &&
    systemctl --user enable --quiet "$unit" &&
    systemctl --user restart "$unit"; then
    report_changed nono "approval socket" "started"
  else
    report_failed nono "approval socket" "failed to start $unit"
  fi
}

install_approval() {
  local before units_changed=false unit

  install_copy nono "approval helper" "$NONO_SRC/nono-approval" "$DEST_HOME/.local/bin/nono-approval" 755
  before="$CHANGED"
  for unit in nono-approval.socket nono-approval@.service; do
    install_copy nono "unit $unit" "$NONO_SRC/$unit" "$DEST_HOME/.config/systemd/user/$unit" 644
  done
  [ "$CHANGED" -eq "$before" ] || units_changed=true
  start_approval_socket "$units_changed"
  install_approval_profile
}

install_nono() {
  local state="$DEST_HOME/.local/state" file agent

  for file in "$NONO_SRC"/*.json; do
    install_copy nono "profile $(basename "$file" .json)" "$file" \
      "$DEST_HOME/.config/nono/profiles/$(basename "$file")" 644
  done
  for agent in claude maki; do
    install_copy nono "launcher $agent-nono" "$NONO_SRC/run.sh" "$DEST_HOME/.local/bin/$agent-nono" 755
  done
  install_copy nono "gradle proxy" "$NONO_SRC/nono-proxy.gradle" \
    "$DEST_HOME/.cache/dev-nono/gradle/init.d/nono-proxy.gradle" 644
  install_approval

  install_tool claude-nono "$state/claude-nono/CLAUDE.md" "$state/claude-nono/skills"
}

for target in "${TARGETS[@]}"; do
  begin_group "$target"
  case "$target" in
    skills) install_all_tools ;;
    mcp)    install_mcp ;;
    sbx)    install_sbx ;;
    nono)   install_nono ;;
  esac
  end_group
done

[ "$FAILED" != true ] || exit 1
[ "$DECLINED" != true ] || exit 2
exit 0
