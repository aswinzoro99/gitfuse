#!/usr/bin/env bash
# Builds GitFuse's fixture repositories: bare "remotes" plus a working clone of android-app
# whose state mirrors the design sample data (see CLAUDE.md → Development safety).
#
# Usage: Scripts/make-fixtures.sh [target-dir]
#   target-dir defaults to ${TMPDIR:-/tmp}/gitfuse-fixtures
#
# Idempotent: re-running deletes and rebuilds the target, but only if this script created it
# (it carries a .gitfuse-fixtures marker). It never touches any other directory.
#
# Layout:
#   <target>/remotes/{android-app,core,network,design-system,icons}.git   bare remotes
#   <target>/work/android-app                                             working clone
#   <target>/work/android-app-uninit                                      clone without submodules
#
# Resulting state of work/android-app:
#   android-app                  feature/login, 1 modified file (LoginScreen.kt)
#   libs/core                    feature/login, 1 unpushed commit not recorded in the parent, 2 modified files
#   libs/network                 detached HEAD at the recorded commit, 1 modified file
#   libs/design-system           main, clean
#   libs/design-system/icons     main, 3 new untracked files
#
# work/android-app-uninit is a plain clone of the same remote (feature/login, clean) whose 3 submodules
# were never initialized: their folders exist but are empty.
#
# work/pointer-lab (remotes in <target>/remotes/lab/) covers the pointer-health states android-app doesn't.
# The parent is on main, 1 local commit ahead of origin/main and 1 behind it. Each submodule is on main:
#   libs/unpushed    parent records a commit that exists only locally            → pointerUnpushed
#   libs/backwards   parent records an ancestor of what origin/main records      → pointerBackwards
#   libs/behind      checkout 1 commit behind the recorded commit                → checkoutBehind
#   libs/diverged    checkout and recorded commit have diverged (1 and 1)        → diverged
#   libs/missing     parent records a commit the submodule never fetched         → unknown
#   libs/unfetched   no remote-tracking refs (upstream "gone")                   → unknown
set -euo pipefail

ROOT="${1:-${TMPDIR:-/tmp}/gitfuse-fixtures}"
ROOT="${ROOT%/}"
MARKER=".gitfuse-fixtures"

if [[ -e "$ROOT" ]]; then
  if [[ ! -f "$ROOT/$MARKER" ]]; then
    echo "error: $ROOT exists but was not created by make-fixtures.sh (no $MARKER marker); refusing to delete it." >&2
    exit 1
  fi
  rm -rf "$ROOT"
fi
mkdir -p "$ROOT"
touch "$ROOT/$MARKER"
ROOT="$(cd "$ROOT" && pwd -P)"
REMOTES="$ROOT/remotes"
SEED="$ROOT/seed"   # temporary clones used to author history; removed at the end
WORK="$ROOT/work"
mkdir -p "$REMOTES" "$SEED" "$WORK"

# Ignore the owner's global/system git config (hooks, signing, templates, aliases) so fixtures are
# identical on every machine, allow local-path submodules, and keep the output quiet.
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_COUNT=3
export GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always
export GIT_CONFIG_KEY_1=init.defaultBranch GIT_CONFIG_VALUE_1=main
export GIT_CONFIG_KEY_2=advice.detachedHead GIT_CONFIG_VALUE_2=false
export GIT_AUTHOR_NAME="GitFuse Fixture" GIT_AUTHOR_EMAIL="fixture@gitfuse.invalid"
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export GIT_TERMINAL_PROMPT=0

# Fixed, increasing commit dates make submodule commit hashes deterministic.
TICK=0
commit() { # commit <repo> <message>   (commits whatever is staged)
  TICK=$((TICK + 1))
  local when="$((1767261600 + TICK * 60)) +0000"
  GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git -C "$1" commit -q -m "$2"
}

write() { # write <file> <line>...
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "${@:2}" > "$1"
}

new_repo() { # new_repo <name>  → bare remote + seed clone with origin set
  git init -q --bare "$REMOTES/$1.git"
  git init -q "$SEED/$1"
  git -C "$SEED/$1" remote add origin "$REMOTES/$1.git"
}

