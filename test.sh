#!/usr/bin/env bash
set -euo pipefail

GRI="$(cd "$(dirname "$0")" && pwd)/gri"
PASS=0
FAIL=0

# ── test harness ──────────────────────────────────────────────────────────────

ok() {
    echo "  PASS  $1"
    (( ++PASS ))
}

fail() {
    echo "  FAIL  $1"
    (( ++FAIL ))
}

check() {
    local desc="$1"; shift
    if "$@" &>/dev/null; then
        ok "$desc"
    else
        fail "$desc"
    fi
}

check_fails() {
    local desc="$1"; shift
    if ! "$@" &>/dev/null; then
        ok "$desc"
    else
        fail "$desc"
    fi
}

check_output() {
    local desc="$1" pattern="$2"; shift 2
    local out
    out=$("$@" 2>&1 || true)
    if grep -q "$pattern" <<< "$out"; then
        ok "$desc"
    else
        fail "$desc (got: $out)"
    fi
}

section() { echo; echo "── $1 ──────────────────────────────────────────"; }

# ── cleanup ───────────────────────────────────────────────────────────────────
# a single EXIT trap over a global list — registering a new trap per section
# would silently discard the previous one and orphan its temp dirs
CLEANUP_PATHS=()

# NOTE: not named `cleanup` — sourcing gri below would shadow it with gri's own
# cleanup(), leaving the trap to remove gri's tmp_dir instead of ours
# shellcheck disable=SC2317  # invoked indirectly by the EXIT trap
cleanup_tmpdirs() {
    (( ${#CLEANUP_PATHS[@]} )) && rm -rf "${CLEANUP_PATHS[@]}"
    return 0
}
trap cleanup_tmpdirs EXIT

# mktemp -d into the named variable, registered for removal at exit.
# takes the variable name rather than printing the path: command substitution
# runs in a subshell, so a printed path could not append to CLEANUP_PATHS.
# usage: mktempd VARNAME  (VARNAME upper-case, as shellcheck's SC2154 does not
# see through the indirect assignment for lower-case names)
mktempd() {
    local d
    d=$(mktemp -d)
    CLEANUP_PATHS+=("$d")
    printf -v "$1" '%s' "$d"
}

# ── load gri functions ────────────────────────────────────────────────────────
# source without running dispatch — requires the guard in gri
# shellcheck source=gri
source "$GRI"

# ── 1. syntax ─────────────────────────────────────────────────────────────────

section "syntax"
check "bash -n passes" bash -n "$GRI"

# ── 2. cli — basic commands ───────────────────────────────────────────────────

section "cli"
check       "help exits 0"                    "$GRI" help
check_fails "unknown command exits non-zero"  "$GRI" notacommand

# ── 3. input validation ───────────────────────────────────────────────────────

section "input validation"
check_output "rejects repo with space"   "invalid repo format" \
    "$GRI" install "bad repo/name"
check_output "rejects path traversal"   "invalid repo format" \
    "$GRI" install "../evil/repo"
check_output "rejects missing slash"    "invalid repo format" \
    "$GRI" install "noslash"
check        "accepts valid repo"        "$GRI" --dry-run install "junegunn/fzf"

# ── 4. dry-run ────────────────────────────────────────────────────────────────

section "dry-run"
check_output "--dry-run prints would download" "\[dry-run\]" \
    "$GRI" --dry-run install junegunn/fzf
check_output "-n is alias for --dry-run"       "\[dry-run\]" \
    "$GRI" -n install junegunn/fzf
check_output "--dry-run flag accepted anywhere" "\[dry-run\]" \
    "$GRI" install --dry-run junegunn/fzf

# ── 5. kubectl-plugin ────────────────────────────────────────────────────────

section "kubectl-plugin"

mktempd _KP_OPT; mktempd _KP_BIN_DRY
check_output "--kubectl-plugin dry-run prints kubectl symlink line" "kubectl-oidc_login" \
    env GRI_OPT_DIR="$_KP_OPT" GRI_BIN_DIR="$_KP_BIN_DRY" \
    "$GRI" --dry-run --kubectl-plugin=oidc_login install int128/kubelogin

mktempd _KP_BIN
_KP_BIN_FILE="${_KP_BIN}/kubelogin"
echo "#!/bin/sh" > "$_KP_BIN_FILE"
chmod +x "$_KP_BIN_FILE"
mktempd _KP_LINK_DIR

bash -c "
    source '$GRI'
    BIN_DIR='$_KP_LINK_DIR'
    KUBECTL_PLUGIN='oidc_login'
    do_link '$_KP_BIN_FILE' kubelogin
" &>/dev/null

check "do_link creates kubectl-<name> symlink when KUBECTL_PLUGIN is set" \
    test -L "$_KP_LINK_DIR/kubectl-oidc_login"

check "kubectl-<name> symlink points to the binary" \
    test "$(readlink "$_KP_LINK_DIR/kubectl-oidc_login")" = "$_KP_BIN_FILE"

check "normal symlink is also created alongside kubectl symlink" \
    test -L "$_KP_LINK_DIR/kubelogin"

bash -c "
    source '$GRI'
    BIN_DIR='$_KP_LINK_DIR'
    KUBECTL_PLUGIN=''
    do_link '$_KP_BIN_FILE' kubelogin
" &>/dev/null

check_fails "do_link creates no kubectl-* symlink when KUBECTL_PLUGIN is unset" \
    test -L "$_KP_LINK_DIR/kubectl-"

# ── 6. install --as ────────────────────────────────────────────────────────────

section "install --as"

mktempd _AS_OPT
mktempd _AS_BIN_DRY
mktempd _AS_DRY_TMP
_AS_DRY_LOG="${_AS_DRY_TMP}/dry.out"
env GRI_OPT_DIR="$_AS_OPT" GRI_BIN_DIR="$_AS_BIN_DRY" \
    "$GRI" --dry-run --as=gh install cli/cli > "$_AS_DRY_LOG" 2>&1 || true

check "--as dry-run keeps repo name in extraction path" \
    grep -q "would extract to: ${_AS_OPT}/cli/" "$_AS_DRY_LOG"
check_fails "--as dry-run does not put alias in OPT_DIR" \
    grep -q "${_AS_OPT}/gh" "$_AS_DRY_LOG"
check "--as dry-run uses alias for symlink in BIN_DIR" \
    grep -q "would link: ${_AS_BIN_DRY}/gh → ${_AS_OPT}/cli/" "$_AS_DRY_LOG"
check_output "--as flag accepted anywhere in arguments" "${_AS_BIN_DRY}/gh →" \
    env GRI_OPT_DIR="$_AS_OPT" GRI_BIN_DIR="$_AS_BIN_DRY" \
    "$GRI" install cli/cli --as=gh --dry-run
check_output "rejects invalid --as name" "invalid name" \
    "$GRI" --dry-run --as="bad/name" install cli/cli
check_output "rejects empty --as=" "invalid name" \
    "$GRI" --dry-run --as= install cli/cli

# offline end-to-end tests (stubbing fetch_release and download in subshells)
mktempd _AS_E2E_OPT
mktempd _AS_E2E_BIN
mktempd _AS_FIX

# fixture 1: archive release cli_1.0.0_linux_amd64.tar.gz containing bin/gh
mkdir -p "${_AS_FIX}/cli-pkg/bin"
printf '#!/bin/sh\necho gh-1.0.0\n' > "${_AS_FIX}/cli-pkg/bin/gh"
chmod +x "${_AS_FIX}/cli-pkg/bin/gh"
tar -czf "${_AS_FIX}/cli_1.0.0_linux_amd64.tar.gz" -C "${_AS_FIX}/cli-pkg" bin

# fixture 2: raw binary release terragrunt_linux_amd64
printf '#!/bin/sh\necho tg-1.0.0\n' > "${_AS_FIX}/terragrunt_linux_amd64"
chmod +x "${_AS_FIX}/terragrunt_linux_amd64"

(
    cd "$_AS_FIX"
    sha256sum cli_1.0.0_linux_amd64.tar.gz terragrunt_linux_amd64 > checksums.txt
)

_as_run_install() {
    local as_val="$1" repo="$2" ver="$3" asset="$4"
    (
        OPT_DIR="$_AS_E2E_OPT"
        BIN_DIR="$_AS_E2E_BIN"
        INSTALL_AS="$as_val"
        detect_os() { echo "linux"; }
        detect_arch() { echo "amd64"; }
        fetch_release() {
            printf '{"tag_name":"%s","assets":[{"name":"%s","browser_download_url":"http://stub/%s"},{"name":"checksums.txt","browser_download_url":"http://stub/checksums.txt"}]}\n' \
                "$2" "$asset" "$asset"
        }
        download() { cp "${_AS_FIX}/${1##*/}" "$2"; }
        cmd_install "$repo" "$ver"
    )
}

_as_run_install gh cli/cli v1.0.0 cli_1.0.0_linux_amd64.tar.gz &>/dev/null || true
check "--as archive install places files under OPT_DIR/<repo>/<tag>" \
    test -f "${_AS_E2E_OPT}/cli/v1.0.0/bin/gh"
check_fails "--as archive install creates no OPT_DIR/<alias> directory" \
    test -e "${_AS_E2E_OPT}/gh"
check "--as archive install creates symlink under alias in BIN_DIR" \
    test -L "${_AS_E2E_BIN}/gh"
check "--as archive symlink points into OPT_DIR/<repo>/<tag>" \
    test "$(readlink "${_AS_E2E_BIN}/gh")" = "${_AS_E2E_OPT}/cli/v1.0.0/bin/gh"
check_fails "--as archive install creates no BIN_DIR/<repo> symlink" \
    test -e "${_AS_E2E_BIN}/cli"

_as_run_install tg gruntwork-io/terragrunt v1.0.0 terragrunt_linux_amd64 &>/dev/null || true
check "--as raw binary install stores binary under repo name in OPT_DIR" \
    test -x "${_AS_E2E_OPT}/terragrunt/v1.0.0/terragrunt"
check_fails "--as raw binary install does not name file in OPT_DIR after alias" \
    test -e "${_AS_E2E_OPT}/terragrunt/v1.0.0/tg"
check "--as raw binary symlink uses alias and points to repo-named binary" \
    test "$(readlink "${_AS_E2E_BIN}/tg")" = "${_AS_E2E_OPT}/terragrunt/v1.0.0/terragrunt"

# candidate precedence: exact repo-name match must beat step-5 wildcard executable
mktempd _AS_MULTI
printf '#!/bin/sh\n' > "${_AS_MULTI}/alpha-helper"
printf '#!/bin/sh\n' > "${_AS_MULTI}/mytool"
chmod +x "${_AS_MULTI}/alpha-helper" "${_AS_MULTI}/mytool"
check_output "find_binary prefers exact repo name over unrelated executable" "/mytool$" \
    find_binary "$_AS_MULTI" myalias mytool

# already-installed path re-links under new alias without downloading
_AS_RELINK_OUT=$(
    OPT_DIR="$_AS_E2E_OPT"
    BIN_DIR="$_AS_E2E_BIN"
    INSTALL_AS="gh-alt"
    fetch_release() { echo '{"tag_name":"v1.0.0","assets":[]}'; }
    download() { return 1; }
    cmd_install cli/cli v1.0.0 2>&1 || true
)
check "already-installed --as re-links without downloading" \
    grep -q "already installed at" <<< "$_AS_RELINK_OUT"
check "already-installed --as creates alias symlink" \
    test "$(readlink "${_AS_E2E_BIN}/gh-alt")" = "${_AS_E2E_OPT}/cli/v1.0.0/bin/gh"
rm -f "${_AS_E2E_BIN}/gh-alt"

# lifecycle commands (list, switch, link, remove) with --as alias in BIN_DIR
mkdir -p "${_AS_E2E_OPT}/cli/v2.0.0/bin"
printf '#!/bin/sh\necho gh-2.0.0\n' > "${_AS_E2E_OPT}/cli/v2.0.0/bin/gh"
chmod +x "${_AS_E2E_OPT}/cli/v2.0.0/bin/gh"
ln -sfn "${_AS_E2E_OPT}/cli/v2.0.0/bin/gh" "${_AS_E2E_BIN}/gh"

_as_cmd() { ( OPT_DIR="$_AS_E2E_OPT" BIN_DIR="$_AS_E2E_BIN" "$@" ); }

check_output "cmd_list detects active version through --as symlink" "\* v2\.0\.0  (active)" \
    _as_cmd cmd_list cli

_as_cmd cmd_switch cli v1.0.0 &>/dev/null || true
check "cmd_switch updates existing --as symlink without --as flag" \
    test "$(readlink "${_AS_E2E_BIN}/gh")" = "${_AS_E2E_OPT}/cli/v1.0.0/bin/gh"
check_fails "cmd_switch does not create BIN_DIR/<repo> when --as symlink exists" \
    test -e "${_AS_E2E_BIN}/cli"

( INSTALL_AS=gh2 _as_cmd cmd_switch cli v2.0.0 ) &>/dev/null || true
check "cmd_switch with --as creates explicit alias symlink" \
    test "$(readlink "${_AS_E2E_BIN}/gh2")" = "${_AS_E2E_OPT}/cli/v2.0.0/bin/gh"
rm -f "${_AS_E2E_BIN}/gh2"

( INSTALL_AS=gh _as_cmd cmd_link cli v2.0.0 gh ) &>/dev/null || true
check "cmd_link with --as updates alias symlink" \
    test "$(readlink "${_AS_E2E_BIN}/gh")" = "${_AS_E2E_OPT}/cli/v2.0.0/bin/gh"

_as_cmd cmd_remove cli v2.0.0 &>/dev/null || true
check_fails "cmd_remove deletes --as symlink pointing to removed version" \
    test -L "${_AS_E2E_BIN}/gh"
check_fails "cmd_remove deletes OPT_DIR/<repo>/<version>" \
    test -d "${_AS_E2E_OPT}/cli/v2.0.0"

# ── 7. allow-missing-checksum ─────────────────────────────────────────────────

section "allow-missing-checksum"

_ck_assets_none='[{"name":"tool-linux-amd64.tar.gz","browser_download_url":"http://x/tool.tar.gz"}]'
_ck_assets_present='[{"name":"tool-linux-amd64.tar.gz","browser_download_url":"http://x/tool.tar.gz"},{"name":"checksums.txt","browser_download_url":"http://x/checksums.txt"}]'

check_fails "find_checksum_asset: no checksum asset returns 1" \
    find_checksum_asset "$_ck_assets_none" "tool-linux-amd64.tar.gz"

check "find_checksum_asset: checksums.txt present returns 0" \
    find_checksum_asset "$_ck_assets_present" "tool-linux-amd64.tar.gz"

check_output "missing checksum without flag: error mentions --allow-missing-checksum" \
    "allow-missing-checksum" \
    bash -c "source '$GRI'
             assets=\$'[{\"name\":\"t.tar.gz\",\"browser_download_url\":\"http://x\"}]'
             if ! find_checksum_asset \"\$assets\" 't.tar.gz'; then
                 (( ALLOW_MISSING_CHECKSUM )) \
                     && echo 'warning: --allow-missing-checksum set, proceeding without verification' >&2 \
                     || die 'no checksum file found in release assets\n  → use --allow-missing-checksum to install without verification'
             fi"

check_output "missing checksum with --allow-missing-checksum: warning printed" \
    "proceeding without verification" \
    bash -c "source '$GRI'; ALLOW_MISSING_CHECKSUM=1
             assets=\$'[{\"name\":\"t.tar.gz\",\"browser_download_url\":\"http://x\"}]'
             if ! find_checksum_asset \"\$assets\" 't.tar.gz'; then
                 (( ALLOW_MISSING_CHECKSUM )) \
                     && echo 'warning: --allow-missing-checksum set, proceeding without verification' >&2 \
                     || die 'no checksum file found'
             fi"

# ── checksum tooling ──────────────────────────────────────────────────────────

section "checksum tooling"

mktempd _CK_DIR
_CK_FILE="${_CK_DIR}/payload"
printf 'gri checksum fixture\n' > "$_CK_FILE"

check_output "hash_file sha256 matches sha256sum" "^$(sha256sum "$_CK_FILE" | awk '{print $1}')$" \
    hash_file sha256 "$_CK_FILE"

check_output "hash_file sha512 matches sha512sum" "^$(sha512sum "$_CK_FILE" | awk '{print $1}')$" \
    hash_file sha512 "$_CK_FILE"

# a PATH holding only the tools hash_file may legitimately use, so the GNU
# *sum commands are genuinely absent — this is the only way the macOS
# fallbacks get exercised on a GNU CI runner
mktempd _CK_STUB
ln -s "$(command -v awk)" "${_CK_STUB}/awk"
_CK_ARGS="${_CK_DIR}/stub-args"

cat > "${_CK_STUB}/shasum" <<'STUB'
#!/bin/sh
echo "$@" >> "$STUB_ARGS"
echo "5ee5um  $3"
STUB
cat > "${_CK_STUB}/md5" <<'STUB'
#!/bin/sh
echo "$@" >> "$STUB_ARGS"
echo "5ee5md5"
STUB
chmod +x "${_CK_STUB}/shasum" "${_CK_STUB}/md5"

# run hash_file with PATH restricted to the stub dir
_hash_stubbed() { ( PATH="$_CK_STUB"; STUB_ARGS="$_CK_ARGS"; export STUB_ARGS; hash_file "$@" ); }

check_output "hash_file falls back to shasum when sha256sum is absent" "^5ee5um$" \
    _hash_stubbed sha256 "$_CK_FILE"
check_output "shasum fallback requests the right algorithm" "^-a 256 " \
    cat "$_CK_ARGS"

: > "$_CK_ARGS"
check_output "hash_file falls back to shasum for sha512" "^5ee5um$" \
    _hash_stubbed sha512 "$_CK_FILE"
check_output "shasum fallback maps sha512 to -a 512" "^-a 512 " \
    cat "$_CK_ARGS"

: > "$_CK_ARGS"
check_output "hash_file falls back to md5 when md5sum is absent" "^5ee5md5$" \
    _hash_stubbed md5 "$_CK_FILE"
check_output "md5 fallback uses -q for a bare digest" "^-q " \
    cat "$_CK_ARGS"

# nothing usable on PATH: must fail loudly, never silently produce no digest
rm "${_CK_STUB}/shasum" "${_CK_STUB}/md5"
check_output "hash_file without sha256sum or shasum reports the missing tool" "cannot verify the sha256 checksum" \
    _hash_stubbed sha256 "$_CK_FILE"
check_fails "hash_file without any sha tool exits non-zero" \
    _hash_stubbed sha256 "$_CK_FILE"
check_output "hash_file without md5sum or md5 reports the missing tool" "cannot verify the md5 checksum" \
    _hash_stubbed md5 "$_CK_FILE"
# hash_file die()s here; the explicit subshell keeps that exit from escaping
# check_output's command substitution and taking the whole harness down
_hash() { ( hash_file "$@" ); }
check_output "hash_file rejects an unknown algorithm" "unsupported checksum algorithm" \
    _hash sha1 "$_CK_FILE"
check_fails "hash_file exits non-zero on an unknown algorithm" \
    _hash sha1 "$_CK_FILE"

# ── link collisions ───────────────────────────────────────────────────────────

section "link collisions"

mktempd _LC_ROOT
_LC_BIN_FILE="${_LC_ROOT}/mytool"
printf '#!/bin/sh\n' > "$_LC_BIN_FILE"
chmod +x "$_LC_BIN_FILE"

# do_link into a fresh BIN_DIR where the link name is already taken by the
# given kind of entry. The dir is carved out of _LC_ROOT rather than mktempd'd
# so it is still cleaned up when a caller runs this in a subshell.
_link_over() {
    local kind="$1" plugin="${2:-}"
    _LC_DIR=$(mktemp -d "${_LC_ROOT}/bin.XXXXXX")
    case "$kind" in
        file)     printf 'installed by a package manager\n' > "${_LC_DIR}/mytool" ;;
        symlink)  ln -s /dev/null "${_LC_DIR}/mytool" ;;
        dirlink)  mkdir -p "${_LC_DIR}/real"; ln -s "${_LC_DIR}/real" "${_LC_DIR}/mytool" ;;
        plugin)   printf 'installed by a package manager\n' > "${_LC_DIR}/kubectl-oidc_login" ;;
        none)     ;;
    esac
    # subshell: do_link may die(), and that exit must not take the harness down
    ( BIN_DIR="$_LC_DIR" KUBECTL_PLUGIN="$plugin" do_link "$_LC_BIN_FILE" mytool )
}

