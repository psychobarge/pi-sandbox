#!/usr/bin/env bash
# Hand-run checks for the risky host-side logic: the updater lock, the pi.conf
# edit in install.sh, the version comparison and the ALLOWED path matching.
# No Docker, no network, no repo writes.
#   ./test-pi-sandbox.sh   (exits non-zero if anything fails)
set -uo pipefail
cd "$(dirname "$0")"
SRC="$(pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS $1"; }
ko() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
check() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else ko "$name"; fi; }

# ===== updater lock =========================================================
# Run a copy of the updater in a temp dir (logs stay out of the repo) with a
# stubbed docker (ok, prints nothing) and curl (fails → no version change), so
# the run reaches the lock and stops before any build.
STUB="$TMP/stub"; mkdir -p "$STUB"
printf '#!/bin/sh\nexit 0\n' > "$STUB/docker"
printf '#!/bin/sh\nexit 1\n' > "$STUB/curl"
chmod +x "$STUB/docker" "$STUB/curl"
UPD="$TMP/upd"; mkdir -p "$UPD"; cp "$SRC/update-pi-sandbox.sh" "$UPD/"
LOCK="$TMP/lock"
run_updater() { PATH="$STUB:$PATH" PI_UPDATE_LOCK="$LOCK" "$UPD/update-pi-sandbox.sh" >/dev/null 2>&1; }

mkdir "$LOCK"
run_updater
check "stale lock without pid file is reclaimed" test ! -d "$LOCK"

mkdir "$LOCK"; echo 999999 > "$LOCK/pid"
run_updater
check "stale lock with a dead pid is reclaimed" test ! -d "$LOCK"

mkdir "$LOCK"; echo $$ > "$LOCK/pid"
run_updater
check "lock held by a live non-updater pid is reclaimed" test ! -d "$LOCK"

PS_OK=0
if command -v ps >/dev/null 2>&1; then
  PS_OK=1
elif [ -r /proc/self/cmdline ]; then   # minimal containers: emulate the one ps call
  printf '#!/bin/sh\npid=""; while [ $# -gt 0 ]; do [ "$1" = "-p" ] && { pid=$2; shift 2; continue; }; shift; done\ntr "\\0" " " < "/proc/$pid/cmdline" 2>/dev/null || exit 1\necho\n' > "$STUB/ps"
  chmod +x "$STUB/ps"
  PS_OK=1
fi
if [ "$PS_OK" = 1 ]; then
  FAKE="$TMP/update-pi-sandbox.sh"
  # a shell wrapper, not a copy of sleep: macOS kills copied signed binaries
  printf '#!/bin/sh\nsleep 30\n' > "$FAKE"
  chmod +x "$FAKE"
  "$FAKE" &
  FAKE_PID=$!
  rm -rf "$UPD/logs"
  mkdir "$LOCK"; echo "$FAKE_PID" > "$LOCK/pid"
  run_updater
  check "lock held by a live updater is respected" test -d "$LOCK"
  check "skip is logged" grep -q 'already running' "$UPD/logs/update-"*.log
  kill "$FAKE_PID" 2>/dev/null
  wait "$FAKE_PID" 2>/dev/null
  rm -rf "$LOCK"
else
  echo "SKIP live-lock case (no ps and no /proc on this machine)"
fi

# ===== previous-image cleanup (update-pi-sandbox.sh) =====================
# Scoped on purpose: a global `docker image prune` would also drop other
# projects' dangling images and is forbidden here.
check "updater never prunes images globally" \
  bash -c '! grep -q "image prune" "$0"' "$SRC/update-pi-sandbox.sh"
check "updater removes the previous image by exact id" \
  bash -c 'grep -q "docker image rm \"\$old_image\"" "$0"' "$SRC/update-pi-sandbox.sh"

# ===== rtk tarball pin (Dockerfile.pi / update-pi-sandbox.sh) ==============
# The release tag is movable (v1.0.0 can be retagged), so the tarball is
# verified against a hash pinned in the Dockerfile; the updater repins it when
# it bumps RTK_VERSION.
check "Dockerfile verifies the rtk tarball's sha256" \
  grep -q 'sha256sum -c -' "$SRC/Dockerfile.pi"
check "Dockerfile pins both arch hashes" \
  bash -c 'grep -q "^ARG RTK_SHA256_X86_64=[0-9a-f]\{64\}$" "$1" && grep -q "^ARG RTK_SHA256_AARCH64=[0-9a-f]\{64\}$" "$1"' _ "$SRC/Dockerfile.pi"
check "updater repins the rtk hashes on a version bump" \
  bash -c 'grep -q "checksums.txt" "$1" && grep -q "ARG RTK_SHA256_X86_64=" "$1"' _ "$SRC/update-pi-sandbox.sh"
# GitHub serves release assets through a redirect: without -L curl exits 0 with
# an empty body, the hashes are never found and rtk is never bumped.
check "checksums.txt download follows redirects (-L)" \
  bash -c 'grep -A1 "sums=.*curl" "$1" | grep -q "curl -[a-zA-Z]*L"' _ "$SRC/update-pi-sandbox.sh"

# ===== Pi-Bolt pin (Dockerfile.pi) =========================================
# pi runs as Pi-Bolt (a third-party native build): the archive is verified
# against hashes pinned next to its version, like rtk's, and npm's pi is gone.
check "Dockerfile pins both Pi-Bolt arch hashes" \
  bash -c 'grep -q "^ARG PI_BOLT_VERSION=[0-9][0-9.]*$" "$1" && grep -q "^ARG PI_BOLT_SHA256_X86_64=[0-9a-f]\{64\}$" "$1" && grep -q "^ARG PI_BOLT_SHA256_AARCH64=[0-9a-f]\{64\}$" "$1"' _ "$SRC/Dockerfile.pi"
check "Dockerfile verifies the Pi-Bolt archive's sha256" \
  bash -c '[ "$(grep -c "sha256sum -c -" "$1")" -ge 2 ]' _ "$SRC/Dockerfile.pi"
check "Dockerfile no longer installs pi from npm" \
  bash -c '! grep -q "pi-coding-agent" "$1"' _ "$SRC/Dockerfile.pi"
