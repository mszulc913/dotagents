#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
home="$(mktemp -d)"
trap 'rm -rf "$home"' EXIT
export XDG_CONFIG_HOME="$home/.config"
runtime="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
fails=0

fail() {
  echo "FAIL $*"
  fails=$((fails + 1))
}

expect() {
  local want="$1" label="$2" got
  shift 2
  got="$(nono why --json --workdir "$home" "$@" 2>/dev/null | jq -r .status)" || got="error"
  [ "$got" = "$want" ] || fail "$label: got $got, expected $want"
}

"$repo/install.sh" nono -f -H "$home" >/dev/null

for file in "$XDG_CONFIG_HOME"/nono/profiles/*.json; do
  nono profile validate --strict "$file" >/dev/null 2>&1 || fail "invalid profile $(basename "$file")"
done

for profile in claude-nono maki-nono; do
  for overlay in none gpu-nono-base push-nono-base android-nono-base; do
    args=(--profile "$profile")
    [ "$overlay" = none ] || args+=(--extends "$overlay")
    label="$profile+$overlay"

    expect allowed "$label: write workdir" "${args[@]}" --path "$home" --op write
    for path in "$HOME/.config/nono" "$HOME/.local/bin" "$HOME/.config/systemd/user" \
      "$HOME/.zshrc" "$HOME/.bashrc" "$HOME/git" "$HOME/.cache" "$HOME/.npm" \
      "$HOME/.local/share/uv/python" "$HOME/.local/share/pnpm/store" "$HOME/.cargo/registry" \
      "$HOME/develop/flutter" "$HOME/.config/flutter" "$HOME/.pub-cache" \
      "$HOME/develop/android-sdk" "$HOME/.gradle"; do
      expect denied "$label: write $path" "${args[@]}" --path "$path" --op write
    done
    expect denied "$label: read ~/.ssh" "${args[@]}" --path "$HOME/.ssh" --op read
    expect denied "$label: read ~/.android" "${args[@]}" --path "$HOME/.android" --op read
    expect denied "$label: docker socket" "${args[@]}" --unix-socket /run/docker.sock
    expect denied "$label: session bus" "${args[@]}" --unix-socket "$runtime/bus"
    if [ -S "${SSH_AUTH_SOCK:-}" ]; then
      expect denied "$label: your ssh-agent" "${args[@]}" --unix-socket "$SSH_AUTH_SOCK"
    fi
    expect denied "$label: unlisted host" "${args[@]}" --host example.invalid
  done
done

[ "$fails" -eq 0 ] || exit 1
echo "policy: ok"