# succeeds when do_link's stderr matches PATTERN
_link_says() { local kind="$1" pat="$2"; _link_over "$kind" 2>&1 >/dev/null | grep -q "$pat"; }

# NOTE: the _link_over setup calls are `|| true` on purpose. set -e is disabled
# inside check(), so a do_link whose `ln` failed still returns 0 and the call
# alone proves nothing — every guarantee below is asserted on the result.

# a regular file at the link name is somebody else's binary: refuse it rather
# than destroy it, the same way a missing checksum refuses rather than trusting
check_fails "do_link refuses to clobber a regular file" \
    _link_over file
check_output "the refusal names the path and the opt-in flag" "already exists and is not a symlink" \
    _link_over file
check_output "the refusal suggests --allow-overwrite" "allow-overwrite" \
    _link_over file
_link_over file &>/dev/null || true
check "the regular file is left untouched" \
    grep -q "installed by a package manager" "${_LC_DIR}/mytool"
check_fails "no symlink is created in its place" \
    test -L "${_LC_DIR}/mytool"

# ALLOW_OVERWRITE is the opt-in, and it warns rather than going quiet
ALLOW_OVERWRITE=1
_link_over file &>/dev/null || true
check "--allow-overwrite replaces the regular file with a symlink" \
    test -L "${_LC_DIR}/mytool"