# --- icons -------------------------------------------------------------------------------
new_repo icons
I="$SEED/icons"
write "$I/ic_home.xml" '<vector android:width="24dp" android:height="24dp"><path android:pathData="M10,20v-6h4v6h5v-8h3L12,3 2,12h3v8z"/></vector>'
write "$I/ic_settings.xml" '<vector android:width="24dp" android:height="24dp"><path android:pathData="M19.1,12.9a7,7 0,0 0,0 -1.8l2.1,-1.6"/></vector>'
git -C "$I" add -A
commit "$I" "Add home and settings icons"
git -C "$I" push -q -u origin main

# --- design-system (contains icons as a nested submodule) --------------------------------
new_repo design-system
D="$SEED/design-system"
write "$D/src/Colors.kt" 'package design' '' 'object Colors {' '    const val primary = 0xFF0A6CDF' '    const val danger = 0xFFC62828' '}'
write "$D/src/Typography.kt" 'package design' '' 'object Typography {' '    const val body = 14' '    const val caption = 12' '}'
git -C "$D" add -A
commit "$D" "Add colors and typography"
git -C "$D" submodule add -q "$REMOTES/icons.git" icons
commit "$D" "Add icons submodule"
git -C "$D" push -q -u origin main

# --- core (has a feature/login branch on its remote) --------------------------------------
new_repo core
C="$SEED/core"
write "$C/src/auth/Session.kt" \
  'package core.auth' '' \
  'class Session(var token: String?) {' \
  '    fun isValid(): Boolean = token != null' \
  '    fun update(fresh: String) { token = fresh }' \
  '    fun clear() { token = null }' \
  '}'
write "$C/src/auth/TokenRefresher.kt" \
  'package core.auth' '' \
  'class TokenRefresher(private val api: AuthApi, private val session: Session) {' \
  '    fun refresh(): String? = api.refresh(session.token)' \
  '' \
  '    fun clear() = session.clear()' \
  '}'
write "$C/src/auth/AuthApi.kt" 'package core.auth' '' 'interface AuthApi {' '    fun refresh(token: String?): String?' '}'
git -C "$C" add -A
commit "$C" "Add session and auth API"
git -C "$C" push -q -u origin main
git -C "$C" switch -q -c feature/login
write "$C/src/auth/LoginRequest.kt" 'package core.auth' '' 'data class LoginRequest(val user: String, val password: String)'
git -C "$C" add -A
commit "$C" "Add login request model"
git -C "$C" push -q -u origin feature/login

# --- network ------------------------------------------------------------------------------
new_repo network
N="$SEED/network"
write "$N/src/HttpClient.kt" 'package network' '' 'class HttpClient(val timeoutSeconds: Int = 30)'
write "$N/src/RetryInterceptor.kt" \
  'package network' '' \
  'class RetryInterceptor(private val maxRetries: Int = 2) {' \
  '    fun shouldRetry(status: Int, attempt: Int): Boolean =' \
  '        status >= 500 && attempt < maxRetries' \
  '}'
git -C "$N" add -A
commit "$N" "Add HTTP client and retry interceptor"
git -C "$N" push -q -u origin main

# --- android-app (parent) -----------------------------------------------------------------
new_repo android-app
A="$SEED/android-app"
write "$A/settings.gradle" 'rootProject.name = "android-app"' 'include(":app")'
write "$A/app/src/main/java/LoginScreen.kt" \
  'package app' '' \
  'class LoginScreen {' \
  '    fun title() = "Sign in"' \
  '    fun submitLabel() = "Continue"' \
  '}'
git -C "$A" add -A
commit "$A" "Initial app"
git -C "$A" submodule add -q "$REMOTES/core.git" libs/core
git -C "$A" submodule add -q "$REMOTES/network.git" libs/network
git -C "$A" submodule add -q "$REMOTES/design-system.git" libs/design-system
commit "$A" "Add core, network and design-system submodules"
git -C "$A" push -q -u origin main
git -C "$A" switch -q -c feature/login
git -C "$A/libs/core" switch -q feature/login        # record core's feature/login tip
git -C "$A" add libs/core
commit "$A" "Start login feature: core on feature/login"
git -C "$A" push -q -u origin feature/login

