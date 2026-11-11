#!/usr/bin/env bash
# Builds a playground for testing GitFuse by hand: "super-app", a Flutter-style monorepo with 34 submodules under
# packages/ (one nested), local bare "remotes", and a teammate clone. Every GitFuse scenario has its own place, so
# they don't get in each other's way. PLAYGROUND.md in the target folder lists what to try.
#
# Usage: Scripts/make-playground.sh [target-dir]      (default ~/GitFuse-Playground)
# Re-running deletes and rebuilds the target, but only if this script created it (.gitfuse-playground marker).
#
# Layout:
#   <target>/work/super-app      open this in GitFuse
#   <target>/teammate/<repo>     clones to play a teammate (commit + push here, then Fetch in GitFuse)
#   <target>/remotes/<repo>.git  the "remotes" (bare)
set -euo pipefail

ROOT="${1:-$HOME/GitFuse-Playground}"
ROOT="${ROOT%/}"
MARKER=".gitfuse-playground"
if [[ -e "$ROOT" ]]; then
  if [[ ! -f "$ROOT/$MARKER" ]]; then
    echo "error: $ROOT exists but wasn't made by make-playground.sh (no $MARKER); refusing to delete it." >&2
    exit 1
  fi
  rm -rf "$ROOT"
fi
mkdir -p "$ROOT"
touch "$ROOT/$MARKER"
ROOT="$(cd "$ROOT" && pwd -P)"
REMOTES="$ROOT/remotes"
SEED="$ROOT/.seed"
WORK="$ROOT/work"
MATE="$ROOT/teammate"
mkdir -p "$REMOTES" "$SEED" "$WORK" "$MATE"

# The owner's global config (hooks, signing, aliases) stays out of it; local-path submodules are allowed.
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_COUNT=5
export GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always
export GIT_CONFIG_KEY_1=init.defaultBranch GIT_CONFIG_VALUE_1=main
export GIT_CONFIG_KEY_2=advice.detachedHead GIT_CONFIG_VALUE_2=false
# No background gc/maintenance while the script is still writing commits.
export GIT_CONFIG_KEY_3=gc.auto GIT_CONFIG_VALUE_3=0
export GIT_CONFIG_KEY_4=maintenance.auto GIT_CONFIG_VALUE_4=false
export GIT_TERMINAL_PROMPT=0
# Default identity (commit() sets the author of each commit; tags, merges and stashes use this).
export GIT_AUTHOR_NAME="Aswin Ranjith" GIT_AUTHOR_EMAIL="aswin@playground.invalid"
export GIT_COMMITTER_NAME="Aswin Ranjith" GIT_COMMITTER_EMAIL="aswin@playground.invalid"

NOW=$(date +%s)
cap() { printf '%s%s' "$(printf '%s' "${1:0:1}" | tr '[:lower:]' '[:upper:]')" "${1:1}"; }  # bash 3.2 has no ${x^}
AUTHORS=("Aswin Ranjith:aswin@playground.invalid" "Priya Nair:priya@playground.invalid"
         "Rahul Mehta:rahul@playground.invalid" "Meera Iyer:meera@playground.invalid")

# commit <repo> <author 0-3> <days ago> <message>   (commits what's staged; -a style is up to the caller)
commit() {
  local who="${AUTHORS[$2]}"
  local name="${who%%:*}" email="${who##*:}"
  local when="$((NOW - $3 * 86400 - RANDOM % 3600)) +0530"
  GIT_AUTHOR_NAME="$name" GIT_AUTHOR_EMAIL="$email" GIT_COMMITTER_NAME="$name" GIT_COMMITTER_EMAIL="$email" \
    GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git -C "$1" commit -q -m "$4"
}
write() { mkdir -p "$(dirname "$1")"; printf '%s\n' "${@:2}" > "$1"; }
append() { mkdir -p "$(dirname "$1")"; printf '%s\n' "${@:2}" >> "$1"; }