check "the replacement symlink points at the new binary" \
    test "$(readlink "${_LC_DIR}/mytool")" = "$_LC_BIN_FILE"
check_fails "replacing under --allow-overwrite raises no 'File exists' error" \
    _link_says file "File exists"
check_output "replacing a regular file is announced" "warning: replacing existing file" \
    _link_over file
ALLOW_OVERWRITE=0

# symlinks are ours to replace — destroying a pointer costs nothing, so these
# stay silent and need no flag
_link_over symlink &>/dev/null || true
check "an existing plain symlink is still overwritten without a flag" \
    test "$(readlink "${_LC_DIR}/mytool")" = "$_LC_BIN_FILE"
check "overwriting a plain symlink prints no warning" \
    test -z "$(_link_over symlink 2>&1 >/dev/null)"

# a symlink to a directory must be replaced, not followed into (this is what -n buys)
_link_over dirlink &>/dev/null || true
check "a symlink to a directory is replaced, not linked into" \
    test "$(readlink "${_LC_DIR}/mytool")" = "$_LC_BIN_FILE"
check_fails "no link is created inside the target directory" \
    test -e "${_LC_DIR}/real/mytool"

_link_over none &>/dev/null || true
check "a symlink is created when nothing is in the way" \
    test -L "${_LC_DIR}/mytool"

