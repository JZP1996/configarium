#!/bin/sh

set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
temporary_directory=$(mktemp -d)
trap 'rm -rf "$temporary_directory"' EXIT
trap 'exit 1' HUP INT TERM
unset ZDOTDIR
mkdir "$temporary_directory/dest"
: > "$temporary_directory/chezmoi.toml"
passed=0

pass() {
  passed=$((passed + 1))
  printf 'ok - %s\n' "$1"
}

render() {
  chezmoi -S "$root" -D "$temporary_directory/dest" -c "$temporary_directory/chezmoi.toml" \
    --persistent-state "$temporary_directory/state.db" execute-template \
    --override-data "{\"chezmoi\":{\"os\":\"$1\",\"arch\":\"$2\"}}" -f "$root/$3"
}

for platform in darwin/arm64 darwin/amd64 linux/amd64 windows/amd64; do
  os=${platform%/*}
  arch=${platform#*/}
  migrate="$temporary_directory/migrate-$os-$arch.sh"
  ignore="$temporary_directory/ignore"
  render "$os" "$arch" .chezmoiscripts/run_after_initialize.sh.tmpl > "$migrate"
  render "$os" "$arch" .chezmoiignore > "$ignore"
  if [ "$os" = windows ]; then
    [ ! -s "$migrate" ]
    grep -Fxq '.zsh' "$ignore"
    if grep -Fxq '.config/powershell' "$ignore"; then exit 1; fi
  else
    sh -n "$migrate"
    render "$os" "$arch" dot_zsh/functions/common.zsh.tmpl > "$temporary_directory/functions.zsh"
    zsh -n "$temporary_directory/functions.zsh"
    if grep -Fxq '.zsh' "$ignore"; then exit 1; fi
    grep -Fxq '.config/powershell' "$ignore"
    for template in run_after_powershell-profile.ps1.tmpl run_after_windows-terminal.ps1.tmpl; do
      [ -z "$(render "$os" "$arch" ".chezmoiscripts/$template")" ]
    done
  fi
  if [ "$os" = darwin ]; then
    if grep -Fxq '.config/ghostty' "$ignore"; then exit 1; fi
  else
    grep -Fxq '.config/ghostty' "$ignore"
  fi
  pass "render and ignore rules: $platform"
done
zsh -n "$root/dot_zsh/dot_zshrc.common"

MIGRATION_SCRIPT="$temporary_directory/migrate-linux-amd64.sh"
export MIGRATION_SCRIPT
home="$temporary_directory/home"
mkdir "$home"
profile="$home/.zshrc"
expected="$temporary_directory/expected"
output="$temporary_directory/output"

migrate() { HOME="$home" sh "$MIGRATION_SCRIPT"; }
unchanged() {
  cmp "$profile" "$expected"
  set -- "$profile".configarium-backup-*
  [ ! -e "$1" ]
}
rejected() {
  if migrate </dev/null > "$output" 2>&1; then
    printf 'unexpected successful migration: %s\n' "$1" >&2
    exit 1
  fi
  grep -Fq "$1" "$output"
  unchanged
}

migrate
cp "$profile" "$expected"
migrate
unchanged
[ "$(grep -c '^# BEGIN CONFIGARIUM$' "$profile")" -eq 1 ]
pass 'empty profile and repeated apply'

printf '%s\r\n' 'export TEST=keep' '[[ -f ~/.zsh/.zshrc.common ]] && source ~/.zsh/.zshrc.common' > "$profile"
migrate
grep -Fxq "export TEST=keep$(printf '\r')" "$profile"
[ "$(grep -c 'zshrc.common' "$profile")" -eq 1 ]
cp "$profile" "$expected"
migrate
unchanged
pass 'CRLF and legacy loader'

ZDOTDIR="$temporary_directory/other" migrate
grep -Fq '# BEGIN CONFIGARIUM' "$temporary_directory/other/.zshrc"
unchanged
pass 'ZDOTDIR'