# new_pkg <name> <branch> <days ago>: bare remote + seed clone with a first commit, pushed.
new_pkg() {
  local name=$1 branch=$2 days=$3 dir="$SEED/$1"
  git init -q --bare "$REMOTES/$name.git"
  git init -q -b "$branch" "$dir"
  git -C "$dir" remote add origin "$REMOTES/$name.git"
  write "$dir/pubspec.yaml" "name: $name" "description: The $name package." "version: 1.0.0" "" "environment:" "  sdk: '>=3.3.0 <4.0.0'"
  write "$dir/lib/$name.dart" "library $name;" "" "export 'src/${name}_service.dart';"
  write "$dir/lib/src/${name}_service.dart" "class $(cap "$name")Service {" "  const $(cap "$name")Service();" "" "  String describe() => '$name';" "}"
  git -C "$dir" add -A
  commit "$dir" $((RANDOM % 4)) "$days" "Create the $name package"
  git -C "$dir" push -q -u origin "$branch"
  git --git-dir="$REMOTES/$name.git" symbolic-ref HEAD "refs/heads/$branch"
}

# --- Packages --------------------------------------------------------------------------------------------------
echo "Creating packages…"
for name in auth payments profile analytics network storage legacy i18n merge_lab rebase_lab secrets_lab syntax_lab teammate_lab; do
  new_pkg "$name" main 400
done
for i in $(seq -w 1 20); do new_pkg "feature_$i" main 390; done

# icons (nested inside ui_kit), and ui_kit on release/12_nov like the work repo's packages.
new_pkg icons main 380
write "$SEED/icons/assets/ic_home.svg" '<svg viewBox="0 0 24 24"><path d="M10 20v-6h4v6h5v-8h3L12 3 2 12h3v8z"/></svg>'
git -C "$SEED/icons" add -A; commit "$SEED/icons" 1 379 "Add the home icon"; git -C "$SEED/icons" push -q
new_pkg ui_kit release/12_nov 380
git -C "$SEED/ui_kit" submodule add -q -b main "$REMOTES/icons.git" icons
commit "$SEED/ui_kit" 3 378 "Add the icons submodule"
git -C "$SEED/ui_kit" push -q

