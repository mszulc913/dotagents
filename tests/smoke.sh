#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
home="$(mktemp -d)"
trap 'rm -rf "$home"' EXIT
profiles="$home/.config/nono/profiles"
bin="$home/.local/bin"
fails=0

fail() {
  echo "FAIL $*"
  fails=$((fails + 1))
}

# setsid drops the terminal, so every prompt takes its default answer.
expect_exit() {
  local want="$1" status=0
  shift
  setsid -w "$repo/install.sh" -H "$home" "$@" >/dev/null 2>&1 || status=$?
  [ "$status" -eq "$want" ] || fail "install.sh $*: exit $status, expected $want"
}

expect_exit 0 skills mcp nono
expect_exit 0 skills mcp nono

[ "$(ls "$bin")" = "$(printf '%s\n' claude-nono maki-nono nono-approval nono-ssh)" ] ||
  fail "unexpected files in ~/.local/bin: $(ls "$bin" | tr '\n' ' ')"
for file in "$profiles/dev-nono.json" "$bin/claude-nono" "$bin/nono-ssh"; do
  [ -f "$file" ] && [ ! -L "$file" ] || fail "$file is not a regular file"
done
[ "$(stat -c %a "$profiles/dev-nono.json")" = 644 ] || fail "profile mode is not 644"
[ "$(stat -c %a "$bin/claude-nono")" = 755 ] || fail "launcher mode is not 755"

echo '{}' > "$profiles/dev-nono.json"
expect_exit 2 nono
[ "$(cat "$profiles/dev-nono.json")" = '{}' ] || fail "a declined replacement changed the file"

echo 'stale' > "$bin/claude-nono"
expect_exit 0 nono -f
cmp -s "$repo/sandbox/nono/dev-nono.json" "$profiles/dev-nono.json" || fail "--force did not replace the profile"
backups=("$bin"/claude-nono.bak.*)
[ -f "${backups[0]}" ] || fail "--force made no backup"
[ ! -x "${backups[0]}" ] || fail "the backup of a launcher is executable"

rm -rf "$home/.config/maki"
touch "$home/.config/maki"
expect_exit 1 mcp

[ "$fails" -eq 0 ] || exit 1
echo "smoke: ok"
