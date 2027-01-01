#!/usr/bin/env bash
# Checks scripts/advisory-pr.sh in a throwaway repository with stand-ins for
# cargo, npm and gh: which packages it updates, what the pull request says,
# and that it opens one, refreshes it, or leaves it alone.
#
# Usage: scripts/test-advisory-pr.sh
set -euo pipefail

cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() { echo "advisory PR test failed: $*" >&2; exit 1; }

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null T="$work"

git init -q --bare "$work/remote.git"
git init -q -b main "$work/repo"
mkdir "$work/repo/scripts" "$work/bin"
cp scripts/advisory-pr.sh "$work/repo/scripts/"

# The stand-ins keep the lock file as "<package> <version>" lines. A package
# is vulnerable at version 1; "stuck" has no compatible fix.
cat >"$work/bin/cargo" <<'SH'
#!/usr/bin/env bash
if [ "$1" = audit ]; then
  [ -z "${BROKEN:-}" ] || { echo "no network" >&2; exit 1; }
  awk '$2 == 1' Cargo.lock | jq -Rn '{vulnerabilities: {list: [inputs | split(" ")
    | {advisory: {id: "RUSTSEC-\(.[0])"}, package: {name: .[0], version: .[1]}}]}}'
  ! grep -q ' 1$' Cargo.lock
else
  echo "$*" >>"$T/cargo.log"
  name="${3%@*}"
  [ "$name" = stuck ] || sed -i.bak "s/^$name 1$/$name ${FIXED:-2}/" Cargo.lock
  rm -f Cargo.lock.bak
fi
SH
cat >"$work/bin/npm" <<'SH'
#!/usr/bin/env bash
if [ "$2" = fix ]; then
  echo "$*" >>"$T/npm.log"
  echo '{}' >package-lock.json
elif grep -q bad package-lock.json; then
  echo '{"vulnerabilities": {"bad": {"name": "bad", "severity": "high"}}}'
  exit 1
else
  echo '{"vulnerabilities": {}}'
fi
SH
cat >"$work/bin/gh" <<'SH'
#!/usr/bin/env bash
if [ "$2" = list ]; then cat "$T/open" 2>/dev/null || true; exit 0; fi
echo "$2" >>"$T/gh.log"
while [ $# -gt 0 ]; do [ "$1" != --body-file ] || cp "$2" "$T/body.md"; shift; done
SH
chmod +x "$work"/bin/*
export PATH="$work/bin:$PATH"

cd "$work/repo"
git remote add origin "$work/remote.git"
start() { # <Cargo.lock> <package-lock.json>: main with these files
  git switch -q main 2>/dev/null || true
  printf '%b' "$1" >Cargo.lock
  echo "$2" >package-lock.json
  git add . && git commit -q --allow-empty -m main
  rm -f "$T"/*.log "$T/body.md"
}
calls() { cat "$T/gh.log" 2>/dev/null || true; }
branch() { git --git-dir="$work/remote.git" show "security/advisories:$1"; }

start 'fine 3\n' '{}'
scripts/advisory-pr.sh >/dev/null
[ -z "$(calls)" ] || fail "a pull request without vulnerabilities"

start 'stuck 1\n' '{}'
scripts/advisory-pr.sh >"$T/out"
grep -q 'RUSTSEC-stuck' "$T/out" || fail "an advisory without a fix isn't reported"
[ -z "$(calls)" ] || fail "a pull request without any fix"

start 'fine 3\nleak 1\nstuck 1\n' '{"bad": 1}'
scripts/advisory-pr.sh >/dev/null
[ "$(calls)" = create ] || fail "expected a new pull request, got '$(calls)'"
[ "$(branch Cargo.lock)" = $'fine 3\nleak 2\nstuck 1' ] || fail "wrong Cargo.lock: $(branch Cargo.lock)"
[ "$(branch package-lock.json)" = '{}' ] || fail "package-lock.json wasn't fixed"
! grep -q fine "$T/cargo.log" || fail "updated a package that isn't vulnerable"
grep -q -- --ignore-scripts "$T/npm.log" || fail "npm may run install scripts"
fixed="$(sed '/Still open/,$d' "$T/body.md")"
open="$(sed -n '/Still open/,$p' "$T/body.md")"
[[ "$fixed" == *RUSTSEC-leak* && "$fixed" == *'`bad` (npm)'* && "$fixed" != *stuck* ]] || fail "wrong list of fixes: $fixed"
[[ "$open" == *RUSTSEC-stuck* && "$open" != *leak* ]] || fail "wrong list of open advisories: $open"

echo 7 >"$T/open"
start 'fine 3\nleak 1\nstuck 1\n' '{"bad": 1}'
scripts/advisory-pr.sh >/dev/null
[ -z "$(calls)" ] || fail "touched a pull request that is up to date"

start 'fine 3\nleak 1\nstuck 1\n' '{"bad": 1}'
FIXED=3 scripts/advisory-pr.sh >/dev/null
[ "$(calls)" = edit ] || fail "expected the open pull request to be refreshed, got '$(calls)'"
[ "$(branch Cargo.lock)" = $'fine 3\nleak 3\nstuck 1' ] || fail "the open pull request kept the old update"

start 'leak 1\n' '{}'
! BROKEN=1 scripts/advisory-pr.sh >/dev/null 2>&1 || fail "a failed audit counted as no vulnerabilities"

echo "advisory PR: ok"