# A few commits per scenario package (what the parent will record).
P="$SEED/auth";       append "$P/lib/src/auth_service.dart" "// Session refresh every 15 minutes."
git -C "$P" add -A; commit "$P" 0 300 "Refresh the session every 15 minutes"; git -C "$P" push -q
P="$SEED/payments";   append "$P/lib/src/payments_service.dart" "// UPI first, cards second."; git -C "$P" add -A; commit "$P" 1 200 "Prefer UPI over cards"; git -C "$P" push -q
P="$SEED/profile";    append "$P/lib/src/profile_service.dart" "// Avatar upload."; git -C "$P" add -A; commit "$P" 2 120 "Add avatar upload"
PROFILE_OLD=$(git -C "$P" rev-parse HEAD)
append "$P/lib/src/profile_service.dart" "// Avatar crop."; git -C "$P" add -A; commit "$P" 2 60 "Crop avatars before upload"; git -C "$P" push -q
P="$SEED/network";    append "$P/lib/src/network_service.dart" "// Retry twice on 5xx."; git -C "$P" add -A; commit "$P" 3 150 "Retry twice on server errors"
NETWORK_BASE=$(git -C "$P" rev-parse HEAD)
append "$P/lib/src/network_service.dart" "// Timeout 30s."; git -C "$P" add -A; commit "$P" 3 70 "Time out after 30 seconds"; git -C "$P" push -q
P="$SEED/legacy";     append "$P/lib/src/legacy_service.dart" "// v1 API."; git -C "$P" add -A; commit "$P" 0 250 "Keep the v1 API"
LEGACY_OLD=$(git -C "$P" rev-parse HEAD)
append "$P/lib/src/legacy_service.dart" "// v2 API (security fix)."; git -C "$P" add -A; commit "$P" 1 40 "Move to the v2 API (security fix)"; git -C "$P" push -q
P="$SEED/merge_lab"
write "$P/lib/src/config.dart" "class Config {" "  static const timeoutSeconds = 30;" "  static const retries = 2;" "  static const baseUrl = 'https://api.example.com';" "}"
write "$P/config/settings.yaml" "theme: light" "language: en" "analytics: true"
git -C "$P" add -A; commit "$P" 2 90 "Add config and settings"; git -C "$P" push -q
git -C "$P" switch -q -c theirs
write "$P/lib/src/config.dart" "class Config {" "  static const timeoutSeconds = 45;" "  static const retries = 3;" "  static const baseUrl = 'https://api.example.com';" "}"
write "$P/config/settings.yaml" "theme: dark" "language: en" "analytics: false"
git -C "$P" add -A; commit "$P" 1 20 "Tune timeouts and default to dark mode"; git -C "$P" push -q -u origin theirs; git -C "$P" switch -q main
P="$SEED/syntax_lab"
write "$P/android/Login.kt" "package app.login" "" "class LoginViewModel(private val api: AuthApi) {" "    var attempts = 0" "" "    fun login(user: String, password: String): Boolean {" "        attempts += 1" "        // Lock the account after 5 tries." "        if (attempts > 5) return false" "        return api.login(user, password)" "    }" "}"
write "$P/ios/Login.swift" "import Foundation" "" "final class LoginModel {" "    var attempts = 0" "" "    func login(user: String, password: String) async throws -> Bool {" "        attempts += 1" "        guard attempts <= 5 else { return false }" "        return try await api.login(user: user, password: password)" "    }" "}"
write "$P/lib/login.dart" "class LoginController {" "  int attempts = 0;" "" "  Future<bool> login(String user, String password) async {" "    attempts++;" "    if (attempts > 5) return false;" "    return api.login(user, password);" "  }" "}"
write "$P/config/flags.json" "{" '  "newCheckout": false,' '  "darkMode": true,' '  "maxRetries": 2' "}"
write "$P/config/env.yaml" "# Environment" "api: https://api.example.com" "timeout: 30" "logging: info"
write "$P/android/AndroidManifest.xml" '<manifest package="app">' '  <application android:label="Super App" android:allowBackup="false">' '    <activity android:name=".MainActivity" android:exported="true"/>' '  </application>' '</manifest>'
git -C "$P" add -A; commit "$P" 3 30 "Add login in every platform"; git -C "$P" push -q

# --- super-app ---------------------------------------------------------------------------------------------------
echo "Creating super-app history (300 commits)…"
git init -q --bare "$REMOTES/super-app.git"
A="$SEED/super-app"
git init -q -b main "$A"
git -C "$A" remote add origin "$REMOTES/super-app.git"
write "$A/README.md" "# Super App" "" "One app, many packages (see packages/)." "" "## Build" "flutter pub get" "flutter run"
write "$A/pubspec.yaml" "name: super_app" "version: 2.4.0" "" "dependencies:" "  flutter:" "    sdk: flutter"
write "$A/lib/main.dart" "import 'package:flutter/material.dart';" "" "void main() {" "  runApp(const SuperApp());" "}" "" "class SuperApp extends StatelessWidget {" "  const SuperApp({super.key});" "" "  @override" "  Widget build(BuildContext context) {" "    return const MaterialApp(title: 'Super App');" "  }" "}" "" "// Routes" "const home = '/';" "const settings = '/settings';"
write "$A/config/app_config.yaml" "environment: production" "api_timeout: 30" "feature_flags:" "  new_checkout: false" "  dark_mode: true"
write "$A/old/legacy.txt" "Notes from the old app. Safe to delete."
mkdir -p "$A/assets"; printf '\x89PNG\r\n\x1a\n%s' "logo-v1" > "$A/assets/logo.png"
git -C "$A" add -A
commit "$A" 0 400 "Create Super App"
topics=(login checkout search orders wallet rewards chat notifications settings onboarding)
phrases=("fix crash on empty list" "polish spacing" "add analytics event" "handle offline mode" "speed up first load" "rename for clarity")
for i in $(seq 1 300); do
  days=$((400 - i * 370 / 300))
  author=$(( (i * 7 + i / 13) % 4 ))
  t=${topics[$((i % 10))]}
  append "$A/lib/features/$t.dart" "// $t change $i"
  git -C "$A" add -A
  commit "$A" $author $days "$(cap "$t"): ${phrases[$((i % 6))]} (#$((1000 + i)))"
  if (( i % 30 == 0 )); then  # a feature branch merged back, for the graph
    git -C "$A" switch -q -c "feature/merge-$i"
    append "$A/lib/features/merged_$i.dart" "// merged feature $i"; git -C "$A" add -A; commit "$A" $(( (i + 1) % 4 )) $days "Build feature $i"
    append "$A/lib/features/merged_$i.dart" "// tests"; git -C "$A" add -A; commit "$A" $(( (i + 2) % 4 )) $days "Test feature $i"
    git -C "$A" switch -q main
    merged="$((NOW - days * 86400)) +0530"  # dated with its feature, not today
    GIT_AUTHOR_DATE="$merged" GIT_COMMITTER_DATE="$merged" git -C "$A" merge -q --no-ff -m "Merge feature $i" "feature/merge-$i"
    git -C "$A" branch -q -D "feature/merge-$i"
  fi
  if (( i == 100 )); then git -C "$A" tag -a v1.0 -m "First release"; fi
  if (( i == 250 )); then git -C "$A" tag v1.1; fi