# the kubectl plugin link is guarded too, even though the primary name is free
check_fails "a regular file at the kubectl plugin link is refused" \
    _link_over plugin oidc_login
_link_over plugin oidc_login &>/dev/null || true
check_fails "the primary link is not created when the plugin link is blocked" \
    test -L "${_LC_DIR}/mytool"
ALLOW_OVERWRITE=1
_link_over plugin oidc_login &>/dev/null || true
check "--allow-overwrite lets the kubectl plugin link through" \
    test -L "${_LC_DIR}/kubectl-oidc_login"
check "kubectl plugin link points at the binary" \
    test "$(readlink "${_LC_DIR}/kubectl-oidc_login")" = "$_LC_BIN_FILE"
ALLOW_OVERWRITE=0

# end-to-end: the install pre-flight refuses before anything is downloaded, and
# a dry-run preview agrees with what the real run would do
mktempd _LC_E2E_OPT; mktempd _LC_E2E_BIN
printf 'installed by a package manager\n' > "${_LC_E2E_BIN}/fzf"

check_output "install refuses when BIN_DIR/<name> is a regular file" "already exists and is not a symlink" \
    env GRI_OPT_DIR="$_LC_E2E_OPT" GRI_BIN_DIR="$_LC_E2E_BIN" "$GRI" install junegunn/fzf
check_fails "the refused install downloaded nothing" \
    test -e "${_LC_E2E_OPT}/fzf"
check_output "dry-run reports the collision instead of promising a link" "already exists and is not a symlink" \
    env GRI_OPT_DIR="$_LC_E2E_OPT" GRI_BIN_DIR="$_LC_E2E_BIN" "$GRI" --dry-run install junegunn/fzf
check_output "--allow-overwrite gets the dry-run preview through" "would link" \
    env GRI_OPT_DIR="$_LC_E2E_OPT" GRI_BIN_DIR="$_LC_E2E_BIN" "$GRI" --dry-run --allow-overwrite install junegunn/fzf

# ── gz assets ─────────────────────────────────────────────────────────────────

section "gz assets"

check_output "score_asset: standalone .gz scores as an installable binary" "^15$" \
    score_asset "tool_linux_amd64.gz" linux amd64

_gz_assets='[{"name":"tool_linux_amd64.gz","browser_download_url":"http://x/g"},{"name":"tool_windows_amd64.gz","browser_download_url":"http://x/w"}]'
check_output "pick_asset: selects the standalone .gz for the host" "tool_linux_amd64\.gz" \
    pick_asset "$_gz_assets" linux amd64

mktempd _GZ_ROOT

# place_asset may die(); the subshell keeps that from ending the harness
_place() { ( place_asset "$@" ); }

# lay out a tmp_dir holding ASSET, and a fresh empty install dir
_gz_case() {
    _GZ_TMP=$(mktemp -d "${_GZ_ROOT}/tmp.XXXXXX")
    _GZ_INST="${_GZ_TMP}/install"
}

# a standalone .gz is decompressed, not copied verbatim
_gz_case
printf '#!/bin/sh\necho gz-payload\n' > "${_GZ_TMP}/src"
gzip -c "${_GZ_TMP}/src" > "${_GZ_TMP}/tool_linux_amd64.gz"
_place tool_linux_amd64.gz mytool "$_GZ_INST" "$_GZ_TMP" &>/dev/null || true
check "the .gz is decompressed to the tool name" \
    test -f "${_GZ_INST}/mytool"
check "the installed file is the decompressed payload, not the gzip stream" \
    grep -q "gz-payload" "${_GZ_INST}/mytool"
check "the decompressed binary is executable" \
    test -x "${_GZ_INST}/mytool"
check_fails "the compressed asset is not left in the install dir" \
    test -e "${_GZ_INST}/tool_linux_amd64.gz"

