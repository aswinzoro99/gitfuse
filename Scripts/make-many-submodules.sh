#!/usr/bin/env bash
# Builds a large submodule project for speed tests, shaped like the owner's Flutter monorepo: a parent "app" whose
# packages/ folder holds N submodules, each its own repository with its own bare remote and a release branch named
# in .gitmodules (branch = release/12_nov).
#
# Usage: Scripts/make-many-submodules.sh [target-dir] [count]
#   target-dir defaults to ${TMPDIR:-/tmp}/gitfuse-many; count defaults to 78.
#
# Resulting state of <target>/work/app (on release/12_nov, clean):
#   - every package is on release/12_nov at the commit the parent records, except:
#   - every 5th package's remote has 2 newer commits on release/12_nov (Update submodules brings them in)
#   - every 7th package is detached at the recorded commit (Sync puts it back on its branch)
#   - package 3 has 1 modified file
#
# Like make-fixtures.sh: ignores the owner's git config, uses fixed dates, and only deletes a target it created.
set -euo pipefail

ROOT="${1:-${TMPDIR:-/tmp}/gitfuse-many}"
ROOT="${ROOT%/}"
COUNT="${2:-78}"
MARKER=".gitfuse-many-submodules"
BRANCH="release/12_nov"

if [[ -e "$ROOT" ]]; then
  if [[ ! -e "$ROOT/$MARKER" ]]; then
    echo "error: $ROOT exists and wasn't created by this script; refusing to delete it" >&2
    exit 1
  fi
  rm -rf "$ROOT"
fi
mkdir -p "$ROOT/remotes" "$ROOT/work"
touch "$ROOT/$MARKER"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@gitfuse.invalid
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@gitfuse.invalid
export GIT_AUTHOR_DATE="2026-11-01T09:00:00Z" GIT_COMMITTER_DATE="2026-11-01T09:00:00Z"

REMOTES="$ROOT/remotes"
SEED="$ROOT/seed"
mkdir -p "$SEED"

package_name() { printf "pkg_%02d" "$1"; }

# Each package: a bare remote with release/12_nov (3 commits, a few Dart files).
for i in $(seq 1 "$COUNT"); do
  name=$(package_name "$i")
  git init -q --bare -b "$BRANCH" "$REMOTES/$name.git"
  w="$SEED/$name"
  git init -q -b "$BRANCH" "$w"
  mkdir -p "$w/lib/src"
  for f in 1 2 3 4 5; do printf "class %s%d {}\n" "$name" "$f" > "$w/lib/src/file_$f.dart"; done
  printf "name: %s\n" "$name" > "$w/pubspec.yaml"
  git -C "$w" add -A && git -C "$w" commit -q -m "Create $name"
  printf "// v2\n" >> "$w/lib/src/file_1.dart"; git -C "$w" commit -qam "Second"
  printf "// v3\n" >> "$w/lib/src/file_2.dart"; git -C "$w" commit -qam "Third"
  git -C "$w" remote add origin "$REMOTES/$name.git"
  git -C "$w" push -q origin "$BRANCH"
done

# The parent: packages/<name> for each, following release/12_nov.
git init -q --bare -b "$BRANCH" "$REMOTES/app.git"
P="$SEED/app"
git init -q -b "$BRANCH" "$P"
printf "name: app\n" > "$P/pubspec.yaml"
git -C "$P" add pubspec.yaml && git -C "$P" commit -q -m "Create app"
for i in $(seq 1 "$COUNT"); do
  name=$(package_name "$i")
  git -C "$P" submodule add -q -b "$BRANCH" "$REMOTES/$name.git" "packages/$name"
done
git -C "$P" commit -q -m "Add $COUNT packages"
git -C "$P" remote add origin "$REMOTES/app.git"
git -C "$P" push -q origin "$BRANCH"

# The working clone, every package on its branch.
A="$ROOT/work/app"
git clone -q --recurse-submodules -b "$BRANCH" "$REMOTES/app.git" "$A"
git -C "$A" config protocol.file.allow always
for i in $(seq 1 "$COUNT"); do
  name=$(package_name "$i")
  git -C "$A/packages/$name" switch -q "$BRANCH"
  git -C "$A/packages/$name" config protocol.file.allow always
done

# Teammates moved on: every 5th package gets 2 newer commits on its remote.
for i in $(seq 5 5 "$COUNT"); do
  name=$(package_name "$i")
  w="$SEED/$name"
  printf "// v4\n" >> "$w/lib/src/file_3.dart"; git -C "$w" commit -qam "Fourth"
  printf "// v5\n" >> "$w/lib/src/file_4.dart"; git -C "$w" commit -qam "Fifth"
  git -C "$w" push -q origin "$BRANCH"
done
# Every 7th package is detached at the recorded commit.
for i in $(seq 7 7 "$COUNT"); do
  git -C "$A/packages/$(package_name "$i")" switch -q --detach HEAD
done
# One local edit.
printf "// local edit\n" >> "$A/packages/$(package_name 3)/lib/src/file_5.dart"

rm -rf "$SEED"
echo "$A"
