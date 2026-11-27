#!/bin/sh

set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
temporary_directory=$(mktemp -d)
trap 'rm -rf "$temporary_directory"' EXIT
trap 'exit 1' HUP INT TERM
unset ZDOTDIR
export HOME="$temporary_directory/home" XDG_CONFIG_HOME="$temporary_directory/config" GIT_CONFIG_NOSYSTEM=1
mkdir "$HOME" "$temporary_directory/dest"
: > "$temporary_directory/chezmoi.toml"
passed=0

pass() {
  passed=$((passed + 1))
  printf 'ok - %s: %s\n' "$shell" "$1"
}

ZSH_FUNCTIONS="$temporary_directory/functions.zsh"
PS_FUNCTIONS="$root/dot_config/powershell/functions.ps1"
ZSH_RUNNER="$temporary_directory/run.zsh"
PS_RUNNER="$temporary_directory/run.ps1"
export ZSH_FUNCTIONS PS_FUNCTIONS ZSH_RUNNER PS_RUNNER
chezmoi -S "$root" -D "$temporary_directory/dest" -c "$temporary_directory/chezmoi.toml" \
  --persistent-state "$temporary_directory/state.db" execute-template -f "$root/dot_zsh/functions/common.zsh.tmpl" > "$ZSH_FUNCTIONS"

cat > "$ZSH_RUNNER" <<'EOF'
source "$ZSH_FUNCTIONS"
action=$1
shift
case "$action" in
  sync) git_sync "$@" ;;
  flags) git_sync -v -d ;;
  clean) git_clean_branches "$@" ;;
  force|alias) git_clean_branches -y "$@" ;;
  update) mise_update ;;
esac
EOF
cat > "$PS_RUNNER" <<'EOF'
$ErrorView = 'NormalView'
$PSStyle.OutputRendering = 'PlainText'
. $env:PS_FUNCTIONS
if ($env:TEST_REPLY) {
    function Read-Host {
        param($Prompt, $ErrorAction)
        Write-Host $Prompt
        switch ($env:TEST_REPLY) {
            'EOF' { return }
            'empty' { '' }
            'host-error' { throw 'Read-Host unavailable' }
            default { $env:TEST_REPLY }
        }
    }
}
$action = $args[0]
$keep = @($args | Select-Object -Skip 1)
switch ($action) {
    'sync' { git_sync @keep }
    'flags' { git_sync -v -d }
    'clean' { git_clean_branches @keep }
    'force' { git_clean_branches -Force @keep }
    'alias' { git_clean_branches -y @keep }
    'update' { mise_update }
}
exit $LASTEXITCODE
EOF

run() {
  case "$shell" in
    zsh) zsh -f "$ZSH_RUNNER" "$@" ;;
    pwsh) pwsh -NoLogo -NoProfile -File "$PS_RUNNER" "$@" ;;
  esac
}

run_tty() {
  # shellcheck disable=SC2016 # Expanded inside the pseudo-terminal.
  case "$shell" in
    zsh) printf '%b' "$1" | SHELL=/bin/sh script -qec 'zsh -f -i -c '\''source "$ZSH_RUNNER" clean'\''' /dev/null ;;
    # PowerShell's ConsoleHost expects cursor-position replies from a real terminal.
    pwsh) TEST_REPLY="$2" SHELL=/bin/sh script -qec 'pwsh -NoLogo -NoProfile -File "$PS_RUNNER" clean' /dev/null </dev/null ;;
  esac
}

expect_status() {
  wanted=$1
  shift
  status=0
  "$@" > "$output" 2>&1 || status=$?
  if [ "$status" -ne "$wanted" ]; then
    cat "$output" >&2
    printf 'expected exit %s, got %s: %s\n' "$wanted" "$status" "$*" >&2
    exit 1
  fi
}

expect_output() { grep "$@" "$output" || { cat "$output" >&2; exit 1; }; }

commit() {
  git -c user.name=Configarium -c user.email=configarium@example.invalid -C "$first" commit -qm "$1" --allow-empty
}

refs() { git for-each-ref --sort=refname --format='%(refname:lstrip=2) %(objectname)' refs/heads/; }
unchanged() { refs > "$actual"; cmp "$actual" "$before"; }
remaining() {
  refs > "$actual"
  awk -v names="$*" '$1 != "" && index(" " names " ", " " $1 " ")' "$before" > "$expected"
  cmp "$actual" "$expected"
}
refill() {
  git branch -f master main
  git branch -f release/stable main
  git branch -f topic "$topic"
  refs > "$before"
}

stub="$temporary_directory/stub"
mkdir "$stub"
cat > "$stub/git" <<'EOF'
#!/bin/sh
printf '<%s>\n' "$@"
exit 34
EOF
cat > "$stub/mise" <<'EOF'
#!/bin/sh
printf '%s\n' "$*"
exit "${MISE_TEST_EXIT:-0}"
EOF
chmod +x "$stub/git" "$stub/mise"
original_path=$PATH
output="$temporary_directory/output"
before="$temporary_directory/before"
actual="$temporary_directory/actual"
expected="$temporary_directory/expected"
case_list=zsh
if command -v pwsh >/dev/null 2>&1; then
  case_list='zsh pwsh'