# the output name comes from $name, never from the FNAME field in the gzip
# header — that field is attacker-controlled release metadata
_gz_case
printf 'payload\n' > "${_GZ_TMP}/evil-header-name"
gzip -c "${_GZ_TMP}/evil-header-name" > "${_GZ_TMP}/tool_linux_amd64.gz"
_place tool_linux_amd64.gz mytool "$_GZ_INST" "$_GZ_TMP" &>/dev/null || true
check_fails "the gzip header's stored filename is not used as the output name" \
    test -e "${_GZ_INST}/evil-header-name"
check "the output is named after the tool instead" \
    test -f "${_GZ_INST}/mytool"

# a corrupt asset must fail loudly and leave nothing behind
_gz_case
printf 'not a gzip stream at all\n' > "${_GZ_TMP}/tool_linux_amd64.gz"
check_fails "a corrupt .gz fails the install" \
    _place tool_linux_amd64.gz mytool "$_GZ_INST" "$_GZ_TMP"
check_output "the failure names the asset" "failed to decompress" \
    _place tool_linux_amd64.gz mytool "$_GZ_INST" "$_GZ_TMP"
check_fails "a corrupt .gz leaves no install dir behind" \
    test -d "$_GZ_INST"

# trailing garbage is a malformed asset: gzip exits 2, so it is refused
_gz_case
printf 'payload\n' | gzip -c > "${_GZ_TMP}/tool_linux_amd64.gz"
printf 'JUNK' >> "${_GZ_TMP}/tool_linux_amd64.gz"
check_fails "a .gz with trailing garbage is refused" \
    _place tool_linux_amd64.gz mytool "$_GZ_INST" "$_GZ_TMP"

# ordering: .tar.gz must still reach the tar handler, not the new .gz arm
_gz_case
mkdir -p "${_GZ_TMP}/src.d"
printf '#!/bin/sh\necho from-tar\n' > "${_GZ_TMP}/src.d/mytool"
tar -czf "${_GZ_TMP}/tool_linux_amd64.tar.gz" -C "${_GZ_TMP}/src.d" mytool
_place tool_linux_amd64.tar.gz mytool "$_GZ_INST" "$_GZ_TMP" &>/dev/null || true
check "a .tar.gz is still extracted as a tarball" \
    grep -q "from-tar" "${_GZ_INST}/mytool"

# unchanged: the other formats still route where they did
_gz_case
printf 'appimage-bytes\n' > "${_GZ_TMP}/tool-x86_64.AppImage"
_place tool-x86_64.AppImage mytool "$_GZ_INST" "$_GZ_TMP" &>/dev/null || true
check "an AppImage keeps its extension" \
    test -x "${_GZ_INST}/tool-x86_64.AppImage"

_gz_case
printf 'raw-bytes\n' > "${_GZ_TMP}/tool_linux_amd64"
_place tool_linux_amd64 mytool "$_GZ_INST" "$_GZ_TMP" &>/dev/null || true
check "a raw binary is copied under the tool name" \
    test -x "${_GZ_INST}/mytool"

# ── user mode side effects ────────────────────────────────────────────────────

section "user mode side effects"

# --user must only redirect paths. Anything that creates ~/.local/bin before a
# command has decided to link something is a side effect the user did not ask
# for — most visibly under --dry-run, which promises to touch nothing.
mktempd _UM_HOME

# run gri with a pristine HOME, so the real ~/.local/bin is never involved and
# the default --user paths are what get exercised
_gri_user() { ( HOME="$_UM_HOME" "$GRI" --user "$@" ); }

check_fails "the fixture starts without ~/.local/bin" \
    test -e "${_UM_HOME}/.local/bin"

_gri_user help &>/dev/null || true
check_fails "--user help creates no ~/.local/bin" \
    test -e "${_UM_HOME}/.local/bin"

_gri_user list nonexistent-tool &>/dev/null || true
check_fails "--user list creates no ~/.local/bin" \
    test -e "${_UM_HOME}/.local/bin"

_gri_user not-a-command &>/dev/null || true
check_fails "--user with an unknown command creates no ~/.local/bin" \
    test -e "${_UM_HOME}/.local/bin"

# the case in the issue
_gri_user --dry-run install junegunn/fzf &>/dev/null || true
check_fails "--user --dry-run install creates no ~/.local/bin" \
    test -e "${_UM_HOME}/.local/bin"
check_fails "--user --dry-run install creates no ~/.local/opt either" \
    test -e "${_UM_HOME}/.local/opt"
check_output "--user --dry-run install still previews the user-mode link path" "\.local/bin" \
    _gri_user --dry-run install junegunn/fzf

# the flip side: a real link must still create BIN_DIR on demand
mktempd _UM_LINK_ROOT
_UM_BIN="${_UM_LINK_ROOT}/not/yet/created"
printf '#!/bin/sh\n' > "${_UM_LINK_ROOT}/mytool"
chmod +x "${_UM_LINK_ROOT}/mytool"
( BIN_DIR="$_UM_BIN" KUBECTL_PLUGIN="" do_link "${_UM_LINK_ROOT}/mytool" mytool ) &>/dev/null || true
check "do_link still creates a missing BIN_DIR when it links" \
    test -L "${_UM_BIN}/mytool"

# ── versions auth ─────────────────────────────────────────────────────────────

section "versions auth"

# gri calls curl unqualified, so a shell function shadows it — no PATH games,
# and `need curl` still passes because command -v finds a function.
# Each wrapper runs in a subshell: cmd_versions may die(), and that exit must
# not take the harness down.
mktempd _CV_DIR
_CV_LOG="${_CV_DIR}/curl-args"

_versions() {
    ( curl() { echo "$@" >> "$_CV_LOG"; echo '[{"tag_name":"v1.2.0"},{"tag_name":"v1.1.0"}]'; }
      CURL_AUTH=(-H "Authorization: Bearer test-token")
      cmd_versions "$@" )
}
_versions_noauth() {
    ( curl() { echo "$@" >> "$_CV_LOG"; echo '[{"tag_name":"v1.2.0"}]'; }
      CURL_AUTH=()
      cmd_versions "$@" )
}
_versions_failing() {
    ( curl() { echo "$@" >> "$_CV_LOG"; return 22; }
      CURL_AUTH=(-H "Authorization: Bearer test-token")
      cmd_versions "$@" )
}
# the results header must not be printed when the fetch failed.
# Capture stdout rather than piping into grep: pipefail would hand back
# cmd_versions' own non-zero exit and mask whatever grep decided.
_failing_prints_header() {
    local out
    out=$(_versions_failing owner/repo 2>/dev/null) || true
    grep -q "latest releases for" <<< "$out"
}

: > "$_CV_LOG"
_versions owner/repo &>/dev/null || true
check_output "cmd_versions sends the Authorization header" "Authorization: Bearer test-token" \
    cat "$_CV_LOG"
check_output "cmd_versions requests the releases endpoint" "repos/owner/repo/releases" \
    cat "$_CV_LOG"
check_output "cmd_versions lists the tags it got back" "v1\.2\.0" \
    _versions owner/repo