done

echo "Adding 34 submodules…"
for name in auth payments profile analytics network storage legacy i18n merge_lab rebase_lab secrets_lab syntax_lab teammate_lab; do
  git -C "$A" submodule add -q -b main "$REMOTES/$name.git" "packages/$name"
done
git -C "$A" submodule add -q -b release/12_nov "$REMOTES/ui_kit.git" packages/ui_kit
for i in $(seq -w 1 20); do git -C "$A" submodule add -q -b main "$REMOTES/feature_$i.git" "packages/feature_$i"; done
commit "$A" 0 25 "Move every feature into packages/"
# The parent first records legacy's old commit, then (pushed) the security fix.
git -C "$A/packages/legacy" checkout -q "$LEGACY_OLD"; git -C "$A" add packages/legacy; commit "$A" 1 24 "Pin legacy to the v1 API"
git -C "$A/packages/legacy" checkout -q main; git -C "$A" add packages/legacy; commit "$A" 2 10 "Use legacy's v2 API (security fix)"
# A config change on main that a branch changes differently (to merge into a conflict).
git -C "$A" switch -q -c conflict/theirs
write "$A/config/app_config.yaml" "environment: staging" "api_timeout: 45" "feature_flags:" "  new_checkout: true" "  dark_mode: true"
git -C "$A" add -A; commit "$A" 3 8 "Point the app at staging"
git -C "$A" switch -q main
write "$A/config/app_config.yaml" "environment: production" "api_timeout: 60" "feature_flags:" "  new_checkout: false" "  dark_mode: false"
git -C "$A" add -A; commit "$A" 1 7 "Raise the timeout, turn dark mode off"
# Branches on the remote.
git -C "$A" branch -q release/2.0 HEAD~5
git -C "$A" branch -q develop HEAD
git -C "$A" branch -q feature/old HEAD
git -C "$A" switch -q -c feature/diverged
append "$A/lib/features/search.dart" "// remote side of the diverged branch"; git -C "$A" add -A; commit "$A" 2 5 "Search: remote change"
git -C "$A" switch -q main
git -C "$A" switch -q -c feature/payments
append "$A/lib/features/checkout.dart" "// payments redesign, part 1"; git -C "$A" add -A; commit "$A" 1 4 "Checkout: payments redesign, part 1"
git -C "$A" switch -q main
git -C "$A" push -q -u origin main release/2.0 develop feature/old feature/diverged feature/payments conflict/theirs
git -C "$A" push -q origin v1.0 v1.1