else
  printf '%s\n' 'skip - pwsh is not on PATH'
fi

for shell in $case_list; do
  remote="$temporary_directory/$shell-remote.git"
  first="$temporary_directory/$shell-first"
  second="$temporary_directory/$shell-second"
  git init -q --bare --initial-branch=main "$remote"
  git clone -q "$remote" "$first" 2> "$output"
  commit initial
  git -C "$first" push -q -u origin main
  git -C "$first" push -q origin main:obsolete
  git clone -q "$remote" "$second"
  cd "$second"
  git show-ref --verify --quiet refs/remotes/origin/obsolete
  commit upstream
  git -C "$first" push -q origin main :obsolete
  expect_status 0 run sync
  [ "$(git rev-parse HEAD)" = "$(git -C "$first" rev-parse HEAD)" ]
  if git show-ref --verify --quiet refs/remotes/origin/obsolete; then exit 1; fi
  pass 'sync pulls and prunes'

  git switch -qc active
  expect_status 1 run sync
  expect_output -iq 'no upstream'
  git -C "$first" switch -qc topic
  commit topic
  git -C "$first" push -q origin topic
  expect_status 0 run sync origin topic
  [ "$(git rev-parse HEAD)" = "$(git -C "$first" rev-parse topic)" ]
  if git rev-parse --verify --quiet '@{upstream}' >/dev/null; then exit 1; fi
  git switch -q main
  git branch -f active main
  git switch -q active
  topic=$(git rev-parse refs/remotes/origin/topic)
  pass 'no upstream and explicit remote/ref'

  PATH="$stub:$original_path" expect_status 34 run flags
  printf '%s\n' '<pull>' '<--prune>' '<-v>' '<-d>' > "$expected"
  cmp "$output" "$expected"
  pass 'native flags and exit status'

  git branch checked-out main
  git worktree add -q "$temporary_directory/$shell occupied worktree" checked-out
  git update-ref refs/remotes/origin/release/stable main
  git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/release/stable
  refill
  if git merge-base --is-ancestor topic main; then exit 1; fi
  expect_status 0 run force
  expect_output -q '^topic$'
  if grep -Eq '^(active|checked-out|main|master|release/stable)$' "$output"; then exit 1; fi
  remaining active checked-out main master release/stable
  pass 'default protection and worktrees; unmerged topic is deleted'

  refill
  expect_status 0 run alias topic topic
  printf '%s\n' 'Local branches to delete (including unmerged branches):' main master release/stable > "$expected"
  head -n 4 "$output" | cmp - "$expected"
  remaining active checked-out topic
  pass 'explicit protection replaces defaults and duplicate names are harmless'
  git branch main active
  refill

  for invalid in missing Topic '' -unknown; do
    expect_status 1 run force "$invalid"
    unchanged
  done
  pass 'all invalid keep arguments fail without deleting'

  expect_status 1 run clean </dev/null
  unchanged
  printf 'y\n' | expect_status 1 run clean
  unchanged
  pass 'EOF and piped y without a terminal'

  if [ "$(uname -s)" = Linux ] && command -v script >/dev/null 2>&1; then
    expect_status 1 run_tty 'n\n' n
    unchanged
    expect_status 1 run_tty '\n' empty
    unchanged
    expect_status 1 run_tty '\004' EOF
    unchanged
    if [ "$shell" = pwsh ]; then
      expect_status 1 run_tty '' host-error
      unchanged
    fi
    grep -Fq '[y/N]' "$output" || [ "$shell" = pwsh ]
    pass 'TTY decline, empty response and EOF'
    expect_status 0 run_tty 'YeS\n' YeS
    remaining active checked-out main master release/stable
    pass 'TTY confirmation'
  fi

  refill
  git symbolic-ref --delete refs/remotes/origin/HEAD
  expect_status 0 run force
  remaining active checked-out main master
  pass 'missing origin/HEAD'

  refs > "$before"
  expect_status 0 run clean </dev/null
  [ ! -s "$output" ]
  unchanged
  pass 'all branches protected; no prompt'

  git switch -q --detach main
  expect_status 1 run sync
  expect_output -qi 'detached'
  expect_status 0 run force
  expect_output -q '^active$'
  remaining checked-out main master
  pass 'detached HEAD is not treated as a checked-out branch'

  cd "$remote"
  git for-each-ref > "$before"
  expect_status 1 run force
  git for-each-ref > "$actual"
  cmp "$before" "$actual"
  cd "$temporary_directory"
  expect_status 1 run force
  expect_status 1 run sync
  expect_output -qi 'not in a Git repository'
  pass 'bare and non-repository calls fail'

  PATH="$stub:$original_path" MISE_TEST_EXIT=17 expect_status 17 run update
  printf '%s\n' 'upgrade --dry-run' > "$expected"
  cmp "$expected" "$output"
  PATH="$stub:$original_path" expect_status 0 run update
  printf '%s\n' 'upgrade --dry-run' 'upgrade --interactive' > "$expected"
  cmp "$expected" "$output"
  pass 'mise only enters interactive upgrade after successful dry run'
done

printf '%s shell function checks passed.\n' "$passed"