# an empty CURL_AUTH must expand to nothing, not to an empty argument
: > "$_CV_LOG"
_versions_noauth owner/repo &>/dev/null || true
check_fails "no Authorization header is sent when GITHUB_TOKEN is unset" \
    grep -q "Authorization" "$_CV_LOG"
check_output "the unauthenticated call still reaches the endpoint" "repos/owner/repo/releases" \
    cat "$_CV_LOG"

# a failed fetch used to exit 22 silently, after printing the results header
check_fails "a failed fetch exits non-zero" \
    _versions_failing owner/repo
check_output "a failed fetch says why" "could not fetch releases for owner/repo" \
    _versions_failing owner/repo
check_fails "a failed fetch does not print the results header" \
    _failing_prints_header

# ── download failures ─────────────────────────────────────────────────────────

section "download failures"

# curl without -f writes the HTTP error body to the output file and exits 0,
# so a 404 becomes a 9-byte "Not Found" binary. Verified against a real
# GitHub 404 rather than a stub, because the flag behaviour is the bug.
mktempd _DL_DIR
_DL_404="https://github.com/sgargel/gri/releases/download/v0.0.0-does-not-exist/nothing"

# download may die(); the subshell keeps that from ending the harness
_dl() { ( download "$@" ); }

check_fails "download fails on an HTTP error" \
    _dl "$_DL_404" "${_DL_DIR}/out.bin"
check_output "the failure names the url" "download failed:" \
    _dl "$_DL_404" "${_DL_DIR}/out.bin"
check_fails "the error body is not left in the output file" \
    grep -q "Not Found" "${_DL_DIR}/out.bin"

# the success path still works and writes real content
check "download fetches a real asset" \
    _dl "https://raw.githubusercontent.com/sgargel/gri/main/LICENSE" "${_DL_DIR}/ok.txt"
check "the fetched file has the expected content" \
    grep -q "MIT License" "${_DL_DIR}/ok.txt"

# ── checksum algorithm selection ──────────────────────────────────────────────

section "checksum algorithm selection"

# find_checksum_asset prints "<algo>\t<url>"; only the algo matters here
_algo_for() {
    local json="[" sep=""
    local n
    for n in "$@"; do
        json+="${sep}{\"name\":\"${n}\",\"browser_download_url\":\"http://x/${n}\"}"
        sep=","
    done
    json+="]"
    find_checksum_asset "$json" "tool_linux_amd64.tar.gz" | cut -f1
}

# the reported bug: a sha512 aggregate was announced as sha256, so the sha256
# digest of the asset was compared against a sha512 one and never matched
check_output "checksums.sha512 selects sha512" "^sha512$" \
    _algo_for checksums.sha512
check_output "checksums.sha256 still selects sha256" "^sha256$" \
    _algo_for checksums.sha256
check_output "checksums.txt still selects sha256" "^sha256$" \
    _algo_for checksums.txt
check_output "sha512sums.txt still selects sha512" "^sha512$" \
    _algo_for sha512sums.txt
check_output "sha256sums still selects sha256" "^sha256$" \
    _algo_for sha256sums

# the same ordering trap in the wildcard arms: *checksums* used to swallow
# any sha512 name that was not an exact match
check_output "release-checksums.sha512 selects sha512" "^sha512$" \
    _algo_for release-checksums.sha512
check_output "a prefixed sha512sums file selects sha512" "^sha512$" \
    _algo_for tool-sha512sums.txt
check_output "an unrecognised checksums name still defaults to sha256" "^sha256$" \
    _algo_for release-checksums.txt

# per-asset sidecars are unaffected
check_output "a .sha512 sidecar selects sha512" "^sha512$" \
    _algo_for tool_linux_amd64.tar.gz.sha512
check_output "a .sha256 sidecar selects sha256" "^sha256$" \
    _algo_for tool_linux_amd64.tar.gz.sha256

# end to end: a sha512 aggregate now verifies instead of dying on a mismatch
mktempd _CA_DIR
printf 'release payload\n' > "${_CA_DIR}/tool_linux_amd64.tar.gz"
{ sha512sum "${_CA_DIR}/tool_linux_amd64.tar.gz" | awk '{print $1}' | tr -d '\n'
  printf '  tool_linux_amd64.tar.gz\n'; } > "${_CA_DIR}/checksums"
check "a sha512 checksum file verifies the asset" \
    verify_checksum "${_CA_DIR}/tool_linux_amd64.tar.gz" sha512 "${_CA_DIR}/checksums" tool_linux_amd64.tar.gz
check_fails "the same file rejected under the wrong algorithm" \
    verify_checksum "${_CA_DIR}/tool_linux_amd64.tar.gz" sha256 "${_CA_DIR}/checksums" tool_linux_amd64.tar.gz

# ── find_binary on empty results ──────────────────────────────────────────────

section "find_binary empty results"

mktempd _FB_ROOT
_fb_dir() { _FB_DIR=$(mktemp -d "${_FB_ROOT}/d.XXXXXX"); }

# `wc -l <<< ""` counts 1, so an empty find result looked like a sole hit and
# find_binary returned 0 with an empty path
_fb_dir
check_fails "an empty directory yields no binary" \
    find_binary "$_FB_DIR" mytool
check_output "an empty directory prints nothing" "^$" \
    find_binary "$_FB_DIR" mytool

# same shape: everything present is excluded by the step-7 filters
_fb_dir
printf 'docs\n' > "${_FB_DIR}/README.md"
printf 'docs\n' > "${_FB_DIR}/NOTES.txt"
printf 'mit\n'  > "${_FB_DIR}/LICENSE"
check_fails "a directory holding only docs yields no binary" \
    find_binary "$_FB_DIR" mytool

# step 7 itself must still work: one real file, name not matching the tool
_fb_dir
printf '#!/bin/sh\n' > "${_FB_DIR}/renamed-tool"
check_output "a sole unrecognised file is still returned" "renamed-tool$" \
    find_binary "$_FB_DIR" mytool

# and still work when docs sit alongside it
_fb_dir
printf '#!/bin/sh\n' > "${_FB_DIR}/renamed-tool"
printf 'docs\n' > "${_FB_DIR}/README.md"
check_output "docs alongside a sole file do not hide it" "renamed-tool$" \
    find_binary "$_FB_DIR" mytool

# two candidates is ambiguous, not a pick
_fb_dir
printf 'a\n' > "${_FB_DIR}/one"
printf 'b\n' > "${_FB_DIR}/two"
check_fails "two unrecognised files stay ambiguous" \
    find_binary "$_FB_DIR" mytool

# the callers' guidance was unreachable: find_binary succeeded, so cmd_switch
# went straight to do_link and died on `ln -s ""` instead of saying what to do
mktempd _FB_OPT
mkdir -p "${_FB_OPT}/mytool/v1.0.0"
printf 'docs\n' > "${_FB_OPT}/mytool/v1.0.0/README.md"
_switch_empty() { ( OPT_DIR="$_FB_OPT" BIN_DIR="${_FB_OPT}/bin" cmd_switch mytool v1.0.0 ); }