# --- working clone with the design's uncommitted state -------------------------------------
W="$WORK/android-app"
git clone -q --recurse-submodules -b feature/login "$REMOTES/android-app.git" "$W"

# Later phases run submodule commands on these repos without our env vars, so allow
# local-path transports in each fixture repo's own config.
for repo in "$W" "$W/libs/core" "$W/libs/network" "$W/libs/design-system" "$W/libs/design-system/icons"; do
  git -C "$repo" config protocol.file.allow always
done

# android-app: 1 modified file
write "$W/app/src/main/java/LoginScreen.kt" \
  'package app' '' \
  'class LoginScreen(private val refresher: core.auth.TokenRefresher) {' \
  '    fun title() = "Sign in"' \
  '    fun submitLabel() = "Continue"' \
  '    fun onUnauthorized() = refresher.refresh()' \
  '}'

# libs/core: on feature/login, 1 unpushed commit (not recorded in the parent), 2 modified files
git -C "$W/libs/core" switch -q feature/login
write "$W/libs/core/src/auth/TokenRefresher.kt" \
  'package core.auth' '' \
  'class TokenRefresher(private val api: AuthApi, private val session: Session) {' \
  '    fun refresh(): String? {' \
  '        val fresh = api.refresh(session.token) ?: return null' \
  '        session.update(fresh)' \
  '        return fresh' \
  '    }' \
  '' \
  '    fun clear() = session.clear()' \
  '}'
git -C "$W/libs/core" add -A
commit "$W/libs/core" "Add token refresh"
write "$W/libs/core/src/auth/TokenRefresher.kt" \
  'package core.auth' '' \
  'class TokenRefresher(private val api: AuthApi, private val session: Session) {' \
  '    private val lock = Any()' '' \
  '    fun refresh(): String? = synchronized(lock) {' \
  '        val current = session.token ?: return null' \
  '        val fresh = api.refresh(current) ?: return null' \
  '        session.update(fresh)' \
  '        fresh' \
  '    }' \
  '' \
  '    fun clear() = session.clear()' \
  '}'
write "$W/libs/core/src/auth/Session.kt" \
  'package core.auth' '' \
  'class Session(@Volatile var token: String?) {' \
  '    fun isValid(): Boolean = !token.isNullOrEmpty()' \
  '    fun update(fresh: String) { token = fresh }' \
  '    fun clear() { token = null }' \
  '}'

# libs/network: stays on the detached HEAD the clone left it on, 1 modified file
write "$W/libs/network/src/RetryInterceptor.kt" \
  'package network' '' \
  'class RetryInterceptor(private val maxRetries: Int = 2) {' \
  '    fun shouldRetry(status: Int, attempt: Int): Boolean =' \
  '        (status >= 500 || status == 401) && attempt < maxRetries' \
  '}'

# libs/design-system: on main, clean (main's tip is the recorded commit)
git -C "$W/libs/design-system" switch -q main

# libs/design-system/icons: on main, 3 new untracked files
git -C "$W/libs/design-system/icons" switch -q main
write "$W/libs/design-system/icons/ic_lock.xml" '<vector android:width="24dp" android:height="24dp"><path android:pathData="M18,8h-1V6c0,-2.8 -2.2,-5 -5,-5S7,3.2 7,6v2H6"/></vector>'
write "$W/libs/design-system/icons/ic_fingerprint.xml" '<vector android:width="24dp" android:height="24dp"><path android:pathData="M17.8,4.5c-0.1,0 -0.2,0 -0.2,-0.1C15.2,3.1 13.1,2.6 12,2.6"/></vector>'
write "$W/libs/design-system/icons/ic_eye_off.xml" '<vector android:width="24dp" android:height="24dp"><path android:pathData="M12,7c2.8,0 5,2.2 5,5 0,0.6 -0.1,1.3 -0.4,1.8l2.9,2.9"/></vector>'

# --- clone whose submodules were never initialized ---------------------------------------
git clone -q -b feature/login "$REMOTES/android-app.git" "$WORK/android-app-uninit"