for markers in '# END CONFIGARIUM\n# BEGIN CONFIGARIUM' '# BEGIN CONFIGARIUM' \
  '# BEGIN CONFIGARIUM\n# END CONFIGARIUM\n# BEGIN CONFIGARIUM\n# END CONFIGARIUM'; do
  printf '%b\n' "$markers" > "$profile"
  cp "$profile" "$expected"
  rejected 'invalid Configarium markers'
  pass 'invalid markers leave bytes alone'
done

# shellcheck disable=SC2016 # Literal profile content.
candidate='eval "$(mise activate zsh --shims)"'
for structure in 'if true; then|fi' 'for x in a; do|done' 'f() {|}' \
  'echo \\|' 'cat <<EOF|EOF' 'some_text="|"'; do
  start=${structure%|*}
  finish=${structure#*|}
  printf '%b\n%s\n%s\n' "$start" ':' "$finish" > "$profile"
  cp "$profile" "$expected"
  migrate
  head -n 3 "$profile" | cmp - "$expected"
  grep -Fq '# BEGIN CONFIGARIUM' "$profile"
  pass "complex profile without candidate: $start"

  printf '%b\n%s\n%s\n' "$start" "$candidate" "$finish" > "$profile"
  cp "$profile" "$expected"
  rejected 'at line 2 manually'
  pass "ambiguous candidate: $start"
done

printf '%s\n' '# BEGIN CONFIGARIUM' "$candidate" '# END CONFIGARIUM' 'export TEST=keep' > "$profile"
migrate </dev/null
grep -Fxq 'export TEST=keep' "$profile"
if grep -Fq "$candidate" "$profile"; then exit 1; fi
cp "$profile" "$expected"
migrate
unchanged
pass 'managed block replacement without confirmation'

# shellcheck disable=SC2016 # Literal profile content.
uv='export PATH="$(uv python dir --bin):$PATH"'
printf '%s\n' "$uv" > "$profile"
cp "$profile" "$expected"
rejected "1:$uv"
if printf 'y\n' | migrate > "$output" 2>&1; then exit 1; fi
unchanged
pass 'standalone uv and redirected confirmation'

# shellcheck disable=SC2016 # Literal profile content.
printf '%s\r\n' 'eval "$(brew shellenv zsh)"' 'export PATH="$HOME/.local/bin:$PATH"' \
  'eval "$(mise activate --shims zsh)"' 'eval "$(mise activate bash)"' "$candidate" \
  '' '# managed by the bootstrap' "$uv" 'eval "$(starship init zsh)"' > "$profile"
cp "$profile" "$expected"
rejected "8:$uv"
pass 'shims on both sides, Starship, and separated uv'

if [ "$(uname -s)" = Linux ] && command -v script >/dev/null 2>&1; then
  # shellcheck disable=SC2016 # Expanded inside the pseudo-terminal.
  migrate_tty() { HOME="$home" SHELL=/bin/sh script -qec 'sh "$MIGRATION_SCRIPT"' /dev/null; }
  if printf 'n\n' | migrate_tty > "$output"; then exit 1; fi
  grep -Fq 'was cancelled' "$output"
  unchanged
  pass 'TTY decline'
  if printf '\004' | migrate_tty > "$output"; then exit 1; fi
  grep -Fq 'was cancelled' "$output"
  unchanged
  pass 'TTY EOF'
  printf 'YeS\n' | migrate_tty > "$output"
  set -- "$profile".configarium-backup-*
  [ "$#" -eq 1 ] && cmp "$1" "$expected"
  grep -Fq 'brew shellenv zsh' "$profile"
  grep -Fq 'mise activate bash' "$profile"
  # shellcheck disable=SC2016 # Literal profile content.
  grep -Fq 'export PATH="$HOME/.local/bin:$PATH"' "$profile"
  if grep -Eq 'shims|starship init|uv python dir' "$profile"; then exit 1; fi
  cp "$profile" "$expected"
  migrate
  cmp "$profile" "$expected"
  pass 'TTY approval, byte-for-byte backup, and reapply'
else
  printf '%s\n' 'skip - Linux util-linux script is required for TTY cases'
fi

printf '%s Zsh migration checks passed.\n' "$passed"