# --- The working clone (what you open) -----------------------------------------------------------------------------
echo "Cloning the working copy…"
W="$WORK/super-app"
git clone -q "$REMOTES/super-app.git" "$W"
git -C "$W" config protocol.file.allow always
paths=$(git -C "$W" config -f .gitmodules --get-regexp '\.path$' | awk '{print $2}' | grep -v '^packages/i18n$')
# shellcheck disable=SC2086
git -C "$W" submodule update -q --init --recursive -- $paths
git -C "$W" submodule foreach -q --recursive 'git config protocol.file.allow always'
# Every submodule on its branch (git leaves them detached), except analytics.
git -C "$W" submodule foreach -q --recursive '
  b=$(git config -f "$toplevel/.gitmodules" "submodule.$name.branch" || echo main)
  git checkout -q -B "$b" HEAD && git branch -q --set-upstream-to="origin/$b" "$b"'
git -C "$W/packages/analytics" checkout -q --detach

echo "Setting up the scenarios…"
# payments: a new commit the parent doesn't use yet (not pushed), plus edits.
append "$W/packages/payments/lib/src/payments_service.dart" "// Retry failed UPI payments once."
git -C "$W/packages/payments" add -A; commit "$W/packages/payments" 0 2 "Retry failed UPI payments once"
append "$W/packages/payments/lib/src/payments_service.dart" "// TODO: show the retry in the receipt"
write "$W/packages/payments/lib/src/receipt.dart" "class Receipt {" "  final String id;" "  const Receipt(this.id);" "}"
# profile: checked out older than what the parent uses.
git -C "$W/packages/profile" reset -q --hard "$PROFILE_OLD"
# analytics: detached HEAD with an edit.
append "$W/packages/analytics/lib/src/analytics_service.dart" "// Track checkout steps."
# network: diverged from what the parent uses (a local commit on top of an older one).
git -C "$W/packages/network" reset -q --hard "$NETWORK_BASE"
append "$W/packages/network/lib/src/network_service.dart" "// Use HTTP/3 when available."
git -C "$W/packages/network" add -A; commit "$W/packages/network" 0 3 "Prefer HTTP/3"
# storage: a local commit the parent records (unpushed in storage) → push order matters.
append "$W/packages/storage/lib/src/storage_service.dart" "// Cache images for 7 days."
git -C "$W/packages/storage" add -A; commit "$W/packages/storage" 0 2 "Cache images for 7 days"
git -C "$W" add packages/storage; commit "$W" 0 2 "Use the new storage cache"
# legacy: the parent moves it back to the old commit (an accidental downgrade).
git -C "$W/packages/legacy" reset -q --hard "$LEGACY_OLD"
git -C "$W" add packages/legacy; commit "$W" 0 1 "Bump dependencies"
# merge_lab: stopped in the middle of a merge, with conflicts in two files.
write "$W/packages/merge_lab/lib/src/config.dart" "class Config {" "  static const timeoutSeconds = 60;" "  static const retries = 1;" "  static const baseUrl = 'https://api.example.com';" "}"
write "$W/packages/merge_lab/config/settings.yaml" "theme: system" "language: en" "analytics: true"
git -C "$W/packages/merge_lab" add -A; commit "$W/packages/merge_lab" 0 1 "Shorter timeout, follow the system theme"
git -C "$W/packages/merge_lab" merge -q origin/theirs >/dev/null 2>&1 || true
# rebase_lab: unpushed commits to squash, fix up, drop and reword.
R="$W/packages/rebase_lab"
write "$R/lib/src/cart.dart" "class Cart {" "  final items = <String>[];" "}"; git -C "$R" add -A; commit "$R" 0 3 "Add cart model"
append "$R/lib/src/cart.dart" "// fix: items must be final"; git -C "$R" add -A; commit "$R" 0 3 "fixup! Add cart model"
append "$R/lib/src/cart.dart" "void debugCart(List<String> items) => print('debug cart: \$items');"; git -C "$R" add -A; commit "$R" 0 2 "WIP debugging"
write "$R/lib/src/total.dart" "int total(List<int> prices) => prices.fold(0, (a, b) => a + b);"; git -C "$R" add -A; commit "$R" 0 1 "add totl"
# secrets_lab: an unpushed fake AWS key and a 6 MB file (push checks block and warn).
S="$W/packages/secrets_lab"
write "$S/config/aws.env" "AWS_REGION=ap-south-1" "AWS_ACCESS_KEY_ID=AKIAABCDEFGHIJKLMNOP" "# fake key for testing GitFuse's secret check"
mkdir -p "$S/assets"; head -c 6000000 /dev/urandom > "$S/assets/demo.bin"
git -C "$S" add -A; commit "$S" 0 1 "Add AWS config and the demo asset"
# syntax_lab: edits in many languages (diff colours, word highlights, line staging, Prefill).
X="$W/packages/syntax_lab"
write "$X/android/Login.kt" "package app.login" "" "class LoginViewModel(private val api: AuthApi) {" "    var attempts = 0" "    var lockedUntil: Long? = null" "" "    fun login(user: String, password: String): Boolean {" "        attempts += 1" "        // Lock the account for 15 minutes after 3 tries." "        if (attempts > 3) { lockedUntil = System.currentTimeMillis() + 900_000; return false }" "        return api.login(user.trim(), password)" "    }" "}"
write "$X/ios/Login.swift" "import Foundation" "" "final class LoginModel {" "    var attempts = 0" "    var lockedUntil: Date?" "" "    func login(user: String, password: String) async throws -> Bool {" "        attempts += 1" "        guard attempts <= 3 else { lockedUntil = .now.addingTimeInterval(900); return false }" "        return try await api.login(user: user.trimmingCharacters(in: .whitespaces), password: password)" "    }" "}"
write "$X/lib/login.dart" "class LoginController {" "  int attempts = 0;" "  DateTime? lockedUntil;" "" "  Future<bool> login(String user, String password) async {" "    attempts++;" "    if (attempts > 3) {" "      lockedUntil = DateTime.now().add(const Duration(minutes: 15));" "      return false;" "    }" "    return api.login(user.trim(), password);" "  }" "}"
write "$X/config/flags.json" "{" '  "newCheckout": true,' '  "darkMode": true,' '  "maxRetries": 3,' '  "lockMinutes": 15' "}"
write "$X/config/env.yaml" "# Environment" "api: https://api.example.com" "timeout: 45" "logging: debug"
write "$X/android/AndroidManifest.xml" '<manifest package="app">' '  <application android:label="Super App" android:allowBackup="true">' '    <activity android:name=".MainActivity" android:exported="true"/>' '    <activity android:name=".LoginActivity" android:exported="false"/>' '  </application>' '</manifest>'
# icons (nested in ui_kit): new files.
write "$W/packages/ui_kit/icons/assets/ic_cart.svg" '<svg viewBox="0 0 24 24"><path d="M7 18a2 2 0 1 0 0 4"/></svg>'
write "$W/packages/ui_kit/icons/assets/ic_wallet.svg" '<svg viewBox="0 0 24 24"><path d="M21 7H3v12h18z"/></svg>'
write "$W/packages/ui_kit/icons/assets/ic_bell.svg" '<svg viewBox="0 0 24 24"><path d="M12 22a2 2 0 0 0 2-2h-4"/></svg>'