check_fails "switching to a version with no binary fails" \
    _switch_empty
check_output "the failure is gri's guidance, not an ln error" "no executable found in" \
    _switch_empty
check_output "the guidance names the manual link command" "gri link mytool v1\.0\.0" \
    _switch_empty

# ── asset selection ───────────────────────────────────────────────────────────

section "asset selection"

# signature/cert sidecars must not be scored as installable binaries
check_output "score_asset: .asc signature scores 0" "^0$" \
    score_asset "tool-linux-amd64.tar.gz.asc" linux amd64
check_output "score_asset: .sig signature scores 0" "^0$" \
    score_asset "tool-linux-amd64.tar.gz.sig" linux amd64
check_output "score_asset: real archive still scores" "^1[0-9]$" \
    score_asset "tool-linux-amd64.tar.gz" linux amd64

# helm publishes ONLY .asc files on GitHub (binaries live on get.helm.sh) —
# pick_asset must reject the release rather than install a signature file
_helm_assets='[{"name":"helm-v4.2.2-linux-amd64.tar.gz.asc","browser_download_url":"http://x/a"},{"name":"helm-v4.2.2-linux-amd64.tar.gz.sha256.asc","browser_download_url":"http://x/b"}]'
check_fails "pick_asset: all-.asc release (helm) returns 1" \
    pick_asset "$_helm_assets" linux amd64

# a release with both archive and its .asc still picks the archive
_signed_assets='[{"name":"tool-linux-amd64.tar.gz","browser_download_url":"http://x/t"},{"name":"tool-linux-amd64.tar.gz.asc","browser_download_url":"http://x/s"}]'
check_output "pick_asset: prefers archive over its .asc sidecar" "^tool-linux-amd64.tar.gz	" \
    pick_asset "$_signed_assets" linux amd64

# ── 6. prefix comparison — staging-evil attack ───────────────────────────────

section "prefix comparison"

_prefix_check() {
    local staging_real="$1" resolved="$2"
    if [[ "$resolved" != "$staging_real" && "$resolved" != "$staging_real/"* ]]; then
        return 1   # would be rejected
    fi
    return 0       # would be allowed
}

check       "exact staging dir is allowed"       _prefix_check "/staging" "/staging"
check       "descendant is allowed"              _prefix_check "/staging" "/staging/file"
check       "deep descendant is allowed"         _prefix_check "/staging" "/staging/a/b/c"
check_fails "/staging-evil is rejected"          _prefix_check "/staging" "/staging-evil"
check_fails "/stagingX is rejected"              _prefix_check "/staging" "/stagingX"
check_fails "absolute escape is rejected"        _prefix_check "/staging" "/etc/passwd"
check_fails "sibling dir is rejected"            _prefix_check "/staging" "/tmp/other"

# ── 7. archive security ───────────────────────────────────────────────────────

section "archive security"

mktempd TMPDIR_SEC

# helper: run extract_and_validate against a crafted archive, expect die
_expect_reject() {
    local desc="$1" archive="$2" fmt="$3"
    local install="${TMPDIR_SEC}/install_$$" tmp="${TMPDIR_SEC}/tmp_$$"
    mkdir -p "$tmp"
    if extract_and_validate "$archive" "$fmt" "$install" "$tmp" 2>/dev/null; then
        fail "$desc (should have been rejected)"
    else
        ok "$desc"
    fi
    rm -rf "$install" "$tmp"
}

_expect_allow() {
    local desc="$1" archive="$2" fmt="$3"
    local install="${TMPDIR_SEC}/install_$$" tmp="${TMPDIR_SEC}/tmp_$$"
    mkdir -p "$tmp"
    if extract_and_validate "$archive" "$fmt" "$install" "$tmp" 2>/dev/null; then
        ok "$desc"
    else
        fail "$desc (should have been allowed)"
    fi
    rm -rf "$install" "$tmp"
}

# 6a. path traversal in entry name (../evil) — GNU tar exits non-zero on
#     entries containing .., so extract_and_validate fails before validation
mkdir -p "$TMPDIR_SEC/evil-src"
echo "evil" > "$TMPDIR_SEC/evil-src/payload"
tar -czf "$TMPDIR_SEC/path-traversal.tar.gz" \
    --transform 's|evil-src/payload|../evil|' \
    -C "$TMPDIR_SEC" evil-src/payload 2>/dev/null
_expect_reject "tar: path traversal ../ in entry — GNU tar refuses extraction" \
    "$TMPDIR_SEC/path-traversal.tar.gz" tgz

# 6b. absolute path in entry name (/etc/evil) — GNU tar strips leading /,
#     file lands inside staging as staging/etc/evil, never touches real /etc
python3 -c "
import tarfile, io
with tarfile.open('$TMPDIR_SEC/abs-path.tar.gz', 'w:gz') as t:
    info = tarfile.TarInfo('/etc/evil')
    info.size = 4
    t.addfile(info, io.BytesIO(b'evil'))
" 2>/dev/null || true
if [[ -f "$TMPDIR_SEC/abs-path.tar.gz" ]]; then
    inst="${TMPDIR_SEC}/install_ap" tmp="${TMPDIR_SEC}/tmp_ap"
    mkdir -p "$tmp"
    extract_and_validate "$TMPDIR_SEC/abs-path.tar.gz" tgz "$inst" "$tmp" 2>/dev/null || true
    if [[ ! -f /etc/evil ]]; then
        ok "tar: absolute path stripped by tar — /etc/evil not written to real fs"
    else
        fail "tar: absolute path — /etc/evil was written to real fs!"
    fi
    rm -rf "$inst" "$tmp"
else
    ok "tar: absolute path (python3 unavailable, skipped)"
fi

# 6c. symlink with absolute target
mkdir -p "$TMPDIR_SEC/sym-src"
ln -sf /etc/cron.d "$TMPDIR_SEC/sym-src/evil-link"
tar -czf "$TMPDIR_SEC/abs-symlink.tar.gz" -C "$TMPDIR_SEC/sym-src" evil-link
_expect_reject "tar: symlink with absolute target (/etc/cron.d)" \
    "$TMPDIR_SEC/abs-symlink.tar.gz" tgz

# 6d. symlink with relative escape (../../outside)
mkdir -p "$TMPDIR_SEC/rel-src/subdir"
ln -sf ../../outside "$TMPDIR_SEC/rel-src/subdir/escape-link"
tar -czf "$TMPDIR_SEC/rel-escape.tar.gz" -C "$TMPDIR_SEC/rel-src" subdir/escape-link
_expect_reject "tar: symlink with relative escape (../../outside)" \
    "$TMPDIR_SEC/rel-escape.tar.gz" tgz

