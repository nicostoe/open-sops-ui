#!/usr/bin/env bash
# Works out release versions from the tags alone; no file holds the version.
#
#   next-release.sh rc [patch|minor|major]
#       The next release candidate. The bump says what the version after the
#       latest stable release is: after v1.1.0, patch is 1.1.1, minor 1.2.0,
#       major 2.0.0. If candidates of that version (or a higher one) are
#       already out, it's their next number: v1.1.1-rc.1, then v1.1.1-rc.2,
#       ... Default: patch.
#   next-release.sh stable [patch|minor|major]
#       The next stable release, numbered the same way.
#       Both release the current commit.
#   next-release.sh dev
#       The version being worked on, for builds that aren't releases: the
#       version with a release candidate, or else the next patch. Without any release tags
#       (a shallow clone), the version in src-tauri/tauri.conf.json.
#
# Output: "<tag> <commit>" for rc and stable, "<version>" for dev.
# Only plain vX.Y.Z tags count as stable and vX.Y.Z-rc.N as candidates.
#
# Usage: scripts/next-release.sh rc|stable|dev [patch|minor|major]
#        (needs the tags: git fetch --tags)
set -euo pipefail

cd "$(dirname "$0")/.."
channel="${1:-}"
bump="${2:-patch}"
case "$channel" in rc | stable | dev) ;; *) echo "usage: next-release.sh rc|stable|dev [patch|minor|major]" >&2; exit 2 ;; esac
case "$bump" in patch | minor | major) ;; *) echo "next-release.sh: the bump is patch, minor or major, not '$bump'" >&2; exit 2 ;; esac

# Versions as "X Y Z", sorted, newest last.
by_version() { sort -t' ' -k1,1n -k2,2n -k3,3n; }
stables="$(git tag -l 'v*' | sed -n 's/^v\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.\([0-9][0-9]*\)$/\1 \2 \3/p' | by_version)"
candidates="$(git tag -l 'v*-rc.*' | sed -n 's/^v\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.\([0-9][0-9]*\)-rc\.\([0-9][0-9]*\)$/\1 \2 \3 \4/p')"

newer() { # newer "X Y Z" "X Y Z": is the first one higher?
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | by_version | tail -n 1)" = "$1" ]
}
dots() { tr ' ' . <<<"$1"; }

latest="$(tail -n 1 <<<"$stables")"
# The highest version with a candidate and no stable release yet, if any.
in_rc="$(cut -d' ' -f1-3 <<<"$candidates" | sed '/^$/d' | by_version | tail -n 1)"
if [ -n "$in_rc" ] && [ -n "$latest" ] && ! newer "$in_rc" "$latest"; then in_rc=""; fi

next_after() { # next_after "X Y Z" patch|minor|major
  local x y z
  read -r x y z <<<"$1"
  case "$2" in
    patch) echo "$x $y $((z + 1))" ;;
    minor) echo "$x $((y + 1)) 0" ;;
    major) echo "$((x + 1)) 0 0" ;;
  esac
}
last_rc() { # the highest candidate number of "X Y Z"
  { grep "^$1 " <<<"$candidates" || true; } | cut -d' ' -f4 | sort -n | tail -n 1
}

case "$channel" in
  dev)
    if [ -n "$in_rc" ]; then dots "$in_rc"
    elif [ -n "$latest" ]; then dots "$(next_after "$latest" patch)"
    else sed -n 's/^  "version": "\([0-9]*\.[0-9]*\.[0-9]*\)",$/\1/p' src-tauri/tauri.conf.json
    fi
    ;;
  rc | stable)
    target="$(next_after "${latest:-0 0 0}" "$bump")"
    # Candidates already go further: carry on with their version.
    if [ -n "$in_rc" ] && ! newer "$target" "$in_rc"; then target="$in_rc"; fi
    tag="v$(dots "$target")"
    if [ "$channel" = rc ]; then
      n="$(last_rc "$target")"
      tag="$tag-rc.$(( ${n:-0} + 1 ))"
    fi
    echo "$tag $(git rev-parse HEAD)"
    ;;
esac