# super-app branches: develop (a teammate will push), feature/old (behind), feature/diverged (ahead 1, behind 1),
# feature/payments (2 unpushed), feat/tracks-main (tracks origin/main: the ↓ vs origin/main case), experiment/ui (local only).
git -C "$W" branch -q --track develop origin/develop
git -C "$W" branch -q --track feature/old origin/feature/old
git -C "$W" branch -q -f feature/old origin/feature/old~3
git -C "$W" branch -q --track feature/payments origin/feature/payments
git -C "$W" branch -q --track feature/diverged origin/feature/diverged
git -C "$W" branch -q feat/tracks-main origin/main~4
git -C "$W" branch --set-upstream-to=origin/main feat/tracks-main >/dev/null
git -C "$W" branch -q experiment/ui
# Commits on branches without checking them out (git commit-tree), so the working tree stays on main.
branch_commit() { # branch_commit <branch> <file> <line> <message>
  local tree parent blob new
  parent=$(git -C "$W" rev-parse "$1")
  blob=$( (git -C "$W" show "$parent:$2" 2>/dev/null; echo "$3") | git -C "$W" hash-object -w --stdin)
  GIT_INDEX_FILE="$ROOT/.index-tmp" git -C "$W" read-tree "$parent"
  GIT_INDEX_FILE="$ROOT/.index-tmp" git -C "$W" update-index --add --cacheinfo "100644,$blob,$2"
  tree=$(GIT_INDEX_FILE="$ROOT/.index-tmp" git -C "$W" write-tree)
  new=$(GIT_AUTHOR_NAME="Aswin Ranjith" GIT_AUTHOR_EMAIL="aswin@playground.invalid" GIT_COMMITTER_NAME="Aswin Ranjith" \
        GIT_COMMITTER_EMAIL="aswin@playground.invalid" git -C "$W" commit-tree "$tree" -p "$parent" -m "$4")
  git -C "$W" update-ref "refs/heads/$1" "$new"
  rm -f "$ROOT/.index-tmp"
}
git -C "$W" branch -q -f feature/diverged origin/feature/diverged~1
branch_commit feature/diverged lib/features/search.dart "// local side of the diverged branch" "Search: local change"
branch_commit feature/payments lib/features/checkout.dart "// payments redesign, part 2" "Checkout: payments redesign, part 2"
branch_commit feature/payments lib/features/checkout.dart "// payments redesign, part 3" "Checkout: payments redesign, part 3"
git -C "$W" tag -a v2.0-rc -m "Release candidate (local only)" HEAD