# --- pointer-lab: one submodule per remaining pointer-health state -------------------------
LAB_SUBS=(unpushed backwards behind diverged missing unfetched)

lab_sub() { # lab_sub <name> <commits>  → remote + seed with <commits> commits on main, pushed
  new_repo "lab/$1"
  local i
  for ((i = 1; i <= $2; i++)); do
    write "$SEED/lab/$1/notes.txt" "$1 change $i"
    git -C "$SEED/lab/$1" add -A
    commit "$SEED/lab/$1" "$1: change $i"
  done
  git -C "$SEED/lab/$1" push -q -u origin main
}
lab_sub unpushed 1
lab_sub backwards 2
lab_sub behind 2
lab_sub diverged 2
lab_sub missing 1
lab_sub unfetched 1

new_repo lab/pointer-lab
L="$SEED/lab/pointer-lab"
write "$L/README.md" '# pointer-lab' '' 'One submodule per pointer-health state.'
git -C "$L" add -A
commit "$L" "Initial lab"
for name in "${LAB_SUBS[@]}"; do
  git -C "$L" submodule add -q "$REMOTES/lab/$name.git" "libs/$name"
done
commit "$L" "Add submodules"
git -C "$L" push -q -u origin main

LW="$WORK/pointer-lab"
git clone -q --recurse-submodules "$REMOTES/lab/pointer-lab.git" "$LW"
git -C "$LW" config protocol.file.allow always
for name in "${LAB_SUBS[@]}"; do
  git -C "$LW/libs/$name" config protocol.file.allow always
  git -C "$LW/libs/$name" switch -q main
done

# missing: the parent's remote moves libs/missing to a commit this clone's submodule never fetched,
# and the clone pulls the parent without updating submodules.
write "$SEED/lab/missing/notes.txt" "missing change 2"
git -C "$SEED/lab/missing" add -A
commit "$SEED/lab/missing" "missing: change 2"
git -C "$SEED/lab/missing" push -q
git -C "$L/libs/missing" pull -q --ff-only
git -C "$L" add libs/missing
commit "$L" "Bump missing"
git -C "$L" push -q
git -C "$LW" pull -q --ff-only --no-recurse-submodules

# The parent's remote gets one more commit that the clone fetches but doesn't merge (parent ↓1).
write "$L/README.md" '# pointer-lab' '' 'One submodule per pointer-health state.' 'See CLAUDE.md for the states.'
git -C "$L" add -A
commit "$L" "Describe the lab"
git -C "$L" push -q
git -C "$LW" fetch -q --no-recurse-submodules

# unpushed: a local-only submodule commit, recorded by a local parent commit.
write "$LW/libs/unpushed/notes.txt" "unpushed change 2 (local only)"
git -C "$LW/libs/unpushed" add -A
commit "$LW/libs/unpushed" "unpushed: local change"
# backwards: a stale checkout recorded again (what `git commit -a` would do).
git -C "$LW/libs/backwards" reset -q --hard HEAD~1
git -C "$LW" add libs/unpushed libs/backwards
commit "$LW" "Update pointers"
# behind: checked out one commit behind the recorded commit.
git -C "$LW/libs/behind" reset -q --hard HEAD~1
# diverged: a local commit on top of the recorded commit's parent.
git -C "$LW/libs/diverged" reset -q --hard HEAD~1
write "$LW/libs/diverged/notes.txt" "diverged change 2 (local)"
git -C "$LW/libs/diverged" add -A
commit "$LW/libs/diverged" "diverged: local change"
# unfetched: no remote-tracking refs at all, as if it had never been fetched.
git -C "$LW/libs/unfetched" for-each-ref --format='%(refname)' refs/remotes/ | while read -r ref; do
  git -C "$LW/libs/unfetched" update-ref --no-deref -d "$ref"
done

rm -rf "$SEED"

echo "Fixtures ready."
echo "  working repo: $W"
echo "  uninit clone: $WORK/android-app-uninit"
echo "  pointer lab:  $LW"
echo "  remotes:      $REMOTES"