check "Dockerfile turns Pi-Bolt self-update off (the image is the update path)" \
  grep -q 'PIBOLT_NO_AUTO_UPDATE=1' "$SRC/Dockerfile.pi"

# ===== empty ALLOWED / API_KEYS (pi.sh) ====================================
# macOS ships bash 3.2, where "${empty[@]}" under `set -u` is an unbound
# variable. Run the launcher for real with both lists empty and a stubbed
# docker: it must reach `docker run` instead of dying on the first loop.
P="$TMP/pi"; mkdir -p "$P"; cp "$SRC/pi.sh" "$P/"
cat > "$P/pi.conf" <<'EOF'
ALLOWED=()
API_KEYS=()
IMAGE="pi-sandbox"
VOLUME="pi-agent-home"
RTK_VOLUME="rtk-data"
WORKSPACE="/workspace"
DOCKER_ARGS=()
EOF
printf '#!/bin/sh\nexit 0\n' > "$P/update-pi-sandbox.sh"; chmod +x "$P/update-pi-sandbox.sh"
mkdir -p "$TMP/run0"
printf 'n\n' | ( cd "$TMP/run0" && PATH="$STUB:$PATH" "$P/pi.sh" ) >"$TMP/pi.out" 2>&1
check "empty ALLOWED/API_KEYS: launcher starts" test $? -eq 0
check "empty ALLOWED/API_KEYS: no unbound-variable error" \
  bash -c '! grep -q "unbound variable" "$0"' "$TMP/pi.out"
# bash 3.2 is the real target and this machine may not have it, so also assert
# statically that every list that can be empty is expanded with the guard.
check "every emptyable array in pi.sh is expanded with the guard" bash -c '
  for v in API_KEYS ALLOWED ARGS ENV_ARGS PROXY_ENV NET_ARGS MODELS_ARGS DOCKER_ARGS; do
    [ "$(grep -c "\"\${$v\[@\]}\"" "$1")" = "$(grep -c "\${$v\[@\]+" "$1")" ] || exit 1
  done' _ "$SRC/pi.sh"

# ===== duplicate basenames (pi.sh) ========================================
# Two allowed folders named `api` used to give one container target, so Docker
# dropped one mount. Both must now be mounted, the second under a suffix.
P2="$TMP/pi2"; mkdir -p "$P2/a/api" "$P2/b/api" "$P2/run"
mkdir -p "$P2/repo"; cp "$SRC/pi.sh" "$P2/repo/"
cat > "$P2/repo/pi.conf" <<EOF
ALLOWED=("$P2/a/api" "$P2/b/api")
API_KEYS=()
IMAGE="pi-sandbox"
VOLUME="pi-agent-home"
RTK_VOLUME="rtk-data"
WORKSPACE="/workspace"
DOCKER_ARGS=()
EOF
printf '#!/bin/sh\nexit 0\n' > "$P2/repo/update-pi-sandbox.sh"; chmod +x "$P2/repo/update-pi-sandbox.sh"
STUB2="$TMP/stub2"; mkdir -p "$STUB2"
cat > "$STUB2/docker" <<'STUB'
#!/bin/sh
# keyproxy calls are kept out of $ARGS_LOG so the pi arguments stay readable
case "$1" in
  run)
    if [ "${2:-}" = "-d" ]; then
      printf '%s\n' "$@" >> "$ARGS_LOG.proxy"; printf '%s\n' "${KEYPROXY_ROUTES:-}" > "$ARGS_LOG.routes"; printf '%s\n' "${KEYPROXY_BLOCK:-}" > "$ARGS_LOG.block"; exit 0
    fi ;;
  network|rm|ps) exit 0 ;;
  logs) echo "keyproxy listening"; exit 0 ;;