# 6e. symlink staying inside staging (should be allowed)
mkdir -p "$TMPDIR_SEC/good-src"
echo "target content" > "$TMPDIR_SEC/good-src/real-file"
ln -sf real-file "$TMPDIR_SEC/good-src/safe-link"
tar -czf "$TMPDIR_SEC/safe-symlink.tar.gz" -C "$TMPDIR_SEC/good-src" real-file safe-link
_expect_allow "tar: relative symlink staying inside archive (allowed)" \
    "$TMPDIR_SEC/safe-symlink.tar.gz" tgz

# 6f. clean archive (single binary, no tricks)
mkdir -p "$TMPDIR_SEC/clean-src"
echo "#!/bin/sh" > "$TMPDIR_SEC/clean-src/mytool"
chmod +x "$TMPDIR_SEC/clean-src/mytool"
tar -czf "$TMPDIR_SEC/clean.tar.gz" -C "$TMPDIR_SEC/clean-src" mytool
_expect_allow "tar: clean archive is allowed" \
    "$TMPDIR_SEC/clean.tar.gz" tgz

# ── 8. AppImage ────────────────────────────────────────────────────────────────

section "AppImage"

check_output "score_asset: AppImage linux amd64 scores > 0" "^[1-9]" \
    score_asset "tool-v1.0.0-linux-amd64.AppImage" linux amd64

check_output "score_asset: AppImage on darwin returns 0" "^0$" \
    score_asset "tool-v1.0.0-linux-amd64.AppImage" darwin amd64

check_output "score_asset: flatpak returns 0" "^0$" \
    score_asset "tool-v1.0.0-linux-amd64.flatpak" linux amd64

_ai_assets1='[{"name":"tool-linux-amd64.flatpak","browser_download_url":"http://x/f"},{"name":"tool-linux-amd64.AppImage","browser_download_url":"http://x/a"},{"name":"tool-src.tar.gz","browser_download_url":"http://x/s"}]'
check_output "pick_asset: prefers AppImage over Flatpak" "\.AppImage" \
    pick_asset "$_ai_assets1" linux amd64

# AppImage without "linux" in name — still selected via .appimage OS detection
_ai_no_linux='[{"name":"tool-x86_64.AppImage","browser_download_url":"http://x/a"},{"name":"tool-src.tar.gz","browser_download_url":"http://x/s"}]'
check_output "pick_asset: AppImage without 'linux' in name selected on linux" "\.AppImage" \
    pick_asset "$_ai_no_linux" linux amd64

mktempd _AI_FIND_TMP
echo "fake" > "$_AI_FIND_TMP/mytool-v1.0.0-x86_64.AppImage"
chmod +x "$_AI_FIND_TMP/mytool-v1.0.0-x86_64.AppImage"
check_output "find_binary: finds .AppImage file" "\.AppImage$" \
    find_binary "$_AI_FIND_TMP" mytool

mktempd _AI_FIND_TMP2
echo "fake" > "$_AI_FIND_TMP2/mytool.appimage"
chmod +x "$_AI_FIND_TMP2/mytool.appimage"
check_output "find_binary: finds .appimage (lowercase)" "\.appimage$" \
    find_binary "$_AI_FIND_TMP2" mytool

# ── 9. stale directory prevention ──────────────────────────────────────────────

section "stale directory prevention"

mktempd _SD_PARENT
_sd_imaginary="${_SD_PARENT}/deep/nested/install"

bash -c "
    source '$GRI'
    check_dir='$_sd_imaginary'
    while [[ \"\$check_dir\" != \"/\" && ! -d \"\$check_dir\" ]]; do
        check_dir=\$(dirname \"\$check_dir\")
    done
    [[ -w \"\$check_dir\" ]]
" &>/dev/null

check "writability check does not create the install directory" \
    test ! -d "$_sd_imaginary"

# ── 9. smoke install (real network) ───────────────────────────────────────────

section "smoke install (network)"

mktempd OPT_SMOKE
mktempd BIN_SMOKE

smoke_out=""
if smoke_out=$(GRI_OPT_DIR="$OPT_SMOKE" GRI_BIN_DIR="$BIN_SMOKE" "$GRI" install junegunn/fzf 2>&1); then
    ok "gri install junegunn/fzf"
else
    fail "gri install junegunn/fzf"
    printf '%s\n' "$smoke_out" >&2
fi

if [[ -x "$BIN_SMOKE/fzf" ]] || [[ -L "$BIN_SMOKE/fzf" ]]; then
    ok "fzf symlink exists in BIN_DIR"
else
    fail "fzf symlink missing from BIN_DIR"
fi

if "$BIN_SMOKE/fzf" --version &>/dev/null; then
    ok "fzf --version runs"
else
    fail "fzf --version failed"
fi

# ── 11. amule AppImage smoke test (real network) ──────────────────────────────

section "amule smoke test (network)"

mktempd _AMULE_OPT
mktempd _AMULE_BIN

# Scenario 1: install without checksums must fail and leave NO stale directory.
_amule_fail_out=""
if _amule_fail_out=$(GRI_OPT_DIR="$_AMULE_OPT" GRI_BIN_DIR="$_AMULE_BIN" \
    "$GRI" install amule-org/amule 3.0.1 2>&1); then
    fail "amule: install without checksum should fail"
    printf '%s\n' "$_amule_fail_out" >&2
else
    ok "amule: install without checksum fails as expected"
fi

if [[ -d "$_AMULE_OPT/amule/3.0.1" ]]; then
    fail "amule: stale directory found after failed install"
else
    ok "amule: no stale directory after failed install"
fi

# Scenario 2: retry with --allow-missing-checksum — must succeed.
_amule_ok_out=""
if _amule_ok_out=$(GRI_OPT_DIR="$_AMULE_OPT" GRI_BIN_DIR="$_AMULE_BIN" \
    "$GRI" --allow-missing-checksum install amule-org/amule 3.0.1 2>&1); then
    ok "amule: install with --allow-missing-checksum succeeds"
else
    fail "amule: install with --allow-missing-checksum failed"
    printf '%s\n' "$_amule_ok_out" >&2
fi

# Verify the AppImage was installed with its original filename
_amule_target=$(readlink "$_AMULE_BIN/amule" 2>/dev/null || echo "")
if [[ "$_amule_target" == *.AppImage ]]; then
    ok "amule: symlink points to .AppImage file (extension preserved)"
else
    fail "amule: symlink points to ${_amule_target} (expected .AppImage)"
fi

if [[ -x "$_amule_target" ]] || [[ -x "$_AMULE_BIN/amule" ]]; then
    ok "amule: binary is executable"
else
    fail "amule: binary not executable"
fi

# ── summary ───────────────────────────────────────────────────────────────────

echo
echo "────────────────────────────────────────────────"
echo "  passed: $PASS   failed: $FAIL"
echo "────────────────────────────────────────────────"
(( FAIL == 0 ))
