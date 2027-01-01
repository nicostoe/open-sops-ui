#!/usr/bin/env bash
# Opens a pull request that updates every dependency with a known
# vulnerability, or refreshes the one that is already open. Renovate can't do
# this: it only looks for vulnerabilities in direct dependencies, and most
# advisories concern packages that appear only in the lock files.
#
# Only Cargo.lock and package-lock.json change, within the version ranges the
# packages ask for. What can't be fixed that way is listed in the pull
# request or, when nothing can be fixed, in the output.
#
# The branch belongs to this script: it is rebuilt from the checked-out commit
# each time. Needs cargo-audit, npm, jq and gh (with GH_TOKEN).
#
# Usage: scripts/advisory-pr.sh
set -euo pipefail

cd "$(dirname "$0")/.."
branch="security/advisories"
title="fix(security): update dependencies with known vulnerabilities"
files=(Cargo.lock package-lock.json)
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Both audits exit with an error when they find something, so the check is
# whether they printed a report. (jq 1.6's -e accepts an empty file.)
has_report() { [ "$(jq 'has("vulnerabilities")' "$1")" = true ]; }
rust_report() {
  cargo audit --json >"$1" || true
  has_report "$1" || { echo "advisory-pr: cargo audit gave no report" >&2; exit 1; }
}
npm_report() {
  npm audit --json >"$1" || true
  has_report "$1" || { echo "advisory-pr: npm audit gave no report" >&2; exit 1; }
}
# One line per finding: "<id or severity> <package>", and how it reads in the PR.
rust_list() {
  jq -r '.vulnerabilities.list[]
    | "- `\(.package.name)` \(.package.version): [\(.advisory.id)](https://rustsec.org/advisories/\(.advisory.id))"' "$1" | sort -u
}
npm_list() {
  jq -r '.vulnerabilities[] | "- `\(.name)` (npm): \(.severity)"' "$1" | sort -u
}

rust_report "$work/rust.json"
npm_report "$work/npm.json"
{ rust_list "$work/rust.json"; npm_list "$work/npm.json"; } >"$work/before"
if [ ! -s "$work/before" ]; then
  echo "advisory-pr: no known vulnerabilities"
  exit 0
fi

while read -r package; do
  cargo update -p "$package" || echo "advisory-pr: skipped $package; an earlier update may have moved it" >&2
done < <(jq -r '.vulnerabilities.list[] | "\(.package.name)@\(.package.version)"' "$work/rust.json" | sort -u)
if [ -n "$(npm_list "$work/npm.json")" ]; then
  # Exits with an error when something is left over; the second audit tells.
  npm audit fix --package-lock-only --ignore-scripts || true
fi

rust_report "$work/rust-after.json"
npm_report "$work/npm-after.json"
{ rust_list "$work/rust-after.json"; npm_list "$work/npm-after.json"; } >"$work/left"
# A package can move and still be vulnerable, so compare without the version.
names() { sed -E 's/^(- `[^`]+`) [^ ]+: /\1 /' "$1"; }
names "$work/left" >"$work/left-names"
while IFS= read -r line; do
  printf '%s\n' "$line" | names /dev/stdin | grep -qxFf - "$work/left-names" || printf '%s\n' "$line"
done <"$work/before" >"$work/fixed"

if [ ! -s "$work/fixed" ]; then
  echo "advisory-pr: no compatible update fixes these yet:"
  cat "$work/left"
  exit 0
fi

{
  echo "The weekly audit found known vulnerabilities in dependencies. This updates the affected packages in the lock files."
  echo
  echo "**Fixed**"
  echo
  cat "$work/fixed"
  if [ -s "$work/left" ]; then
    echo
    echo "**Still open, because no compatible update fixes them**"
    echo
    cat "$work/left"
  fi
  echo
  echo "GitHub holds back the checks on pull requests a workflow opens: press **Approve workflows to run** to start them."
  echo
  echo "_Opened by the [Audit workflow](../actions/workflows/audit.yml)._"
} >"$work/body.md"

number="$(gh pr list --head "$branch" --state open --json number --jq '.[0].number // empty')"
if [ -n "$number" ] && git fetch -q origin "$branch" && git diff --quiet FETCH_HEAD -- "${files[@]}"; then
  echo "advisory-pr: pull request #$number already has these updates"
  exit 0
fi

git switch -q -C "$branch"
git add "${files[@]}"
git commit -q -m "$title"
git push -q --force origin "$branch"
if [ -n "$number" ]; then
  gh pr edit "$number" --body-file "$work/body.md"
else
  gh pr create --head "$branch" --base main --title "$title" --body-file "$work/body.md"
fi