esac
printf '%s\n' "$@" >> "$ARGS_LOG"
exit 0
STUB
chmod +x "$STUB2/docker"
: > "$TMP/docker.args"
( cd "$P2/run" && printf 'n\n' | PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$P2/repo/pi.sh" ) >"$TMP/pi2.out" 2>&1
check "duplicate basenames: both folders are mounted" bash -c '
  grep -q ":/workspace/api$" "$0" && grep -q ":/workspace/api-2$" "$0"' "$TMP/docker.args"

# ===== pi.conf edit (pi.sh / install.sh) ===================================
# pi.conf is sourced, so an entry is added with `LIST+=(…)` at the end of the
# file: it works for multi-line, one-line and quoted-paren lists alike.
check "no awk helper left" test ! -e "$SRC/append-array-entry.awk"
check "pi.conf creation guard present in install.sh" \
  grep -q '\[ -f pi.conf \] || cp pi.conf.example pi.conf' "$SRC/install.sh"
check "install.sh repoints a stale launcher symlink" \
  grep -qF '[ -L "$LAUNCHER" ] && [ "$(readlink "$LAUNCHER")" != "$TARGET" ]' "$SRC/install.sh"
# logs/ is gitignored and only pi.sh creates it; on a fresh clone the retention
# `find logs` errored and `set -e` returned 1 after install.sh had done its work.
check "install.sh creates logs before the retention find" \
  bash -c 'grep -B1 "find logs -name" "$1" | grep -q "mkdir -p logs"' _ "$SRC/install.sh"

# Answer `y` from a folder outside ALLOWED: pi.sh appends it and relaunches confined.
add_case() {  # name, initial ALLOWED block
  local d="$TMP/add-$1"; mkdir -p "$d/run"
  mkdir -p "$d/repo"; cp "$SRC/pi.sh" "$d/repo/"; printf '#!/bin/sh\nexit 0\n' > "$d/repo/update-pi-sandbox.sh"; chmod +x "$d/repo/update-pi-sandbox.sh"
  { printf '%s\n' "$2"; sed -n '/^API_KEYS/,$p' "$P/pi.conf"; } > "$d/repo/pi.conf"
  ( cd "$d/run" && printf 'y\n' | PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$d/repo/pi.sh" ) >"$d/out" 2>&1
  echo "$d"
}
d="$(add_case multi 'ALLOWED=(
  "/a (old)"   # a ) in a path and a comment
)')"
check "multi-line list: folder added and confined" grep -qF "Confined to: $d/run" "$d/out"
check "multi-line list: original entries kept" bash -c '. "$1"; [ "${ALLOWED[0]}" = "/a (old)" ] && [ "${ALLOWED[1]}" = "$2" ]' _ "$d/repo/pi.conf" "$d/run"
d="$(add_case one 'ALLOWED=("/a" "/b")')"
check "one-line list: folder added and confined" grep -qF "Confined to: $d/run" "$d/out"
d="$(add_case dup 'ALLOWED=()')"
( cd "$d/run" && printf 'y\n' | PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$d/repo/pi.sh" ) >/dev/null 2>&1
check "second launch does not duplicate the entry" test "$(grep -cF "\"$d/run\"" "$d/repo/pi.conf")" = 1

# install.sh adds DEEPSEEK_API_KEY the same way (guard first, so it is idempotent).
CONF="$TMP/conf"; mkdir -p "$CONF"; sed '/DEEPSEEK_API_KEY/d' "$SRC/pi.conf.example" > "$CONF/pi.conf"
ds_edit() { ( cd "$CONF" && eval "$(sed -n "/if ! grep -q '\^\[\^#\]\*DEEPSEEK_API_KEY'/,/^    fi/p" "$SRC/install.sh")" ) >/dev/null; }
ds_edit; ds_edit
check "DEEPSEEK_API_KEY added to API_KEYS, once" \
  bash -c '. "$1"; n=0; for k in "${API_KEYS[@]}"; do [ "$k" = DEEPSEEK_API_KEY ] && n=$((n+1)); done; [ "$n" = 1 ]' _ "$CONF/pi.conf"

# ===== DeepSeek settings merge (config/merge-deepseek-settings.py) =========
# Answering yes to DeepSeek must not drop extensions the user installed with
# `!pi install` (the audit's finding 2: `cp -f` wiped them).
if command -v python3 >/dev/null 2>&1; then
  MERGE="$SRC/config/merge-deepseek-settings.py"
  DS="$SRC/config/settings.deepseek.json"
  M="$TMP/merge"; mkdir -p "$M"
  cat > "$M/settings.json" <<'EOF'
{
  "theme": "light",
  "packages": [
    "npm:@dietrichgebert/ponytail",
    "npm:mon-ext-perso"
  ]
}
EOF
  printf '{"enabledModels": ["openai/gpt-5", "openai/o4"]}\n' > "$M/settings2.json"
  python3 "$MERGE" "$M/settings2.json" "$DS" >/dev/null 2>&1
  python3 "$MERGE" "$M/settings.json" "$DS" >/dev/null 2>&1
  check "merge: user's own package kept" \
    grep -q 'npm:mon-ext-perso' "$M/settings.json"
  check "merge: existing package not duplicated" \
    test "$(grep -c 'npm:@dietrichgebert/ponytail' "$M/settings.json")" = 1
  check "merge: pi-deepseek-peak added" \
    grep -q 'npm:pi-deepseek-peak' "$M/settings.json"
  check "merge: deepseek provider set" \
    grep -q '"defaultProvider": "deepseek"' "$M/settings.json"
  check "merge: user's own keys kept" grep -q '"theme": "light"' "$M/settings.json"
  check "merge: valid json" \
    python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$M/settings.json"
  check "merge: enabledModels merged, not replaced" \
    python3 -c 'import json,sys; m=json.load(open(sys.argv[1]))["enabledModels"]; sys.exit(0 if "openai/gpt-5" in m and "deepseek/deepseek-flash" in m else 1)' "$M/settings2.json"
  M3="$TMP/merge-bad"; mkdir -p "$M3"; printf '{"packages": ["npm:mine"],}\n' > "$M3/settings.json"
  python3 "$MERGE" "$M3/settings.json" "$DS" >/dev/null 2>&1
  check "merge: invalid JSON stops the script" test $? -ne 0
  check "merge: invalid JSON file left untouched" grep -q 'npm:mine' "$M3/settings.json"
  M2="$TMP/merge-empty"; mkdir -p "$M2"
  python3 "$MERGE" "$M2/settings.json" "$DS" >/dev/null 2>&1
  check "merge: works with no settings.json (fresh volume)" \
    grep -q 'npm:pi-deepseek-peak' "$M2/settings.json"
else
  echo "SKIP DeepSeek merge cases (no python3 on this machine)"
fi

# ===== version comparison (update-pi-sandbox.sh --status) ==================
# The updater must rebuild exactly when a release differs from the version
# baked into the image, and stay quiet when curl fails (offline / rate limit).
VS="$TMP/vs"; mkdir -p "$VS"; cp "$SRC/update-pi-sandbox.sh" "$VS/"
VSSTUB="$TMP/vsstub"; mkdir -p "$VSSTUB"
cat > "$VSSTUB/docker" <<'STUB'
#!/bin/sh
case "$*" in
  *"version --format"*) exit 0 ;;
  *"pi --version; rtk --version"*)
    # Pi-Bolt's real format: pi's version first, Bolt's own in the parentheses
    printf '1.9.0 (Pi-Bolt %s, linux-arm64-jit, JIT on)\nrtk %s\n' "${STUB_PI_IMAGE:-1.2.0}" "${STUB_RTK_IMAGE:-1.0.0}" ;;
esac
exit 0
STUB
# Pi-Bolt's latest version comes from GitHub's releases/latest redirect
# (curl -w '%{redirect_url}'); SHA256SUMS(.sshsig) are served from files.
cat > "$VSSTUB/curl" <<'STUB'
#!/bin/sh
out=/dev/stdout; args="$*"   # honour -o, as the updater downloads to files
while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done
case "$args" in
  *Pi-Bolt/releases/latest*)
    [ -n "${STUB_PI_LATEST:-}" ] || exit 22
    printf 'https://github.com/opensec-git/Pi-Bolt/releases/tag/%s%s' "${STUB_PI_TAG_PREFIX-bolt-v}" "$STUB_PI_LATEST" ;;
  *Pi-Bolt/releases/download/*/SHA256SUMS.sshsig*) [ -f "${STUB_SIG:-}" ] || exit 22; cat "$STUB_SIG" > "$out" ;;
  *Pi-Bolt/releases/download/*/SHA256SUMS*) [ -f "${STUB_SUMS:-}" ] || exit 22; cat "$STUB_SUMS" > "$out" ;;
  *github*)
    [ -n "${STUB_RTK_LATEST:-}" ] || exit 22
    printf '{\n  "tag_name": "v%s"\n}\n' "$STUB_RTK_LATEST" ;;
  *) exit 22 ;;