# super-app: two stashes, then working-tree changes of every kind.
append "$W/README.md" "WIP: a section about releases"; git -C "$W" stash push -q -m "WIP: release notes"
append "$W/lib/main.dart" "// WIP: deep links"; git -C "$W" stash push -q -m "WIP: deep links"
write "$W/README.md" "# Super App" "" "One app, many packages (see packages/). Open it in GitFuse." "" "## Build" "flutter pub get" "flutter run --flavor production"
perl -pi -e 's/runApp\(const SuperApp\(\)\);/runApp(const SuperApp(debug: false));/' "$W/lib/main.dart"
git -C "$W" add lib/main.dart
perl -pi -e "s#const settings = '/settings';#const settings = '/settings';\\nconst profile = '/profile';#" "$W/lib/main.dart"
write "$W/docs/NOTES.md" "# Notes" "" "Things to remember before the release."
git -C "$W" rm -q old/legacy.txt
mkdir -p "$W/assets/brand"; git -C "$W" mv assets/logo.png assets/brand/logo.png

# --- Teammates push after you cloned, then you fetch -------------------------------------------------------------
echo "Teammates push…"
for repo in super-app ui_kit teammate_lab; do git clone -q "$REMOTES/$repo.git" "$MATE/$repo"; done
git -C "$MATE/super-app" switch -q develop
for n in 1 2 3; do append "$MATE/super-app/lib/features/orders.dart" "// teammate change $n"; git -C "$MATE/super-app" add -A; commit "$MATE/super-app" 2 0 "Orders: teammate change $n"; done
git -C "$MATE/super-app" push -q origin develop
git -C "$MATE/ui_kit" switch -q release/12_nov
for n in 1 2; do append "$MATE/ui_kit/lib/src/ui_kit_service.dart" "// new button style $n"; git -C "$MATE/ui_kit" add -A; commit "$MATE/ui_kit" 3 0 "New button style $n"; done
git -C "$MATE/ui_kit" push -q origin release/12_nov
for n in 1 2; do append "$MATE/teammate_lab/lib/src/teammate_lab_service.dart" "// teammate fix $n"; git -C "$MATE/teammate_lab" add -A; commit "$MATE/teammate_lab" 1 0 "Teammate fix $n"; done
git -C "$MATE/teammate_lab" push -q origin main
git -C "$W" fetch -q --all
git -C "$W/packages/ui_kit" fetch -q origin
git -C "$W/packages/teammate_lab" fetch -q origin
for repo in super-app ui_kit teammate_lab; do git -C "$MATE/$repo" config protocol.file.allow always; done

