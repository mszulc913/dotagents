#!/usr/bin/env bash
set -euo pipefail

name="${0##*/}"
agent="${name%-nono}"
profile="$agent-nono"
state="${XDG_STATE_HOME:-$HOME/.local/state}"
tmp="$state/$profile-tmp"
log_dir="$state/nono/logs"
flutter_src="$HOME/develop/flutter"
flutter_copy="$HOME/.cache/dev-nono/flutter"
gradle_dists="$HOME/.cache/dev-nono/gradle/wrapper/dists"

die() {
  echo "$name: $*" >&2
  exit 1
}

check_maki_update() {
  local stamp="$state/nono/maki-update-check" current latest answer="" out
  if [ -n "$(find "$stamp" -mmin -1440 2>/dev/null)" ]; then
    return 0
  fi
  mkdir -p "$(dirname "$stamp")"
  touch "$stamp"
  current=$(maki --version 2>/dev/null | awk '{print $2}') || return 0
  [ -n "$current" ] || return 0
  latest=$(curl -fsSL https://api.github.com/repos/tontinton/maki/releases/latest \
    | jq -r '.tag_name' 2>/dev/null) || return 0
  [ -n "$latest" ] && [ "$latest" != "null" ] || return 0
  [ "${latest#v}" != "${current#v}" ] || return 0

  if [ -r /dev/tty ]; then
    read -r -p "$name: maki $current -> $latest on host. Update? [y/N] " answer </dev/tty || answer=""
  fi
  case "$answer" in
    y|Y|yes|YES) ;;
    *) return 0 ;;
  esac

  if out=$(curl -fsSL https://maki.sh/install.sh \
    | env -u GH_TOKEN -u GITHUB_TOKEN MAKI_INSTALL_DIR="$HOME/.local/bin" sh 2>&1); then
    echo "$name: maki updated to $latest on host"
  else
    echo "$name: maki update failed:" >&2
    printf '%s\n' "$out" >&2
  fi
}

# Staged outside the sandbox: a running sandbox can plant symlinks at the destination.
copy_into_sandbox() {
  local staging="$state/nono/copy.new"

  rm -rf "$staging" "$2"
  cp -a "$1" "$staging"
  mv -T "$staging" "$2"
}

sync_flutter() {
  local stamp="$state/nono/flutter-revision" revision

  revision="$(git -C "$flutter_src" rev-parse HEAD)" || die "cannot read the Flutter revision in $flutter_src"
  if [ -x "$flutter_copy/bin/flutter" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$revision" ]; then
    return 0
  fi
  echo "$name: copying $flutter_src to $flutter_copy" >&2
  copy_into_sandbox "$flutter_src" "$flutter_copy"
  printf '%s\n' "$revision" > "$stamp"
}

# The Gradle wrapper downloads its distribution before init scripts can set the proxy.
copy_gradle_dists() {
  local dist

  for dist in "$HOME/.gradle/wrapper/dists"/*; do
    if [ -d "$dist" ] && [ ! -e "$gradle_dists/${dist##*/}" ]; then
      copy_into_sandbox "$dist" "$gradle_dists/${dist##*/}"
    fi
  done
}

push=false
android=false
nono_args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --gpu) nono_args+=(--extends gpu-nono-base --allow-gpu) ;;
    --push) push=true; nono_args+=(--extends push-nono-base) ;;
    --android) android=true; nono_args+=(--extends android-nono-base) ;;
    --allow-all-domains) nono_args+=(--allow-domain '*') ;;
    *) break ;;
  esac
  shift
done

dirs=("$state/$profile" "$tmp" "$log_dir" "$HOME/.cache/dev-nono" "$HOME/.cache/chrome-devtools-mcp/chrome-profile")
case "$agent" in
  claude)
    dirs+=("$state/claude/locks")
    agent_args=(--dangerously-skip-permissions)
    ;;
  maki)
    agent_args=(--yolo)
    check_maki_update
    ;;
  *)
    echo "$name: unknown agent '$agent': install this script as claude-nono or maki-nono" >&2
    exit 2
    ;;
esac

if [ "$push" = true ]; then
  dirs+=("$state/nono-gh")
fi
if [ "$android" = true ]; then
  dirs+=("$gradle_dists")
fi

# nono skips profile grants for paths that do not exist, so create them first.
mkdir -m 700 -p "${dirs[@]}"
export TMPDIR="$tmp"

if [ "$android" = true ]; then
  copy_gradle_dists
  if [ -d "$flutter_src" ]; then
    sync_flutter
    export PATH="$flutter_copy/bin:$PATH"
  fi
fi

cwd_args=(--allow-cwd)
if ! preflight="$(nono run -s --profile "$profile" "${nono_args[@]}" --allow-cwd --dry-run -- true 2>&1)"; then
  case "$preflight" in
    *"deny-overlap is not enforceable"*)
      echo "$name: not granting '$PWD': it contains paths denied by the profile; run from a project directory to grant cwd access" >&2
      cwd_args=()
      ;;
    *)
      printf '%s\n' "$preflight" >&2
      exit 1
      ;;
  esac
fi

exec nono run --log-file "$log_dir/$profile.log" --profile "$profile" "${nono_args[@]}" "${cwd_args[@]}" -- "$agent" "${agent_args[@]}" "$@"