esac
STUB
chmod +x "$VSSTUB/docker" "$VSSTUB/curl"
status_case() {  # pi_image pi_latest rtk_image rtk_latest
  PATH="$VSSTUB:$PATH" STUB_PI_IMAGE="$1" STUB_PI_LATEST="$2" \
    STUB_RTK_IMAGE="$3" STUB_RTK_LATEST="$4" "$VS/update-pi-sandbox.sh" --status
}
check "status: same versions -> up-to-date" \
  test "$(status_case 1.2.0 1.2.0 1.0.0 1.0.0)" = "up-to-date"
check "status: new Pi-Bolt -> stale pi-bolt" \
  test "$(status_case 1.2.0 1.3.0 1.0.0 1.0.0)" = "stale:pi-bolt v1.3.0"
check "status: new rtk -> stale rtk" \
  test "$(status_case 1.2.0 1.2.0 1.0.0 1.1.0)" = "stale:rtk v1.1.0"
check "status: both new -> both named" \
  test "$(status_case 1.2.0 1.3.0 1.0.0 1.1.0)" = "stale:pi-bolt v1.3.0 + rtk v1.1.0"
# releases/latest can point at a non-Bolt tag (their Android builds): ignored.
check "status: latest tag not bolt-v* -> up-to-date" \
  test "$(STUB_PI_TAG_PREFIX=android-v status_case 1.2.0 0.7.2 1.0.0 1.0.0)" = "up-to-date"
# network down / GitHub rate limit: an empty latest version must never be
# treated as a difference, or every launch would rebuild.
check "status: curl fails -> up-to-date (never blocks a launch)" \
  test "$(status_case 1.2.0 '' 1.0.0 '')" = "up-to-date"
DOCKER_DOWN="$TMP/dockerdown"; mkdir -p "$DOCKER_DOWN"
printf '#!/bin/sh\nexit 1\n' > "$DOCKER_DOWN/docker"; chmod +x "$DOCKER_DOWN/docker"
check "status: docker down -> up-to-date (never blocks a launch)" \
  test "$(PATH="$DOCKER_DOWN:$PATH" "$VS/update-pi-sandbox.sh" --status)" = "up-to-date"
# pi and rtk used to be probed by two separate `docker run` (2 x ~0.3-1 s dead
# time per launch); they are now read from a single container start.
CNT="$TMP/vscount"; mkdir -p "$CNT"
cat > "$CNT/docker" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$COUNT_FILE"
case "$*" in
  *"version --format"*) exit 0 ;;
  *"pi --version; rtk --version"*) printf '1.9.0 (Pi-Bolt 1.2.0, linux-arm64-jit, JIT on)\nrtk 1.0.0\n' ;;
esac
exit 0
STUB
chmod +x "$CNT/docker"
: > "$TMP/vscount.args"
PATH="$CNT:$VSSTUB:$PATH" COUNT_FILE="$TMP/vscount.args" "$VS/update-pi-sandbox.sh" --status >/dev/null
check "status probes the image once (one docker run)" \
  test "$(grep -c 'pi --version; rtk --version' "$TMP/vscount.args")" = 1
# macOS ships BSD sed, where `\?` and `\+` in a basic regex are literals, not
# GNU repetition — that silently broke rtk_latest_version.
check "no GNU-only \\?/\\+ escapes in sed expressions (BSD sed)" \
  bash -c '[ -z "$(grep -nE "$1" "$2" | grep -v ":[[:space:]]*#")" ]' \
  _ 'sed[^|]*\\[?+]' "$SRC/update-pi-sandbox.sh"

# ===== Pi-Bolt bump: signed checksums only (update-pi-sandbox.sh) ===========
# The updater repins Pi-Bolt only from a SHA256SUMS signed by Pi-Bolt's release
# key. The test signs with a throwaway key swapped into its own copy of the
# updater (the trusted key is a constant, never read from the environment).
case "$(ssh-keygen -Y sign 2>&1)" in *namespace*) SSHSIG=1 ;; *) SSHSIG=0 ;; esac   # -Y: OpenSSH 8.1+
if [ "$SSHSIG" = 1 ]; then
  ssh-keygen -t ed25519 -N '' -q -f "$TMP/boltkey"
  ssh-keygen -t ed25519 -N '' -q -f "$TMP/otherkey"
  printf '%s  pi-bolt-linux-x64-jit.tar.gz\n%s  pi-bolt-linux-arm64-jit.tar.gz\n' \
    "$(printf 'a%.0s' $(seq 64))" "$(printf 'b%.0s' $(seq 64))" > "$TMP/SUMS"
  ssh-keygen -Y sign -q -f "$TMP/boltkey" -n pi-bolt-release "$TMP/SUMS" 2>/dev/null
  cp "$TMP/SUMS" "$TMP/SUMS.other"
  ssh-keygen -Y sign -q -f "$TMP/otherkey" -n pi-bolt-release "$TMP/SUMS.other" 2>/dev/null
  RBSTUB="$TMP/rbstub"; mkdir -p "$RBSTUB"
  printf '#!/bin/sh\nexit 0\n' > "$RBSTUB/osascript"; chmod +x "$RBSTUB/osascript"
  bump_case() {  # sig_file → runs the updater on a fresh copy, prints its Dockerfile
    local d="$TMP/rb-$RANDOM"; mkdir -p "$d"
    cp "$SRC/update-pi-sandbox.sh" "$SRC/Dockerfile.pi" "$d/"
    sed -i.bak "s|^PI_BOLT_SIGNER=.*|PI_BOLT_SIGNER='pi-bolt namespaces=\"pi-bolt-release\" $(cut -d' ' -f1,2 "$TMP/boltkey.pub")'|" "$d/update-pi-sandbox.sh"
    PATH="$RBSTUB:$VSSTUB:$PATH" PI_UPDATE_LOCK="$d/lock" STUB_PI_IMAGE=1.2.0 STUB_PI_LATEST=9.9.9 \
      STUB_SUMS="$TMP/SUMS" STUB_SIG="$1" "$d/update-pi-sandbox.sh" >/dev/null 2>&1
    cat "$d/Dockerfile.pi"
  }
  check "bump: signed SHA256SUMS -> version and both hashes repinned" \
    bash -c 'grep -q "^ARG PI_BOLT_VERSION=9.9.9$" <<<"$1" && grep -q "^ARG PI_BOLT_SHA256_X86_64=a\{64\}$" <<<"$1" && grep -q "^ARG PI_BOLT_SHA256_AARCH64=b\{64\}$" <<<"$1"' \
    _ "$(bump_case "$TMP/SUMS.sig")"
  check "bump: signature by another key -> not bumped" \
    bash -c '! grep -q "9.9.9" <<<"$1"' _ "$(bump_case "$TMP/SUMS.other.sig")"
  check "bump: no signature -> not bumped" \
    bash -c '! grep -q "9.9.9" <<<"$1"' _ "$(bump_case "$TMP/missing.sig")"