rm -rf "$SEED"

# --- What to try ---------------------------------------------------------------------------------------------------
cat > "$ROOT/PLAYGROUND.md" <<EOF
# GitFuse playground

Open **$W** in GitFuse (File › Open…). Re-run \`Scripts/make-playground.sh\` to reset everything.
Remotes are local folders (\`remotes/\`), so pushing is safe. To play a teammate, commit and push in \`teammate/<repo>\`,
then Fetch in GitFuse.

| Where | What's set up | Try |
|---|---|---|
| super-app | 300+ commits by 4 people, merges, tags v1.0 (annotated), v1.1, v2.0-rc (local only) | History: graph, filters (author, date, path), search a message or paste a hash; right-click a tag |
| super-app main | 2 unpushed commits ("Use the new storage cache", "Bump dependencies") | Push: checks + review; Undo Commit, Edit Commit Message, Reset to Here, Interactively Rebase |
| super-app files | README (unstaged), lib/main.dart (one change staged, one not), docs/NOTES.md (new), old/legacy.txt (deleted), assets/logo.png → assets/brand/ (renamed) | Changes: stage files, hunks, selected lines; side by side; Discard |
| super-app stash | 2 stashes | Repository › Stash… |
| super-app branches | develop (3 behind: a teammate pushed), feature/old (3 behind), feature/diverged (1 ahead, 1 behind), feature/payments (2 unpushed), feat/tracks-main ("↓ vs origin/main"), experiment/ui (local only), release/2.0 (remote) | Branch popup / History branch list: Checkout, Update, Rebase, Merge, Rename, Tracked Branch, Compare; quick actions + Undo |
| super-app conflict | branch conflict/theirs changes config/app_config.yaml | Merge conflict/theirs into main → resolve in the conflict editor |
| packages/payments | 1 new commit super-app doesn't use yet + edits | "new commits" row; commit across repos; Prefill |
| packages/profile | checked out older than super-app uses | Update Submodules |
| packages/analytics | detached HEAD with an edit | the detached warning before committing |
| packages/network | diverged from what super-app uses | pointer health |
| packages/storage | super-app uses a storage commit that isn't pushed | Push: storage goes first |
| packages/legacy | super-app moves it back to an older commit | Push check: "going backwards" |
| packages/i18n | never initialized | Initialize Submodules |
| packages/ui_kit (+icons) | follows release/12_nov; the remote has 2 newer commits; icons has 3 new files | Update Submodules to Latest Remote; nested changes |
| packages/merge_lab | stopped mid-merge, 2 conflicted files | Accept Current / Incoming / Both / Edit, Mark Resolved, Continue |
| packages/rebase_lab | 4 unpushed commits (a fixup!, a WIP with a debug print, a typo "add totl") | Interactively Rebase: squash, fixup, drop, reword; Push warns about the print |
| packages/secrets_lab | unpushed fake AWS key + 6 MB file | Push: blocked by the secret, warned about the size |
| packages/syntax_lab | edits in Kotlin, Swift, Dart, JSON, YAML, XML | colours, word highlights, side by side, Stage Selected Lines |
| packages/teammate_lab, ui_kit | new commits on the remote | the "new commits on the remote" banner → What's New (Summarize), then Pull |
| packages/feature_01…20 | clean | scale: "N more in sync", All repos History |
EOF

echo
echo "Playground ready: $W"
echo "What to try: $ROOT/PLAYGROUND.md"