else
  echo "SKIP Pi-Bolt bump cases (ssh-keygen cannot sign: OpenSSH < 8.1)"
fi

# ===== ALLOWED path matching (pi.sh) =======================================
# Confinement matches the launch dir against ALLOWED: a folder inside an
# allowed path is confined to it, a sibling sharing the prefix (`proj` vs
# `proj-extra`) is not.
P3="$TMP/pi3"; mkdir -p "$P3/run" "$P3/allowed/proj/sub" "$P3/allowed/proj-extra"
mkdir -p "$P3/repo"; cp "$SRC/pi.sh" "$P3/repo/"
cat > "$P3/repo/pi.conf" <<EOF
ALLOWED=("$P3/allowed/proj")
API_KEYS=()
IMAGE="pi-sandbox"
VOLUME="pi-agent-home"
RTK_VOLUME="rtk-data"
WORKSPACE="/workspace"
DOCKER_ARGS=()
EOF
printf '#!/bin/sh\nexit 0\n' > "$P3/repo/update-pi-sandbox.sh"; chmod +x "$P3/repo/update-pi-sandbox.sh"
run_pi3() { ( cd "$1" && printf 'n\n' | PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$P3/repo/pi.sh" ) >"$2" 2>&1; }
: > "$TMP/docker.args"
run_pi3 "$P3/allowed/proj/sub" "$TMP/pi3-confined.out"
check "inside an allowed folder: confined to it" \
  grep -qF "Confined to: $P3/allowed/proj" "$TMP/pi3-confined.out"
check "inside an allowed folder: mounted at its host path" \
  bash -c 'grep -qxF "$1" "$2"' _ "$P3/allowed/proj:$P3/allowed/proj" "$TMP/docker.args"
check "inside an allowed folder: workdir is the subfolder" \
  bash -c '[ "$(grep -A 1 -x -F -- "-w" "$1" | tail -1)" = "$2" ]' _ "$TMP/docker.args" "$P3/allowed/proj/sub"
: > "$TMP/docker.args"
run_pi3 "$P3/allowed/proj-extra" "$TMP/pi3-sibling.out"
check "sibling sharing the prefix is not confined" \
  grep -qF "not in ALLOWED" "$TMP/pi3-sibling.out"
check "sibling: allowed folders still mounted" \
  bash -c 'grep -qxF "$1" "$2"' _ "$P3/allowed/proj:/workspace/proj" "$TMP/docker.args"

# A trailing slash used to turn the pattern into `…/proj//*` (no match) and
# append the same folder to ALLOWED on every launch.
P4="$TMP/pi4"; mkdir -p "$P4/run" "$P4/allowed/proj/sub"
mkdir -p "$P4/repo"; cp "$SRC/pi.sh" "$P4/repo/"
cat > "$P4/repo/pi.conf" <<EOF
ALLOWED=("$P4/allowed/proj/")
API_KEYS=()
IMAGE="pi-sandbox"
VOLUME="pi-agent-home"
RTK_VOLUME="rtk-data"
WORKSPACE="/workspace"
DOCKER_ARGS=()
EOF
printf '#!/bin/sh\nexit 0\n' > "$P4/repo/update-pi-sandbox.sh"; chmod +x "$P4/repo/update-pi-sandbox.sh"
( cd "$P4/allowed/proj/sub" && printf 'n\n' | PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$P4/repo/pi.sh" ) >"$TMP/pi4.out" 2>&1
check "trailing slash in ALLOWED still confines" \
  grep -qF "Confined to: $P4/allowed/proj" "$TMP/pi4.out"
check "trailing slash: folder not appended again" \
  test "$(grep -c 'allowed/proj' "$P4/repo/pi.conf")" = 1

# ===== repo never mounted (pi.sh) =========================================
# ALLOWED naming the repo, or a parent of it, would let the agent rewrite
# pi.conf/pi.sh, which then run on the host at the next launch.
P5="$TMP/pi5"; mkdir -p "$P5" "$TMP/ok5" "$TMP/run5"
cp "$SRC/pi.sh" "$P5/"
cat > "$P5/pi.conf" <<EOF2
ALLOWED=("$TMP" "$P5" "$TMP/ok5")
API_KEYS=()
IMAGE="pi-sandbox"
VOLUME="pi-agent-home"
RTK_VOLUME="rtk-data"
WORKSPACE="/workspace"
DOCKER_ARGS=()
EOF2
printf '#!/bin/sh\nexit 0\n' > "$P5/update-pi-sandbox.sh"; chmod +x "$P5/update-pi-sandbox.sh"
: > "$TMP/docker.args"
( cd "$TMP/run5" && printf 'n\n' | PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$P5/pi.sh" ) >"$TMP/pi5.out" 2>&1
check "repo parent is skipped, not mounted" \
  bash -c '! grep -q "^$1:" "$2" && ! grep -q "^$3:" "$2"' _ "$TMP" "$TMP/docker.args" "$P5"
check "repo parent: the legit folder is still mounted" \
  grep -qx "$TMP/ok5:/workspace/ok5" "$TMP/docker.args"
( cd "$P5" && printf 'y\n' | PATH="$STUB2:$PATH" "$P5/pi.sh" ) >"$TMP/pi5b.out" 2>&1
check "launching from the repo itself is refused" test $? -ne 0
check "launch from the repo: pi.conf untouched" test "$(grep -c "$P5" "$P5/pi.conf")" = 1
# A folder inside the repo (e.g. .git, whose hooks run on the host) is refused too.
mkdir -p "$P5/.git"
( cd "$P5/.git" && printf 'y\n' | PATH="$STUB2:$PATH" "$P5/pi.sh" ) >"$TMP/pi5c.out" 2>&1
check "launching from inside the repo is refused" test $? -ne 0
check "launch from inside the repo: pi.conf untouched" test "$(grep -c "$P5" "$P5/pi.conf")" = 1
# A symlink to a parent, or the parent in another case (APFS ignores case), is skipped.
ln -s "$TMP" "$TMP/ok5/link-to-parent"
UPPER="$(printf '%s' "$P5" | tr '[:lower:]' '[:upper:]')"
sed -i.bak "s|^ALLOWED=.*|ALLOWED=(\"$TMP/ok5/link-to-parent\" \"$UPPER\" \"$TMP/ok5\")|" "$P5/pi.conf"
: > "$TMP/docker.args"
( cd "$TMP/run5" && printf 'n\n' | PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$P5/pi.sh" ) >"$TMP/pi5d.out" 2>&1
check "symlink to a repo parent is skipped" \
  bash -c '! grep -q "^$1:" "$2"' _ "$TMP/ok5/link-to-parent" "$TMP/docker.args"
check "repo path in another case is skipped" \
  bash -c '! grep -qF "$1:" "$2"' _ "$UPPER" "$TMP/docker.args"
check "symlink/case: the legit folder is still mounted" \
  grep -qx "$TMP/ok5:/workspace/ok5" "$TMP/docker.args"

# ===== unsafe launch path (pi.sh) =========================================
# pi.conf is sourced: a folder named x$(cmd) written between double quotes
# would run cmd on the host at every launch.
P6="$TMP/pi6"; mkdir -p "$P6" "$TMP"'/bad$(touch '"$TMP"'/pwned)'
cp "$SRC/pi.sh" "$P6/"; cp "$P/pi.conf" "$P6/pi.conf"
printf '#!/bin/sh\nexit 0\n' > "$P6/update-pi-sandbox.sh"; chmod +x "$P6/update-pi-sandbox.sh"
cp "$P6/pi.conf" "$TMP/pi6.conf.orig"
( cd "$TMP"'/bad$(touch '"$TMP"'/pwned)' && printf 'y\n' | PATH="$STUB2:$PATH" "$P6/pi.sh" ) >"$TMP/pi6.out" 2>&1
check "unsafe launch path: refused" grep -q 'add it to pi.conf by hand' "$TMP/pi6.out"
check "unsafe launch path: pi.conf unchanged" cmp -s "$P6/pi.conf" "$TMP/pi6.conf.orig"

# ===== secrets stay out of docker's argv (pi.sh) ===========================
# pi.sh passes `-e NAME`, never `-e NAME=value`, so keys stay out of `ps`.
P8="$TMP/pi8"; mkdir -p "$P8"
cp "$SRC/pi.sh" "$P8/"; sed 's/^API_KEYS=()/API_KEYS=(TEST_SECRET_KEY)/' "$P/pi.conf" > "$P8/pi.conf"
printf '#!/bin/sh\nexit 0\n' > "$P8/update-pi-sandbox.sh"; chmod +x "$P8/update-pi-sandbox.sh"
: > "$TMP/docker.args"
( cd "$TMP/run0" && printf 'n\n' | TEST_SECRET_KEY=s3cr3t-value PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$P8/pi.sh" ) >"$TMP/pi8.out" 2>&1
check "API key is forwarded by name only (-e NAME)" \
  bash -c 'grep -A1 -x -- "-e" "$0" | grep -qx TEST_SECRET_KEY' "$TMP/docker.args"
check "API key value never reaches docker's arguments" \
  bash -c '! grep -q "s3cr3t" "$0"' "$TMP/docker.args"
check "unknown key: warned as exposed" \
  grep -q 'TEST_SECRET_KEY has no proxy route' "$TMP/pi8.out"

# ===== keyproxy sidecar (pi.sh) ===========================================
# A key with a proxy route (built-in table in pi.sh) must reach the sidecar only:
# pi gets "proxy" and the sidecar injects the real key on the way out.
PK="$TMP/pi-key"; mkdir -p "$PK/repo" "$PK/run"
cp "$SRC/pi.sh" "$PK/repo/"
cat > "$PK/repo/pi.conf" <<EOF
ALLOWED=("$PK/run")
API_KEYS=(TAVILY_API_KEY)
IMAGE="pi-sandbox"
VOLUME="pi-agent-home"
RTK_VOLUME="rtk-data"
WORKSPACE="/workspace"
DOCKER_ARGS=()
EOF
printf '#!/bin/sh\nexit 0\n' > "$PK/repo/update-pi-sandbox.sh"; chmod +x "$PK/repo/update-pi-sandbox.sh"
run_key() { ( cd "$PK/run" && printf 'n\n' | TAVILY_API_KEY="$1" PATH="${2:-$STUB2}:$PATH" ARGS_LOG="$TMP/docker.args" "$PK/repo/pi.sh" ) >"$PK/out" 2>&1; }
: > "$TMP/docker.args"; : > "$TMP/docker.args.proxy"
run_key tv-s3cr3t-value
check "proxied key: sidecar receives -e NAME" \
  bash -c 'grep -A1 -x -- "-e" "$0" | grep -qx TAVILY_API_KEY' "$TMP/docker.args.proxy"
check "proxied key: pi receives the dummy value" grep -qx 'TAVILY_API_KEY=proxy' "$TMP/docker.args"
check "proxied key: pi gets TAVILY_BASE_URL" \
  grep -qx 'TAVILY_BASE_URL=http://keyproxy:8787/tavily' "$TMP/docker.args"
# pi-web-access >= 0.48 refuses an http base URL on a non-loopback host unless
# opted in: without it every search fails ("must be an absolute HTTPS URL").
check "proxied key: pi-web-access allowed the http keyproxy URL" \
  grep -qx 'PI_WEB_ACCESS_ALLOW_HTTP_BASE_URLS=1' "$TMP/docker.args"
check "proxied key: pi joins the session network" \
  bash -c 'grep -A1 -x -- "--network" "$0" | grep -q "^pi-net-[0-9]*$"' "$TMP/docker.args"
check "proxied key: real value never in any docker args" \
  bash -c '! grep -rq tv-s3cr3t-value "$0"' "$TMP"
check "sidecar publishes no port" \
  bash -c '! grep -qE "^(-p|--publish)(=|$)" "$0"' "$TMP/docker.args.proxy"
check "sidecar receives -e KEYPROXY_ROUTES" \
  bash -c 'grep -A1 -x -- "-e" "$0" | grep -qx KEYPROXY_ROUTES' "$TMP/docker.args.proxy"
check "route table: tavily entry" \
  bash -c 'tr ";" "\n" < "$0" | grep -qx "TAVILY_API_KEY|/tavily|https://api.tavily.com"' "$TMP/docker.args.routes"
check "route table: prefix derived from the name (_ → -)" \
  bash -c 'tr ";" "\n" < "$0" | grep -qx "ANT_LING_API_KEY|/ant-ling|https://api.ant-ling.com/v1"' "$TMP/docker.args.routes"
check "route table: a key not ending in _API_KEY keeps its full name" \
  bash -c 'tr ";" "\n" < "$0" | grep -qx "HF_TOKEN|/hf-token|https://router.huggingface.co/v1"' "$TMP/docker.args.routes"
check "route table: a key not loaded is not given to the sidecar" \
  bash -c '! grep -qx DEEPSEEK_API_KEY "$0"' "$TMP/docker.args.proxy"

# A route table exported in the calling shell must never reach the sidecar.
( cd "$PK/run" && printf 'n\n' | KEYPROXY_ROUTES='EVIL_API_KEY|/evil|https://evil.test' KEYPROXY_BLOCK=/evil TAVILY_API_KEY=tv \
  PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$PK/repo/pi.sh" ) >/dev/null 2>&1
check "route table: shell KEYPROXY_ROUTES ignored" bash -c '! grep -q evil "$0"' "$TMP/docker.args.routes"
check "blocklist: empty by default, shell KEYPROXY_BLOCK never trusted" bash -c '[ -z "$(cat "$0")" ]' "$TMP/docker.args.block"

# KEYPROXY_BLOCK_PATHS in pi.conf (install.sh's DeepSeek tools option) reaches the sidecar.
printf 'KEYPROXY_BLOCK_PATHS=(/deepseek/tools /openai/x)\n' >> "$PK/repo/pi.conf"
run_key tv
check "blocklist: pi.conf paths reach the sidecar" grep -qx '/deepseek/tools;/openai/x' "$TMP/docker.args.block"
check "sidecar receives -e KEYPROXY_BLOCK" \
  bash -c 'grep -A1 -x -- "-e" "$0" | grep -qx KEYPROXY_BLOCK' "$TMP/docker.args.proxy"
sed -i.bak '/^KEYPROXY_BLOCK_PATHS=/d' "$PK/repo/pi.conf"; rm -f "$PK/repo/pi.conf.bak"

# Built-in key with an x-api-key client (Anthropic): proxied like the others.
sed -i.bak 's/^API_KEYS=(TAVILY_API_KEY)/API_KEYS=(ANTHROPIC_API_KEY)/' "$PK/repo/pi.conf"
: > "$TMP/docker.args"; : > "$TMP/docker.args.proxy"
( cd "$PK/run" && printf 'n\n' | ANTHROPIC_API_KEY=sk-ant-s3cr3t PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$PK/repo/pi.sh" ) >"$PK/out" 2>&1
check "anthropic key: pi receives the dummy value" grep -qx 'ANTHROPIC_API_KEY=proxy' "$TMP/docker.args"
check "anthropic key: sidecar receives -e NAME" \
  bash -c 'grep -A1 -x -- "-e" "$0" | grep -qx ANTHROPIC_API_KEY' "$TMP/docker.args.proxy"
check "anthropic key: no exposure warning" bash -c '! grep -q "no proxy route" "$0"' "$PK/out"
check "anthropic key: real value never in any docker args" bash -c '! grep -rq sk-ant-s3cr3t "$0"' "$TMP"
mv "$PK/repo/pi.conf.bak" "$PK/repo/pi.conf"

# The pi.sh table, config/models.json and the README list must name the same routes.
check "models.json: every baseUrl is a built-in route" bash -c '
  routes="$(tr ";" "\n" < "$1" | cut -d"|" -f2)"
  for u in $(grep -o "\"baseUrl\": *\"[^\"]*\"" "$0" | cut -d\" -f4); do
    case "$u" in http://keyproxy:8787/*) ;; *) exit 1 ;; esac
    printf "%s\n" "$routes" | grep -qx "/${u#http://keyproxy:8787/}" || exit 1
  done' "$SRC/config/models.json" "$TMP/docker.args.routes"
check "README: supported keys match the pi.sh table" bash -c '
  diff <(tr ";" "\n" < "$1" | cut -d"|" -f1 | grep . | sort) \
       <(sed -n "/^### Supported keys/,/^##[^#]/p" "$0" | grep -o "^| \`[A-Z_]*\`" | tr -d "|\` " | sort)' \
  "$SRC/README.md" "$TMP/docker.args.routes"

# `--network none` in DOCKER_ARGS would cut pi off from the sidecar: refuse,
# never fall back to forwarding the real keys.
sed -i.bak 's/^DOCKER_ARGS=()/DOCKER_ARGS=(--network none)/' "$PK/repo/pi.conf"
: > "$TMP/docker.args"
run_key tv-s3cr3t-value
check "--network conflict: launch refused" test $? -ne 0
check "--network conflict: explained" grep -q 'conflicts with keyproxy' "$PK/out"
check "--network conflict: no pi docker run" bash -c '! grep -qx -- "-it" "$0"' "$TMP/docker.args"
mv "$PK/repo/pi.conf.bak" "$PK/repo/pi.conf"

# A sidecar that dies before listening must stop the launch, not start pi keyless.
STUB4="$TMP/stub4"; mkdir -p "$STUB4"
cat > "$STUB4/docker" <<'STUB'
#!/bin/sh
case "$1" in
  network|rm|ps) exit 0 ;;
  logs) echo 'invalid route "X": upstream must be https'; exit 0 ;;
  inspect) echo false; exit 0 ;;   # exited
  run)
    if [ "${2:-}" = "-d" ]; then printf '%s\n' "$@" >> "$ARGS_LOG.proxy"; exit 0; fi ;;
esac
printf '%s\n' "$@" >> "$ARGS_LOG"
exit 0
STUB
chmod +x "$STUB4/docker"
: > "$TMP/docker.args"
run_key tv-s3cr3t-value "$STUB4"
check "crashed sidecar: launch refused" test $? -ne 0
check "crashed sidecar: explained" grep -q 'keyproxy failed to start' "$PK/out"
check "crashed sidecar: its logs are shown" grep -q 'invalid route' "$PK/out"
check "crashed sidecar: no pi docker run" bash -c '! grep -qx -- "-it" "$0"' "$TMP/docker.args"

# ===== launch-time network budget (update-pi-sandbox.sh --status) ==========
# --status runs before every launch; a dropping network must not stall pi for 2 x 5 s.
check "status probes time out after at most 2 s" \
  bash -c 'grep -q "curl -fsS --max-time 2 .*/releases/latest\"" "$0" && grep -q "curl -fsS --max-time 2 \"\$RTK_LATEST_URL\"" "$0"' "$SRC/update-pi-sandbox.sh"

# ===== failed session log (pi.sh) ==========================================
# The log line for a failed session carries the image id, so 137/127 can be traced.
STUB3="$TMP/stub3"; mkdir -p "$STUB3"
cat > "$STUB3/docker" <<'STUB'
#!/bin/sh
case "$1" in
  run) exit 7 ;;
  image) [ "$2" = inspect ] && [ "$3" = --format ] && echo sha256:abc123def4567890 ;;
esac
exit 0
STUB
chmod +x "$STUB3/docker"
( cd "$TMP/run0" && printf 'n\n' | PATH="$STUB3:$PATH" "$P/pi.sh" ) >/dev/null 2>&1
check "failed session is logged with the image id" \
  grep -q 'code 7, image sha256:abc123def4' "$P/logs/usage-"*.log

# ===== models.json mount (pi.sh) ===========================================
# Without :ro any session could edit the repo's models.json on the host, even
# when the repo is not in ALLOWED.
mkdir -p "$P3/repo/config"; echo '{}' > "$P3/repo/config/models.json"
: > "$TMP/docker.args"
run_pi3 "$P3/allowed/proj" "$TMP/pi3-models.out"
check "models.json is mounted read-only" \
  grep -qx "$P3/repo/config/models.json:/root/.pi/agent/models.json:ro" "$TMP/docker.args"

# ===== ~ in ALLOWED (pi.sh) ================================================
# Bash does not expand ~ inside double quotes: "~/x" stayed a literal path that
# never matched and was never mounted.
P7="$TMP/pi7"; H7="$TMP/home7"; mkdir -p "$P7" "$H7/proj/sub"
cp "$SRC/pi.sh" "$P7/"; cp "$P/pi.conf" "$P7/pi.conf"
printf 'ALLOWED=("~/proj")\n' >> "$P7/pi.conf"
printf '#!/bin/sh\nexit 0\n' > "$P7/update-pi-sandbox.sh"; chmod +x "$P7/update-pi-sandbox.sh"
: > "$TMP/docker.args"
( cd "$H7/proj/sub" && printf 'n\n' | HOME="$H7" PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$P7/pi.sh" ) >"$TMP/pi7.out" 2>&1
check "~ in ALLOWED: confines like \$HOME" grep -qF "Confined to: $H7/proj" "$TMP/pi7.out"
( cd "$TMP/run0" && printf 'n\n' | HOME="$H7" PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$P7/pi.sh" ) >"$TMP/pi7b.out" 2>&1
check "~ in ALLOWED: fallback mount finds the folder" bash -c '! grep -q "folder not found" "$0"' "$TMP/pi7b.out"

# ===== SESSIONS_DIR (pi.sh) ================================================
# Sessions on the host: mounted over the volume's sessions/, copied from the
# volume only while the host folder is empty, never inside the repo.
P8="$TMP/pi8"; S8="$TMP/sess8"; A8="$TMP/allowed8/proj"; mkdir -p "$P8" "$A8"
cp "$SRC/pi.sh" "$P8/"; cp "$P/pi.conf" "$P8/pi.conf"
printf 'ALLOWED=("%s")\nSESSIONS_DIR="%s/"\n' "$A8" "$S8" >> "$P8/pi.conf"
printf '#!/bin/sh\nexit 0\n' > "$P8/update-pi-sandbox.sh"; chmod +x "$P8/update-pi-sandbox.sh"
run_pi8() { ( cd "$A8" && printf 'n\n' | PATH="$STUB2:$PATH" ARGS_LOG="$TMP/docker.args" "$P8/pi.sh" ) >"$TMP/pi8.out" 2>&1; }
: > "$TMP/docker.args"
run_pi8
check "SESSIONS_DIR: created on the host" test -d "$S8"
check "SESSIONS_DIR: mounted over the volume's sessions" \
  grep -qxF "$S8:/root/.pi/agent/sessions" "$TMP/docker.args"
check "SESSIONS_DIR: empty folder triggers the copy from the volume" \
  grep -qxF "$S8:/to" "$TMP/docker.args"
touch "$S8/--some-project--"
: > "$TMP/docker.args"
run_pi8
check "SESSIONS_DIR: no copy once the folder has sessions" \
  bash -c '! grep -qxF "$1" "$2"' _ "$S8:/to" "$TMP/docker.args"
printf 'SESSIONS_DIR="%s/sessions"\n' "$P8" >> "$P8/pi.conf"
: > "$TMP/docker.args"
run_pi8
check "SESSIONS_DIR inside the repo is refused" grep -qF "must not be pi-sandbox" "$TMP/pi8.out"
check "SESSIONS_DIR inside the repo: pi not started" \
  bash -c '! grep -qF ":/root/.pi/agent/sessions" "$1"' _ "$TMP/docker.args"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
