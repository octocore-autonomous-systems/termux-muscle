#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
test_root=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
export TM_CORE=${TM_CORE:-$test_root/build/tm-core}
test_work=$(mktemp -d "${TMPDIR:-/tmp}/termux-muscle-acquire-test.XXXXXXXX")
trap 'rm -rf -- "$test_work"' EXIT
read -r -a test_cflags <<< "$(pkg-config --cflags json-c libarchive libcrypto)"
read -r -a test_ldflags <<< "$(pkg-config --libs json-c libarchive libcrypto)"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -I"$test_root/src" "${test_cflags[@]}" \
    "$test_root/tests/acquire_fixture.c" "$test_root/src/common.c" "${test_ldflags[@]}" -o "$test_work/fixture"
# shellcheck source=../lib/acquire.sh
source "$test_root/lib/acquire.sh"
test_count=0

pass() { printf 'PASS acquire: %s\n' "$1"; test_count=$((test_count + 1)); }
fail() { printf 'FAIL acquire: %s\n' "$1" >&2; exit 1; }
must_fail() {
    local expected=$1; shift
    if "$@" > "$test_work/rejected.out" 2> "$test_work/rejected.err"; then fail "unexpected success: $expected"; fi
    [[ $(<"$test_work/rejected.err") == *"$expected"* ]] || {
        cat -- "$test_work/rejected.err" >&2; fail "wrong rejection category; expected $expected"
    }
}
fixture() {
    mkdir -- "$test_work/$1"
    "$test_work/fixture" "$test_work/$1" "$1"
}
fixture valid
valid=$test_work/valid
"$TM_CORE" acquire-plan "$valid/compatibility.json" pinned pinned > "$valid/plan.json"
[[ $("$TM_CORE" acquire-field "$valid/plan.json" status) == ready ]]
[[ $("$TM_CORE" acquire-field "$valid/plan.json" version) == 2.1.270 ]]
mkdir -- "$valid/release with 'quotes' and spaces"
"$TM_CORE" acquire-extract "$valid/plan.json" "$valid/npm.tgz" "$valid/musl.apk" "$valid/release with 'quotes' and spaces" > "$valid/result.json"
cmp -- "$valid/original-claude" "$valid/release with 'quotes' and spaces/claude"
cmp -- "$valid/original-loader" "$valid/release with 'quotes' and spaces/lib/ld-musl-aarch64.so.1"
[[ -s "$valid/release with 'quotes' and spaces/licenses/claude-LICENSE.md" ]]
[[ $("$TM_CORE" json-get "$valid/result.json" verified) == true ]]
pass 'unmodified vendor bytes, license, exact hashes and concatenated gzip/PAX APK'

# npm's SHA-512 integrity: "sha512-" and 88 base64 characters, the last two
# "=" padding (95 in all). The cache key is "sha512-", 128 hex digits and
# ".archive". Both are written out here, independently of src/tm.h.
integrity=$("$TM_CORE" json-get "$valid/compatibility.json" claude.integrity)
[[ ${#integrity} == 95 && $integrity == sha512-*== ]] || fail 'fixture integrity form'
[[ $("$TM_CORE" acquire-field "$valid/plan.json" claude-cache) =~ ^sha512-[0-9a-f]{128}\.archive$ ]] || fail 'SHA-512 cache key form'
[[ $("$TM_CORE" acquire-field "$valid/plan.json" musl-cache) =~ ^sha256-[0-9a-f]{64}\.archive$ ]] || fail 'SHA-256 cache key form'
alphabet=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/
last=${integrity:92:1}
prefix=${alphabet%%"$last"*}
# The final data character carries 4 bits of padding: flipping its lowest bit
# decodes to the same digest but is not the canonical encoding.
noncanonical=${alphabet:$(( ${#prefix} ^ 1 )):1}
mkdir -- "$test_work/integrity"
for case in alphabet short long padding noncanonical; do
    case $case in
        alphabet) value=${integrity:0:20}*${integrity:21} expected='encoding is invalid' ;;
        short) value=${integrity:0:92}== expected='canonical SHA-512 integrity value' ;;
        long) value=${integrity:0:93}A== expected='canonical SHA-512 integrity value' ;;
        padding) value=${integrity:0:93}A= expected='canonical SHA-512 integrity value' ;;
        noncanonical) value=${integrity:0:92}$noncanonical== expected='not canonical' ;;
    esac
    sed "s|$integrity|$value|" "$valid/compatibility.json" > "$test_work/integrity/$case.json"
    [[ $("$TM_CORE" json-get "$test_work/integrity/$case.json" claude.integrity) == "$value" ]] || fail "integrity case $case not written"
    must_fail invalid_integrity "$TM_CORE" acquire-plan "$test_work/integrity/$case.json" pinned pinned
    [[ $(<"$test_work/rejected.err") == *"$expected"* ]] || fail "integrity case $case rejected for another reason"
done
pass 'SHA-512 integrity: canonical value and cache keys accepted; alphabet, length, padding and non-canonical bits refused'

# The longest version, 48 characters, still names the official package URL.
long_version=1.2.$(printf '9%.0s' {1..44})
sed "s/2\.1\.270/$long_version/g" "$valid/compatibility.json" > "$test_work/long-version.json"
[[ $("$TM_CORE" json-get "$test_work/long-version.json" claude.tarball) == *"-$long_version.tgz" ]]
"$TM_CORE" acquire-plan "$test_work/long-version.json" pinned pinned > "$test_work/long-version-plan.json"
[[ $("$TM_CORE" json-get "$test_work/long-version-plan.json" version) == "$long_version" ]]
"$TM_CORE" acquire-plan "$valid/compatibility.json" "$long_version" signed > "$test_work/long-version-pending.json"
[[ $("$TM_CORE" json-get "$test_work/long-version-pending.json" metadata_url) == "https://registry.npmjs.org/@anthropic-ai%2fclaude-code-linux-arm64-musl/$long_version" ]]
[[ $("$TM_CORE" json-get "$test_work/long-version-pending.json" manifest_url) == "https://downloads.claude.ai/claude-code-releases/$long_version/manifest.json" ]]
[[ $("$TM_CORE" json-get "$test_work/long-version-pending.json" signature_url) == "https://downloads.claude.ai/claude-code-releases/$long_version/manifest.json.sig" ]]
pass 'a 48-character version keeps its exact package, registry, manifest and signature URLs'

for mode in rpath-first runpath-first; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release" > "$test_work/$mode/result.json"
    cmp -- "$test_work/$mode/original-claude" "$test_work/$mode/release/claude"
    pass "empty $mode does not change supported dynamic dependencies"
done

must_fail candidate_not_empty "$TM_CORE" acquire-extract "$valid/plan.json" "$valid/npm.tgz" "$valid/musl.apk" "$valid/release with 'quotes' and spaces"
pass 'existing candidate preserved'
for mode in traversal duplicate symlink parent-link; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    must_fail unsafe_archive "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
    [[ ! -e "$test_work/$mode/release/payload.json" ]]
    pass "reject $mode archive"
done
[[ ! -e "$test_work/escape" ]]
for mode in wrong-arch wrong-interpreter wrong-dependency wrong-searchpath-first wrong-load-size wrong-load-range loader-no-load; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    must_fail invalid_elf "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
    pass "reject $mode despite matching archive and payload hashes"
done
# Archive members: the npm package needs the binary and manifest once each,
# the license is optional, and Alpine's archive needs the loader.
for mode in missing-binary missing-manifest duplicate-manifest; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    expected=invalid_archive; [[ $mode != duplicate-* ]] || expected=unsafe_archive
    must_fail "$expected" "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
    [[ ! -e "$test_work/$mode/release/payload.json" ]]
done
# 10000 entries in all are read; one more is refused. Written out here,
# independently of src/acquire.c.
for mode in no-license entries-10000 entries-10001; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    if [[ $mode == entries-10001 ]]; then
        must_fail invalid_archive "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
        [[ $(<"$test_work/rejected.err") == *'too many entries'* ]] || fail 'entry limit rejected for another reason'
        continue
    fi
    "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release" > /dev/null
    cmp -- "$test_work/$mode/original-claude" "$test_work/$mode/release/claude"
done
[[ ! -e "$test_work/no-license/release/licenses/claude-LICENSE.md" ]]
pass 'archive members: binary and manifest required once, license optional, 10000 entries read and 10001 refused'

# The dynamic table: up to 32 DT_NEEDED, DT_RPATH and DT_RUNPATH references,
# a terminator, whole entries and one string table.
for mode in dynamic-references-32 dynamic-references-33 dynamic-unterminated dynamic-misaligned dynamic-two-string-tables; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    case $mode in
        dynamic-references-32)
            "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release" > /dev/null
            continue ;;
        dynamic-references-33) expected='too many dynamic dependencies' ;;
        dynamic-unterminated) expected='has no terminator' ;;
        dynamic-misaligned) expected='dynamic table is invalid' ;;
        dynamic-two-string-tables) expected='string table is invalid' ;;
    esac
    must_fail invalid_elf "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
    [[ $(<"$test_work/rejected.err") == *"$expected"* ]] || fail "$mode rejected for another reason"
done
pass 'dynamic tables: 32 references accepted; 33, no terminator, partial entries and two string tables refused'
for mode in wrong-binary-hash wrong-loader-hash; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    must_fail integrity_failed "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
    pass "reject $mode independently of archive integrity"
done
for mode in missing-loader manifest-mismatch manifest-nul truncated; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    expected=invalid_archive; [[ $mode != manifest-* ]] || expected=invalid_metadata
    must_fail "$expected" "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
    pass "reject $mode"
done
fixture expansion-bomb
"$TM_CORE" acquire-plan "$test_work/expansion-bomb/compatibility.json" pinned pinned > "$test_work/expansion-bomb/plan.json"
mkdir -- "$test_work/expansion-bomb/release"
must_fail archive_too_large "$TM_CORE" acquire-extract "$test_work/expansion-bomb/plan.json" "$test_work/expansion-bomb/npm.tgz" "$test_work/expansion-bomb/musl.apk" "$test_work/expansion-bomb/release"
pass 'decoded padding cannot bypass expansion limit'

fixture nonofficial
must_fail invalid_source "$TM_CORE" acquire-plan "$test_work/nonofficial/compatibility.json" pinned pinned
must_fail invalid_version "$TM_CORE" acquire-plan "$valid/compatibility.json" '../latest' allow-unverified
must_fail unverified_version "$TM_CORE" acquire-plan "$valid/compatibility.json" latest pinned
fixture metadata-other
must_fail invalid_source "$TM_CORE" acquire-plan "$test_work/metadata-other/compatibility.json" latest allow-unverified "$test_work/metadata-other/registry.json"
pass 'official exact source paths, explicit version policy and registry identity enforced'

mkdir -- "$test_work/mock-bin"
printf '#!%s\n' "$(command -v bash)" > "$test_work/mock-bin/curl"
cat >> "$test_work/mock-bin/curl" <<'MOCK'
set -euo pipefail
# This mock's own statuses mean acquisition asked for something it must never
# ask; the test that sees one fails. 22 (HTTP error) and 63 (larger than
# --max-filesize) are curl's own, the failures acquisition must handle.
unread_config=40 insecure_option=41 unknown_url=42 wrong_connect_timeout=43 retry_option=44
[[ $1 == -q ]] || exit "$unread_config"
printf '%s\n' "$*" >> "$TM_TEST_CURL_LOG.args"
output='' url='' maximum='' protocol='' deadline=''
while (( $# )); do
    case $1 in
        --output) output=$2; shift 2 ;;
        --max-filesize) maximum=$2; shift 2 ;;
        --proto) protocol=$2; shift 2 ;;
        --max-time) deadline=$2; shift 2 ;;
        --connect-timeout) [[ $2 == 15 ]] || exit "$wrong_connect_timeout"; shift 2 ;;
        --write-out) shift 2 ;;
        --retry|--retry-max-time) exit "$retry_option" ;;
        --) url=$2; shift 2 ;;
        -L|--location|-k|--insecure) exit "$insecure_option" ;;
        *) shift ;;
    esac
done
# Downloads may take 180 s; the read-only registry listing 60 s.
listing_url=https://registry.npmjs.org/@anthropic-ai%2fclaude-code-linux-arm64-musl
if [[ $url == "$listing_url" ]]; then expected_deadline=60; else expected_deadline=180; fi
[[ $protocol == '=https' && $deadline == "$expected_deadline" && $maximum =~ ^[0-9]+$ ]]
printf '%s\n' "$url" >> "$TM_TEST_CURL_LOG"
# A file the server no longer has: curl --fail reports the 404 and exits 22.
if [[ -n ${TM_TEST_GONE_URL:-} && $url == *"$TM_TEST_GONE_URL"* ]]; then
    printf '%s\n' 'curl: (22) The requested URL returned error: 404' >&2
    exit 22
fi
case $url in
    "$listing_url") input=$TM_TEST_SOURCE/registry.json ;;
    https://registry.npmjs.org/@anthropic-ai%2fclaude-code-linux-arm64-musl/latest) input=$TM_TEST_SOURCE/registry.json ;;
    https://registry.npmjs.org/@anthropic-ai%2fclaude-code-linux-arm64-musl/2.1.295) input=$TM_TEST_SOURCE/registry.json ;;
    https://downloads.claude.ai/claude-code-releases/latest|https://downloads.claude.ai/claude-code-releases/stable) input=$TM_TEST_SOURCE/channel ;;
    https://downloads.claude.ai/claude-code-releases/2.1.295/manifest.json) input=$TM_TEST_SOURCE/manifest.json ;;
    https://downloads.claude.ai/claude-code-releases/2.1.295/manifest.json.sig) input=$TM_TEST_SOURCE/manifest.json.sig ;;
    https://registry.npmjs.org/@anthropic-ai/claude-code-linux-arm64-musl/-/claude-code-linux-arm64-musl-*.tgz) input=$TM_TEST_SOURCE/npm.tgz ;;
    https://dl-cdn.alpinelinux.org/alpine/v3.24/main/aarch64/musl-1.2.6-r2.apk) input=$TM_TEST_SOURCE/musl.apk ;;
    https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/aarch64/alpine-minirootfs-3.24.2-aarch64.tar.gz) input=$TM_TEST_SOURCE/alpine-minirootfs.tar.gz ;;
    *) exit "$unknown_url" ;;
esac
# Like curl, refuse a body larger than --max-filesize (exit 63).
(($(wc -c < "$input") <= maximum)) || exit 63
cp -- "$input" "$output"
[[ ${TM_TEST_CORRUPT:-false} != true ]] || printf corrupt >> "$output"
[[ -z ${TM_TEST_CORRUPT_URL:-} || $url != *"$TM_TEST_CORRUPT_URL" ]] || printf corrupt >> "$output"
printf '%s' "${TM_TEST_HTTP:-200}"
MOCK
chmod 700 "$test_work/mock-bin/curl"
export PATH="$test_work/mock-bin:$PATH" TM_TEST_CURL_LOG="$test_work/curl.log" TM_TEST_SOURCE="$valid"
# The mock's contract, written out here: each request acquisition must never
# make has its own status, and an expected request passes.
mock_status() { local status=0; "$test_work/mock-bin/curl" "$@" > /dev/null 2>&1 || status=$?; printf '%s' "$status"; }
mock_url=https://registry.npmjs.org/@anthropic-ai/claude-code-linux-arm64-musl/-/claude-code-linux-arm64-musl-2.1.270.tgz
[[ $(mock_status --proto =https -- "$mock_url") == 40 ]] || fail 'curl mock without -q'
[[ $(mock_status -q -L -- "$mock_url") == 41 ]] || fail 'curl mock with --location'
[[ $(mock_status -q --proto =https --max-time 180 --max-filesize 1 -- https://example.invalid/) == 42 ]] || fail 'curl mock with an unknown URL'
[[ $(mock_status -q --connect-timeout 5 -- "$mock_url") == 43 ]] || fail 'curl mock with another connect timeout'
[[ $(mock_status -q --retry 2 -- "$mock_url") == 44 ]] || fail 'curl mock with --retry'
[[ $(mock_status -q --proto =https --max-time 180 --max-filesize 1 --output "$test_work/mock-out" -- "$mock_url") == 63 ]] ||
    fail 'curl mock past --max-filesize'
[[ $(mock_status -q --proto =https --max-time 180 --max-filesize 1073741824 --output "$test_work/mock-out" -- "$mock_url") == 0 ]] ||
    fail 'curl mock refused an expected request'
cmp -- "$valid/npm.tgz" "$test_work/mock-out" || fail 'curl mock served the wrong document'
rm -f -- "$test_work/mock-out" "$TM_TEST_CURL_LOG" "$TM_TEST_CURL_LOG.args"
pass 'curl mock: unexpected requests have their own statuses, and an expected one passes'
mkdir -- "$test_work/online" "$test_work/cache"
tm_acquire "$test_work/online" "$test_work/cache" "$valid/compatibility.json" pinned pinned false > "$test_work/online-result.json"
mapfile -t requests < "$TM_TEST_CURL_LOG"
[[ ${#requests[@]} == 2 ]]
pass 'Bash download limits, curlrc suppression, HTTPS-only and source verification'
mkdir -- "$test_work/offline"
: > "$TM_TEST_CURL_LOG"
tm_acquire "$test_work/offline" "$test_work/cache" "$valid/compatibility.json" pinned pinned true > "$test_work/offline-result.json"
[[ ! -s $TM_TEST_CURL_LOG ]]
cmp -- "$test_work/online/payload.json" "$test_work/offline/payload.json"
pass 'offline reconstruction reuses verified archives without HTTP or authentication'

cache_key=$("$TM_CORE" acquire-field "$valid/plan.json" claude-cache)
printf damaged > "$test_work/cache/$cache_key"
mkdir -- "$test_work/damaged-offline" "$test_work/repaired-cache"
must_fail offline_unavailable tm_acquire "$test_work/damaged-offline" "$test_work/cache" "$valid/compatibility.json" pinned pinned true
tm_acquire "$test_work/repaired-cache" "$test_work/cache" "$valid/compatibility.json" pinned pinned false > "$test_work/repaired-result.json"
mapfile -t requests < "$TM_TEST_CURL_LOG"
[[ ${#requests[@]} == 1 ]]
pass 'damaged cache rejected offline and repaired online'

mkdir -- "$test_work/symlink-cache" "$test_work/symlink-release"
printf preserve > "$test_work/foreign"
ln -s "$test_work/foreign" "$test_work/symlink-cache/$cache_key"
must_fail unsafe_path tm_acquire "$test_work/symlink-release" "$test_work/symlink-cache" "$valid/compatibility.json" pinned pinned false
[[ $(<"$test_work/foreign") == preserve ]]
pass 'cache symlink and foreign content preserved'

mkdir -- "$test_work/bad-download" "$test_work/bad-cache" "$test_work/redirect-release" "$test_work/redirect-cache"
export TM_TEST_CORRUPT=true
must_fail integrity_failed tm_acquire "$test_work/bad-download" "$test_work/bad-cache" "$valid/compatibility.json" pinned pinned false
unset TM_TEST_CORRUPT
[[ ! -e "$test_work/bad-download/payload.json" && ! -e "$test_work/bad-cache/$cache_key" ]]
export TM_TEST_HTTP=302
must_fail download_failed tm_acquire "$test_work/redirect-release" "$test_work/redirect-cache" "$valid/compatibility.json" pinned pinned false
unset TM_TEST_HTTP
pass 'bad downloads and redirects never publish a payload or cache archive'

# Alpine replaces the musl package file in a branch's rolling repository
# whenever it rebuilds musl, and keeps the root filesystem archive of every
# numbered release. A release that pinned the package file stopped installing
# on new devices the day that happened (0.22.0); releases now pin the loader
# in a release archive.
fixture release-archive
released=$test_work/release-archive
alpine=https://dl-cdn.alpinelinux.org/alpine
release_file=v3.24/releases/aarch64/alpine-minirootfs-3.24.2-aarch64.tar.gz
"$TM_CORE" acquire-plan "$released/compatibility.json" pinned pinned > "$released/plan.json"
[[ $("$TM_CORE" acquire-field "$released/plan.json" musl-url) == "$alpine/$release_file" ]]
mkdir -- "$released/release"
"$TM_CORE" acquire-extract "$released/plan.json" "$released/npm.tgz" "$released/alpine-minirootfs.tar.gz" "$released/release" > "$released/result.json"
# The loader is the same file whichever archive supplied it, under the same digest.
cmp -- "$valid/original-loader" "$released/release/lib/ld-musl-aarch64.so.1"
[[ $("$TM_CORE" json-get "$released/release/payload.json" musl.loader_sha256) == "$("$TM_CORE" json-get "$valid/compatibility.json" musl.loader_sha256)" ]]
[[ $("$TM_CORE" json-get "$released/release/payload.json" musl.url) == "$alpine/$release_file" ]]
# Nothing else from Alpine's file system is installed.
[[ $(ls -A -- "$released/release/lib") == ld-musl-aarch64.so.1 ]]
for stray in bin etc usr tmp; do [[ ! -e "$released/release/$stray" ]] || fail "the release archive's $stray was installed"; done
pass 'an Alpine release archive supplies the same loader bytes and nothing else from its file system'

for other in v3.24/releases/aarch64/alpine-minirootfs-3.23.2-aarch64.tar.gz v3.24/releases/aarch64/alpine-minirootfs-3.24.0_rc1-aarch64.tar.gz \
    v3.24/releases/x86_64/alpine-minirootfs-3.24.2-x86_64.tar.gz latest-stable/releases/aarch64/alpine-minirootfs-3.24.2-aarch64.tar.gz \
    edge/releases/aarch64/alpine-minirootfs-20261101-aarch64.tar.gz v3.24/main/aarch64/musl-1.2.6-r3.apk; do
    sed "s#$alpine/$release_file#$alpine/$other#" "$released/compatibility.json" > "$released/other.json"
    grep -Fq -- "$alpine/$other" "$released/other.json"
    must_fail invalid_source "$TM_CORE" acquire-plan "$released/other.json" pinned pinned
done
pass 'a loader pin names one numbered Alpine release for this architecture, or the package of the pinned build'

for mode in release-merged-usr release-missing-loader; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    expected=unsafe_archive; [[ $mode != release-missing-loader ]] || expected=invalid_archive
    must_fail "$expected" "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/alpine-minirootfs.tar.gz" "$test_work/$mode/release"
    [[ ! -e "$test_work/$mode/release/payload.json" ]]
done
pass 'a release archive without a plain lib/ld-musl-aarch64.so.1 is refused; a linked lib directory is not followed'

# The stand-in server is now Alpine after a rebuild of musl: every package
# file an earlier pin could name is gone, and the release archive is served.
export TM_TEST_GONE_URL=/main/aarch64/musl-
mkdir -- "$test_work/rebuilt" "$test_work/rebuilt-cache" "$test_work/lasting" "$test_work/lasting-cache" "$test_work/legacy-repair"
# What broke: a first installation, with an empty cache, from a package pin.
must_fail download_failed tm_acquire "$test_work/rebuilt" "$test_work/rebuilt-cache" "$valid/compatibility.json" pinned pinned false
[[ ! -e "$test_work/rebuilt/payload.json" ]]
# The same first installation with the loader pinned in a release archive.
export TM_TEST_SOURCE="$released"
: > "$TM_TEST_CURL_LOG"
tm_acquire "$test_work/lasting" "$test_work/lasting-cache" "$released/compatibility.json" pinned pinned false > "$test_work/lasting-result.json"
mapfile -t requests < "$TM_TEST_CURL_LOG"
[[ ${#requests[@]} == 2 && ${requests[1]} == "$alpine/$release_file" ]]
cmp -- "$valid/original-loader" "$test_work/lasting/lib/ld-musl-aarch64.so.1"
[[ $("$TM_CORE" json-get "$test_work/lasting-result.json" verified) == true ]]
pass 'a first installation still succeeds after Alpine rebuilds musl when the loader is pinned in a release archive'

# A release installed from the package before the rebuild keeps its receipt
# and its cached archive. It is rebuilt offline from them, byte for byte, and
# its receipt goes on naming the source it was verified against.
export TM_TEST_SOURCE="$valid"
: > "$TM_TEST_CURL_LOG"
tm_acquire "$test_work/legacy-repair" "$test_work/cache" "$test_work/online/payload.json" pinned pinned true > /dev/null
[[ ! -s $TM_TEST_CURL_LOG ]]
cmp -- "$test_work/online/payload.json" "$test_work/legacy-repair/payload.json"
[[ $("$TM_CORE" json-get "$test_work/legacy-repair/payload.json" musl.url) == "$alpine/v3.24/main/aarch64/musl-1.2.6-r2.apk" ]]
unset TM_TEST_GONE_URL
pass 'a release installed from the package address still repairs offline from its receipt and cache'

fixture unverified
export TM_TEST_SOURCE="$test_work/unverified"
mkdir -- "$test_work/next" "$test_work/next-cache" "$test_work/next-repair"
tm_acquire_plan "$TM_TEST_SOURCE/compatibility.json" latest allow-unverified false "$test_work/next-plan.json"
[[ $("$TM_CORE" acquire-field "$test_work/next-plan.json" version) == 2.1.271 ]]
tm_acquire "$test_work/next" "$test_work/next-cache" "$test_work/next-plan.json" pinned allow-unverified false > "$test_work/next-result.json"
[[ $("$TM_CORE" json-get "$test_work/next-result.json" verified) == false ]]
must_fail unverified_version "$TM_CORE" acquire-plan "$test_work/next/payload.json" pinned pinned
: > "$TM_TEST_CURL_LOG"
tm_acquire "$test_work/next-repair" "$test_work/next-cache" "$test_work/next/payload.json" pinned allow-unverified true > "$test_work/next-repair-result.json"
[[ ! -s $TM_TEST_CURL_LOG ]]
cmp -- "$test_work/next/payload.json" "$test_work/next-repair/payload.json"
must_fail offline_unavailable tm_acquire_plan "$valid/compatibility.json" latest allow-unverified true "$test_work/no-offline-latest.json"
pass 'explicit unverified version resolution, truthful receipt and offline repair'

# Signed releases. The fixture is Anthropic's real manifest and signature for
# 2.1.295, checked against the release key built into the helper.
fixture signed
signed=$test_work/signed
record=$test_root/tests/fixtures/release-2.1.295.json
signed_digest=$("$TM_CORE" json-get "$record" linux_arm64_musl_sha256)
"$TM_CORE" json-get "$record" manifest_base64 | base64 -d > "$signed/manifest.json"
"$TM_CORE" json-get "$record" signature_base64 | base64 -d > "$signed/manifest.json.sig"
"$TM_CORE" json-get "$record" foreign_signature_base64 | base64 -d > "$signed/foreign.sig"
[[ $("$TM_CORE" sha256 "$signed/manifest.json") == "$("$TM_CORE" json-get "$record" manifest_sha256)" ]]
"$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" \
    "$signed/manifest.json" "$signed/manifest.json.sig" > "$signed/plan.json"
[[ $("$TM_CORE" json-get "$signed/plan.json" compatibility_status) == signed ]]
[[ $("$TM_CORE" json-get "$signed/plan.json" verified) == true ]]
[[ $("$TM_CORE" json-get "$signed/plan.json" claude.binary_sha256) == "$signed_digest" ]]
[[ $("$TM_CORE" json-get "$signed/plan.json" claude.signed_manifest_sha256) == "$("$TM_CORE" json-get "$record" manifest_sha256)" ]]
[[ $("$TM_CORE" json-get "$signed/plan.json" claude.signing_key) == 31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE ]]
[[ ! -e "$signed/manifest.json.sig.key" ]] || fail 'staged release key was left behind'
pass "Anthropic's signature admits an exact version and supplies the executable digest"

sed 's/2\.1\.295/2.1.296/' "$signed/manifest.json" > "$signed/tampered.json"
must_fail signature_invalid "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/tampered.json" "$signed/manifest.json.sig"
must_fail signature_invalid "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/foreign.sig"
head -c 400 "$signed/manifest.json.sig" > "$signed/truncated.sig"
must_fail signature_invalid "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/truncated.sig"
: > "$signed/empty.sig"
must_fail signature_invalid "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/empty.sig"
[[ ! -e "$signed/foreign.sig.key" && ! -e "$signed/truncated.sig.key" && ! -e "$signed/empty.sig.key" ]] || fail 'staged release key was left behind after a rejection'
# A signature file may have 64 KiB (65536 bytes); a larger one is refused
# before gpgv runs. An armored body needs one full base64 quantum (4
# characters) to name its first packet.
{ cat "$signed/manifest.json.sig"; head -c $((65536 - $(stat -c %s "$signed/manifest.json.sig"))) /dev/zero; } > "$signed/padded.sig"
[[ $(stat -c %s "$signed/padded.sig") == 65536 ]]
# gpgv decides what trailing zeros mean; only the size check is asserted here.
if ! "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/padded.sig" \
    > "$signed/padded-plan.json" 2> "$test_work/rejected.err"; then
    [[ $(<"$test_work/rejected.err") == *signature_invalid* ]] || fail 'a 64 KiB signature was refused for its size'
fi
printf '\0' >> "$signed/padded.sig"
must_fail invalid_file "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/padded.sig"
# The recorded signature is armored; its packets alone are a binary signature.
sed -n '/^$/,/^[=-]/p' "$signed/manifest.json.sig" | sed '/^$/d;/^[=-]/d' | base64 -d > "$signed/binary.sig"
"$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/binary.sig" > "$signed/binary-plan.json"
[[ $("$TM_CORE" json-get "$signed/binary-plan.json" verified) == true ]] || fail 'binary signature not admitted'
printf '%s\n' '-----BEGIN PGP SIGNATURE-----' '' 'iQE' > "$signed/short-armor.sig"
must_fail 'not a detached signature' "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/short-armor.sig"
pass 'tampered manifest, another signer, and damaged or empty signatures are rejected'

# The release key also signs inline documents. One of those is not a detached
# signature for anything, whatever the installed gpgv would make of it.
"$TM_CORE" json-get "$record" inline_signed_base64 | base64 -d > "$signed/inline-signed"
grep -q -- '-----BEGIN PGP SIGNED MESSAGE-----' "$signed/inline-signed"
must_fail 'not a detached signature' "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/inline-signed"
sed 's/BEGIN PGP SIGNED MESSAGE/BEGIN PGP SIGNATURE/' "$signed/inline-signed" > "$signed/relabelled-inline"
must_fail signature_invalid "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/relabelled-inline"
printf '%s\n' '-----BEGIN PGP SIGNATURE-----' 'no blank line or packets' > "$signed/hollow.sig"
must_fail 'not a detached signature' "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/hollow.sig"
pass 'a document signed inline by the release key is not a detached manifest signature'

# The verdict is read from gpgv's machine status, strictly. A stand-in gpgv
# replays each report an untrustworthy or older verifier could produce.
mkdir -- "$test_work/gpgv-bin" "$test_work/no-gpgv"
printf '#!%s\nprintf "%%s\\n" "$TM_TEST_GPGV_STATUS"\nexit "${TM_TEST_GPGV_EXIT:-0}"\n' "$(command -v bash)" > "$test_work/gpgv-bin/gpgv"
chmod 700 "$test_work/gpgv-bin/gpgv"
signer=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
goodsig="[GNUPG:] GOODSIG BAA929FF1A7ECACE Anthropic Claude Code Release Signing <security@anthropic.com>"
validsig="[GNUPG:] VALIDSIG $signer 2026-10-08 1791479448 0 4 0 1 10 00 $signer"
replay() {
    TM_TEST_GPGV_STATUS=$1 TM_TEST_GPGV_EXIT=${2:-0} PATH="$test_work/gpgv-bin:$PATH" "$TM_CORE" acquire-plan \
        "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/manifest.json.sig"
}
replay "$goodsig"$'\n'"$validsig" > "$signed/replayed-plan.json"
cmp -- "$signed/plan.json" "$signed/replayed-plan.json"
must_fail signature_invalid replay "$goodsig"$'\n'"$validsig" 1
# A keyword is a whole word after the "[GNUPG:] " tag: longer keywords that
# share a prefix, and a tag without its space, are other lines.
replay "$goodsig"$'\n'"$validsig"$'\n''[GNUPG:] GOODSIGEXTRA x'$'\n''[GNUPG:] BADSIGNATURE x'$'\n''[GNUPG:]GOODSIG x' > "$signed/prefixed-plan.json"
cmp -- "$signed/plan.json" "$signed/prefixed-plan.json"
must_fail signature_invalid replay "$goodsig"
must_fail signature_invalid replay "$validsig"
must_fail signature_invalid replay ''
must_fail signature_invalid replay "$goodsig"$'\n'"${validsig/ 00 / 01 }"
must_fail signature_invalid replay "$goodsig"$'\n'"${validsig% *} 0000000000000000000000000000000000000000"
must_fail signature_invalid replay "$goodsig"$'\n'"[GNUPG:] VALIDSIG $signer"
must_fail signature_invalid replay "$goodsig"$'\n'"$validsig"$'\n'"$goodsig"$'\n'"$validsig"
for refusal in 'BADSIG BAA929FF1A7ECACE x' 'ERRSIG BAA929FF1A7ECACE 1 10 00 1791479448 9' 'EXPSIG BAA929FF1A7ECACE x' \
    'EXPKEYSIG BAA929FF1A7ECACE x' 'REVKEYSIG BAA929FF1A7ECACE x' 'NO_PUBKEY BAA929FF1A7ECACE'; do
    must_fail signature_invalid replay "$goodsig"$'\n'"$validsig"$'\n'"[GNUPG:] $refusal"
done
must_fail prerequisites env PATH="$test_work/no-gpgv" "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/manifest.json.sig"
# A verifier exiting 127 cannot be told from one that is not installed; 126,
# the launcher's setup failure status, still leaves the signature unverified.
must_fail prerequisites replay "$goodsig"$'\n'"$validsig" 127
must_fail signature_invalid replay "$goodsig"$'\n'"$validsig" 126
pass 'only one good signature of the binary manifest by the built-in key is accepted; gpgv is required'

# A genuine signature for a different version does not admit this one, a
# channel name is not a version, and the signature is never optional.
sed 's/"version":"2\.1\.295"/"version":"2.1.294"/' "$signed/registry.json" > "$signed/registry-294.json"
must_fail invalid_metadata "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.294 signed "$signed/registry-294.json" "$signed/manifest.json" "$signed/manifest.json.sig"
must_fail invalid_version "$TM_CORE" acquire-plan "$signed/compatibility.json" latest signed
must_fail invalid_arguments "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json"
# acquire-plan takes 3, 4 or 6 operands; 2, 5 and 7 are refused.
must_fail invalid_arguments "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295
must_fail invalid_arguments "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json"
must_fail invalid_arguments "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 signed "$signed/registry.json" "$signed/manifest.json" "$signed/manifest.json.sig" extra
must_fail unverified_version "$TM_CORE" acquire-plan "$signed/compatibility.json" 2.1.295 pinned
pass 'a signature covers one exact version and cannot be skipped by the signed policy'

# The registry archive here does not hold the executable Anthropic signed.
mkdir -- "$signed/release"
must_fail integrity_failed "$TM_CORE" acquire-extract "$signed/plan.json" "$signed/npm.tgz" "$signed/musl.apk" "$signed/release"
[[ ! -e "$signed/release/payload.json" ]]
pass 'an executable that differs from the signed SHA-256 is rejected'

# Receipt round trip for a signed release, using the fixture executable's own digest.
fixture_digest=$("$TM_CORE" sha256 "$signed/original-claude")
sed "s/$signed_digest/$fixture_digest/" "$signed/plan.json" > "$signed/matching-plan.json"
mkdir -- "$signed/accepted" "$signed/rebuilt"
"$TM_CORE" acquire-extract "$signed/matching-plan.json" "$signed/npm.tgz" "$signed/musl.apk" "$signed/accepted" > "$signed/receipt.json"
[[ $("$TM_CORE" json-get "$signed/accepted/payload.json" compatibility_status) == signed ]]
[[ $("$TM_CORE" json-get "$signed/accepted/payload.json" verified) == true ]]
[[ $("$TM_CORE" json-get "$signed/accepted/payload.json" claude.signing_key) == 31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE ]]
"$TM_CORE" acquire-plan "$signed/accepted/payload.json" pinned pinned > "$signed/repair-plan.json"
"$TM_CORE" acquire-extract "$signed/repair-plan.json" "$signed/npm.tgz" "$signed/musl.apk" "$signed/rebuilt" > /dev/null
cmp -- "$signed/accepted/payload.json" "$signed/rebuilt/payload.json"
sed 's/"compatibility_status":"signed"/"compatibility_status":"pinned"/' "$signed/accepted/payload.json" > "$signed/relabelled.json"
must_fail invalid_metadata "$TM_CORE" acquire-plan "$signed/relabelled.json" pinned pinned
grep -v signed_manifest_sha256 "$signed/accepted/payload.json" > "$signed/stripped.json"
must_fail invalid_metadata "$TM_CORE" acquire-plan "$signed/stripped.json" pinned pinned
pass 'signed receipt keeps its provenance, repairs offline and cannot be relabelled'

# The shell layer: channel pointer, signed manifest and signature downloads.
export TM_TEST_SOURCE="$signed"
printf '2.1.295' > "$signed/channel"
: > "$TM_TEST_CURL_LOG"
[[ $(tm_channel_version latest) == 2.1.295 && $(tm_channel_version stable) == 2.1.295 ]]
must_fail invalid_channel tm_channel_version nightly
printf '%s\n' '<html>not a version</html>' > "$signed/channel"
must_fail invalid_channel tm_channel_version latest
# The channel cap is 64 bytes: an exact version, a newline and padding fit;
# one byte more is refused before the version is read.
: > "$signed/channel"
must_fail invalid_channel tm_channel_version latest
printf '2.1.295\n%56s' '' > "$signed/channel"
[[ $(wc -c < "$signed/channel") == 64 && $(tm_channel_version latest) == 2.1.295 ]] || fail '64-byte channel refused'
printf ' ' >> "$signed/channel"
must_fail download_failed tm_channel_version latest
printf '2.1.295' > "$signed/channel"
: > "$TM_TEST_CURL_LOG" && : > "$TM_TEST_CURL_LOG.args"
tm_acquire_plan "$signed/compatibility.json" 2.1.295 signed false "$signed/shell-plan.json"
cmp -- "$signed/plan.json" "$signed/shell-plan.json"
mapfile -t requests < "$TM_TEST_CURL_LOG"
[[ ${#requests[@]} == 3 && ${requests[1]} == */2.1.295/manifest.json && ${requests[2]} == */2.1.295/manifest.json.sig ]]
# Metadata caps match the limits tm-core reads them with, written out so that a
# changed production value fails: 1 MiB (TM_METADATA_MAX) for registry metadata
# and the signed manifest, 64 KiB for the detached signature. No retry.
mapfile -t arguments < "$TM_TEST_CURL_LOG.args"
transfer='--connect-timeout 15 --max-time 180 --max-filesize'
[[ ${#arguments[@]} == 3 && ${arguments[0]} == *" $transfer 1048576 --output "*/metadata.json" "* &&
   ${arguments[1]} == *" $transfer 1048576 --output "*/manifest.json" "* &&
   ${arguments[2]} == *" $transfer 65536 --output "*/manifest.json.sig" "* &&
   ${arguments[*]} != *--retry* ]] || { printf '%s\n' "${arguments[@]}" >&2; fail 'signed metadata transfer arguments changed'; }
for size in 65536 65537; do
    cp -- "$signed/manifest.json.sig" "$signed/manifest.json.sig.saved"
    missing=$((size - $(wc -c < "$signed/manifest.json.sig")))
    head -c "$missing" /dev/zero >> "$signed/manifest.json.sig"
    rm -f -- "$signed/sized-plan.json"
    if ((size == 65536)); then
        # Admitted by curl; whatever gpgv makes of the padding, it is no download failure.
        tm_acquire_plan "$signed/compatibility.json" 2.1.295 signed false "$signed/sized-plan.json" 2> "$test_work/sized.err" || :
        ! grep -q download_failed "$test_work/sized.err" || fail 'a 64 KiB signature was refused'
    else
        must_fail download_failed tm_acquire_plan "$signed/compatibility.json" 2.1.295 signed false "$signed/sized-plan.json"
    fi
    mv -f -- "$signed/manifest.json.sig.saved" "$signed/manifest.json.sig"
done
must_fail offline_unavailable tm_acquire_plan "$signed/compatibility.json" 2.1.295 signed true "$signed/offline-plan.json"
# Bytes appended to the downloaded manifest are not the bytes Anthropic signed.
export TM_TEST_CORRUPT_URL=/manifest.json
must_fail signature_invalid tm_acquire_plan "$signed/compatibility.json" 2.1.295 signed false "$signed/corrupt-plan.json"
unset TM_TEST_CORRUPT_URL
[[ ! -e "$signed/offline-plan.json" && ! -e "$signed/corrupt-plan.json" ]]
: > "$TM_TEST_CURL_LOG"
tm_acquire_plan "$signed/compatibility.json" pinned signed false "$signed/pin-plan.json"
[[ ! -s $TM_TEST_CURL_LOG && $("$TM_CORE" json-get "$signed/pin-plan.json" compatibility_status) == pinned ]]
pass 'channel lookup and signed plans download only the registry record, manifest and signature'

# Native backend: the release is prepared once, at installation, to run without
# PRoot. The fixtures are synthetic, so a stand-in performs patchelf's one edit;
# real patchelf meets the real executable in device acceptance.
mkdir -- "$test_work/tool-bin" "$test_work/no-tools"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror "$test_root/tests/fake_patchelf.c" -o "$test_work/tool-bin/patchelf"
with_patchelf() { PATH="$test_work/tool-bin:$PATH" "$@"; }

# Exercise the helper's own protocol independently of the parent's error mapping.
check_patch() {
    local expected=$1 message=$2 status=0
    shift 2
    "$test_work/tool-bin/patchelf" "$@" > "$test_work/patch.out" 2> "$test_work/patch.err" || status=$?
    [[ $status == "$expected" ]] || fail "fake patchelf returned $status, expected $expected"
    [[ ! -s $test_work/patch.out ]] || fail 'unexpected helper stdout'
    if [[ $expected == 0 ]]; then
        [[ ! -s $test_work/patch.err ]] || fail 'unexpected helper stderr on success'
    else
        printf 'fake patchelf: %s\n' "$message" | cmp - "$test_work/patch.err"
    fi
}
target=$test_work/patch-target
check_patch 64 'expected --set-interpreter PATH FILE'
check_patch 64 'expected --set-interpreter PATH FILE' --unknown /ld "$target"
check_patch 64 'expected --set-interpreter PATH FILE' --set-interpreter /ld "$target" extra
check_patch 65 'cannot open target' --set-interpreter /ld "$target"
printf 'short' > "$target"
check_patch 65 'truncated ELF header' --set-interpreter /ld "$target"
cp "$valid/original-claude" "$target"
printf 'bad!' | dd of="$target" conv=notrunc 2>/dev/null
check_patch 65 'invalid ELF magic' --set-interpreter /ld "$target"
# A complete ELF64 header followed by too little data for a program header,
# even after the helper appends the short, NUL-terminated interpreter.
head -c 64 "$valid/original-claude" > "$target"
check_patch 67 'truncated program header' --set-interpreter /ld "$target"
cp "$valid/original-loader" "$target"
check_patch 69 'missing PT_INTERP' --set-interpreter /ld "$target"
cp "$valid/original-claude" "$target"
check_patch 0 '' --set-interpreter /ld "$target"
printf '/ld\0' > "$test_work/expected-path"
tail -c 4 "$target" | cmp - "$test_work/expected-path"
pass 'fake patchelf diagnostics and statuses 64, 65, 67, 69 and silent rewrite with terminated path'

[[ $("$TM_CORE" json-get "$valid/plan.json" backend) == unmodified-musl-proot ]]
"$TM_CORE" acquire-backend "$valid/plan.json" native > "$valid/native-plan.json"
[[ $("$TM_CORE" json-get "$valid/native-plan.json" backend) == musl-native ]]
"$TM_CORE" acquire-backend "$valid/native-plan.json" proot > "$valid/back-plan.json"
cmp -- "$valid/plan.json" "$valid/back-plan.json"
must_fail invalid_backend "$TM_CORE" acquire-backend "$valid/plan.json" chroot
native=$valid/native-release
mkdir -- "$native"
with_patchelf "$TM_CORE" acquire-extract "$valid/native-plan.json" "$valid/npm.tgz" "$valid/musl.apk" "$native" > "$valid/native-result.json"
[[ $("$TM_CORE" json-get "$native/payload.json" backend) == musl-native ]]
[[ $("$TM_CORE" json-get "$native/payload.json" native.interpreter) == "$native/lib/ld-musl-aarch64.so.1" ]]
[[ $("$TM_CORE" json-get "$native/payload.json" native.binary_sha256) == "$("$TM_CORE" sha256 "$native/claude")" ]]
[[ $("$TM_CORE" json-get "$native/payload.json" native.loader_sha256) == "$("$TM_CORE" sha256 "$native/lib/ld-musl-aarch64.so.1")" ]]
[[ $("$TM_CORE" json-get "$native/payload.json" native.resolver_sha256) == "$("$TM_CORE" sha256 "$native/lib/tm-resolver.so")" ]]
# The receipt still records the digests of the verified originals.
[[ $("$TM_CORE" json-get "$native/payload.json" claude.binary_sha256) == "$("$TM_CORE" sha256 "$valid/original-claude")" ]]
[[ $("$TM_CORE" json-get "$native/payload.json" musl.loader_sha256) == "$("$TM_CORE" sha256 "$valid/original-loader")" ]]
cmp -- "$native/lib/ld-musl-aarch64.so.1" "$valid/configured-loader"
# The maintainer command names the digest to pin without changing the loader.
[[ $("$TM_CORE" native-loader-sha256 "$valid/original-loader") == "$("$TM_CORE" sha256 "$valid/configured-loader")" ]]
[[ $("$TM_CORE" sha256 "$valid/original-loader") == "$("$TM_CORE" json-get "$valid/compatibility.json" musl.loader_sha256)" ]]
must_fail native_unsupported "$TM_CORE" native-loader-sha256 "$valid/configured-loader"
cmp -- "$native/lib/tm-resolver.so" "$test_root/build/tm-resolver.so"
[[ $(stat -c %s "$native/lib/ld-musl-aarch64.so.1") == "$(stat -c %s "$valid/original-loader")" ]]
# Exactly the three constants differ: 15 + 2 + 2 bytes.
[[ $(cmp -l "$valid/original-loader" "$native/lib/ld-musl-aarch64.so.1" | wc -l) == 19 ]]
grep -aq '/proc/self/fd/99' "$native/lib/ld-musl-aarch64.so.1" && grep -aq 'TM_PRELOAD' "$native/lib/ld-musl-aarch64.so.1" && grep -aq 'TM_LIBRARY_PATH' "$native/lib/ld-musl-aarch64.so.1"
! grep -aq -e '/etc/resolv.conf' -e 'LD_PRELOAD' -e 'LD_LIBRARY_PATH' "$native/lib/ld-musl-aarch64.so.1" || fail 'a loader constant was left in place'
# In the executable only the program header that names the loader changed
# (three 8-byte fields), and the new loader path was added.
original_size=$(stat -c %s "$valid/original-claude")
changed=$(cmp -l -n "$original_size" "$valid/original-claude" "$native/claude" | wc -l) || :
((changed > 0 && changed <= 24)) || fail "the executable changed in $changed bytes besides its loader path"
grep -aq -- "$native/lib/ld-musl-aarch64.so.1" "$native/claude"
pass 'native release: loader configured to its pinned digest, resolver object installed, loader path set and recorded'

# The loader from a release archive is the same file, so it configures to the
# same pinned digest.
"$TM_CORE" acquire-backend "$released/plan.json" native > "$released/native-plan.json"
mkdir -- "$released/native-release"
with_patchelf "$TM_CORE" acquire-extract "$released/native-plan.json" "$released/npm.tgz" "$released/alpine-minirootfs.tar.gz" "$released/native-release" > /dev/null
cmp -- "$released/native-release/lib/ld-musl-aarch64.so.1" "$valid/configured-loader"
[[ $("$TM_CORE" json-get "$released/native-release/payload.json" native.loader_sha256) == "$("$TM_CORE" json-get "$native/payload.json" native.loader_sha256)" ]]
[[ $("$TM_CORE" json-get "$released/native-release/payload.json" musl.native_loader_sha256) == "$("$TM_CORE" json-get "$valid/compatibility.json" musl.native_loader_sha256)" ]]
pass 'the native backend configures a loader from a release archive to the same pinned digest'

"$TM_CORE" acquire-plan "$native/payload.json" pinned pinned > "$valid/native-repair-plan.json"
[[ $("$TM_CORE" json-get "$valid/native-repair-plan.json" backend) == musl-native ]]
if "$TM_CORE" json-get "$valid/native-repair-plan.json" native > /dev/null 2>&1; then fail 'a plan carried installed digests from an old receipt'; fi
mkdir -- "$valid/native-rebuilt"
with_patchelf "$TM_CORE" acquire-extract "$valid/native-repair-plan.json" "$valid/npm.tgz" "$valid/musl.apk" "$valid/native-rebuilt" > /dev/null
[[ $("$TM_CORE" json-get "$valid/native-rebuilt/payload.json" native.loader_sha256) == "$("$TM_CORE" json-get "$native/payload.json" native.loader_sha256)" ]]
[[ $("$TM_CORE" json-get "$valid/native-rebuilt/payload.json" native.interpreter) == "$valid/native-rebuilt/lib/ld-musl-aarch64.so.1" ]]
pass 'a native receipt rebuilds as native, with fresh installed digests'

for mode in native-wrong-loader-hash native-missing-setting native-duplicate-setting native-unpinned; do
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    expected=native_unsupported; [[ $mode != native-wrong-loader-hash ]] || expected=integrity_failed
    if [[ $mode == native-unpinned ]]; then
        must_fail native_unsupported "$TM_CORE" acquire-backend "$test_work/$mode/plan.json" native
        continue
    fi
    "$TM_CORE" acquire-backend "$test_work/$mode/plan.json" native > "$test_work/$mode/native-plan.json"
    mkdir -- "$test_work/$mode/release"
    must_fail "$expected" with_patchelf "$TM_CORE" acquire-extract "$test_work/$mode/native-plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
    [[ ! -e "$test_work/$mode/release/payload.json" ]]
    # The same sources still install under PRoot, byte for byte.
    mkdir -- "$test_work/$mode/proot-release"
    "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/proot-release" > /dev/null
    cmp -- "$test_work/$mode/original-loader" "$test_work/$mode/proot-release/lib/ld-musl-aarch64.so.1"
done
pass 'a loader that does not configure to its pinned digest never becomes a native release'

# patchelf missing, failing, or reporting success without doing the edit.
for case in missing failing idle; do
    mkdir -- "$valid/patchelf-$case"
    tools=$test_work/no-tools expected=native_failed
    case $case in
        missing) expected=prerequisites ;;
        failing) tools=$test_work/patchelf-failing; mkdir -- "$tools"; printf '#!%s\nexit 1\n' "$(command -v bash)" > "$tools/patchelf" ;;
        idle) tools=$test_work/patchelf-idle; mkdir -- "$tools"; printf '#!%s\nexit 0\n' "$(command -v bash)" > "$tools/patchelf" ;;
    esac
    [[ $case == missing ]] || chmod 700 "$tools/patchelf"
    must_fail "$expected" env PATH="$tools" "$TM_CORE" acquire-extract "$valid/native-plan.json" "$valid/npm.tgz" "$valid/musl.apk" "$valid/patchelf-$case"
    [[ ! -e "$valid/patchelf-$case/payload.json" ]]
done
# Replay every fixture failure at the process boundary. The parent's own
# message must stay the same even when a tool writes to stderr.
for status in 64 65 66 67 68 69; do
    tools=$test_work/patchelf-failing
    mkdir -- "$valid/exit-$status"
    printf '#!%s\necho fixture >&2\nexit %s\n' "$(command -v bash)" "$status" > "$tools/patchelf"
    must_fail native_failed env PATH="$tools" "$TM_CORE" acquire-extract "$valid/native-plan.json" \
        "$valid/npm.tgz" "$valid/musl.apk" "$valid/exit-$status"
    [[ $(<"$test_work/rejected.err") == $'fixture\n'"termux-muscle: native_failed: patchelf could not set the executable's loader path; the existing runtime was preserved." ]]
    [[ ! -e "$valid/exit-$status/payload.json" ]]
done
pass 'patchelf statuses 64 through 69 retain stderr and the native_failed message'
mkdir -- "$valid/spaced native"
must_fail native_unsupported with_patchelf "$TM_CORE" acquire-extract "$valid/native-plan.json" "$valid/npm.tgz" "$valid/musl.apk" "$valid/spaced native"
[[ ! -e "$valid/spaced native/payload.json" ]]
# The loader also refuses colons and ASCII controls (below 0x20 and DEL 0x7f);
# UTF-8 bytes from 0x80 are ordinary path text.
for name in 'colon:native' $'tab\tnative' $'unit\x1fnative' $'delete\x7fnative'; do
    mkdir -- "$valid/$name"
    must_fail native_unsupported with_patchelf "$TM_CORE" acquire-extract "$valid/native-plan.json" "$valid/npm.tgz" "$valid/musl.apk" "$valid/$name"
    [[ ! -e "$valid/$name/payload.json" ]]
done
mkdir -- "$valid/~native-é"
with_patchelf "$TM_CORE" acquire-extract "$valid/native-plan.json" "$valid/npm.tgz" "$valid/musl.apk" "$valid/~native-é" > /dev/null
[[ $("$TM_CORE" json-get "$valid/~native-é/payload.json" native.interpreter) == "$valid/~native-é/lib/ld-musl-aarch64.so.1" ]]
pass 'native preparation needs patchelf, checks the result itself, refuses spaces, colons and ASCII controls in its path and accepts UTF-8'

# One program header ceiling for both ELF readers. The counts are written out
# here so that a change to TM_ELF_MAX_PROGRAM_HEADERS fails this test.
header_rejection="termux-muscle: invalid_elf: Expected a supported little-endian ARM64 ELF payload."
for count in 0 257; do
    mode=program-headers-$count
    fixture "$mode"
    "$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
    mkdir -- "$test_work/$mode/release"
    must_fail invalid_elf "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
    [[ $(<"$test_work/rejected.err") == "$header_rejection" ]] || fail "$count program headers rejected for another reason"
done
mode=program-headers-256-last-out-of-bounds
fixture "$mode"
"$TM_CORE" acquire-plan "$test_work/$mode/compatibility.json" pinned pinned > "$test_work/$mode/plan.json"
mkdir -- "$test_work/$mode/release"
must_fail invalid_elf "$TM_CORE" acquire-extract "$test_work/$mode/plan.json" "$test_work/$mode/npm.tgz" "$test_work/$mode/musl.apk" "$test_work/$mode/release"
[[ $(<"$test_work/rejected.err") == "termux-muscle: invalid_elf: An ELF segment is out of bounds." ]] || fail 'the 256th program header was not examined'
wide=$test_work/program-headers-256
fixture program-headers-256
"$TM_CORE" acquire-plan "$wide/compatibility.json" pinned pinned > "$wide/plan.json"
mkdir -- "$wide/release"
"$TM_CORE" acquire-extract "$wide/plan.json" "$wide/npm.tgz" "$wide/musl.apk" "$wide/release" > /dev/null
cmp -- "$wide/original-claude" "$wide/release/claude"
"$TM_CORE" acquire-backend "$wide/plan.json" native > "$wide/native-plan.json"
mkdir -- "$wide/native-release"
with_patchelf "$TM_CORE" acquire-extract "$wide/native-plan.json" "$wide/npm.tgz" "$wide/musl.apk" "$wide/native-release" > /dev/null
[[ $("$TM_CORE" json-get "$wide/native-release/payload.json" native.interpreter) == "$wide/native-release/lib/ld-musl-aarch64.so.1" ]]
# The native reader checks the count again after patchelf: a stand-in that
# patches and then rewrites e_phnum (2 bytes, little-endian, at offset 56).
mkdir -- "$test_work/patchelf-count"
for count in 0 257; do
    case $count in 0) bytes='\x00\x00' ;; 257) bytes='\x01\x01' ;; esac
    printf '#!%s\n"%s" "$@" || exit\nprintf "%s" | dd of="$3" bs=1 seek=56 conv=notrunc 2>/dev/null\n' \
        "$(command -v bash)" "$test_work/tool-bin/patchelf" "$bytes" > "$test_work/patchelf-count/patchelf"
    chmod 700 "$test_work/patchelf-count/patchelf"
    mkdir -- "$wide/native-$count"
    must_fail invalid_elf env PATH="$test_work/patchelf-count:$PATH" "$TM_CORE" acquire-extract "$wide/native-plan.json" "$wide/npm.tgz" "$wide/musl.apk" "$wide/native-$count"
    [[ $(<"$test_work/rejected.err") == "termux-muscle: invalid_elf: Cannot read the prepared executable's program headers." ]] || fail "native reader accepted $count program headers"
    [[ ! -e "$wide/native-$count/payload.json" ]]
done
pass 'both ELF readers accept 256 program headers, examine every one and reject 0 and 257'

# Child launch statuses: 127 means the tool could not be executed and is a
# missing prerequisite; a tool that itself exits 127 is indistinguishable.
# 126, the child's own setup failure, is an ordinary failure.
for status in 126 127; do
    tools=$test_work/patchelf-failing
    printf '#!%s\nexit %s\n' "$(command -v bash)" "$status" > "$tools/patchelf"
    expected=native_failed; [[ $status != 127 ]] || expected=prerequisites
    mkdir -- "$valid/child-$status"
    must_fail "$expected" env PATH="$tools" "$TM_CORE" acquire-extract "$valid/native-plan.json" "$valid/npm.tgz" "$valid/musl.apk" "$valid/child-$status"
    [[ ! -e "$valid/child-$status/payload.json" ]]
done
pass 'patchelf exit 127 reads as a missing tool and 126 as a failure'

# Cache cleanup: the pin and every retained release keep their source archives;
# archives that nothing retained refers to are removed.
store=$test_work/prune-root
"$TM_CORE" with-lock "$store" create -- true
retain() {
    "$TM_CORE" with-lock "$store" existing -- bash -c '
        set -euo pipefail
        core=$1 root=$2 version=$3 integrity=$4 archive=$5
        id=$("$core" state "$root" candidate "$version")
        release=$root/releases/$id
        mkdir -- "$release/lib"
        printf "binary %s\n" "$version" > "$release/claude"
        printf "loader\n" > "$release/lib/ld-musl-aarch64.so.1"
        printf "{\"schema\":1,\"backend\":\"unmodified-musl-proot\",\"version\":\"%s\",\"claude\":{\"binary_sha256\":\"%s\"%s},\"musl\":{\"loader_sha256\":\"%s\"%s}}\n" \
            "$version" "$("$core" sha256 "$release/claude")" "${integrity:+,\"integrity\":\"$integrity\"}" \
            "$("$core" sha256 "$release/lib/ld-musl-aarch64.so.1")" "${archive:+,\"sha256\":\"$archive\"}" > "$release/payload.json"
        printf "{\"status\":\"PASS\",\"version\":\"%s\"}\n" "$version" > "$release/test-acceptance.json"
        "$core" state "$root" validate "$id" "$release/test-acceptance.json"
        "$core" state "$root" activate "$id"
    ' _ "$TM_CORE" "$store" "$@"
}
prune() { "$TM_CORE" with-lock "$store" existing -- "$TM_CORE" acquire-prune "$store" "$valid/compatibility.json" "$@"; }
apk_digest=$("$TM_CORE" json-get "$valid/compatibility.json" musl.sha256)
retain 2.1.271 "$("$TM_CORE" json-get "$test_work/next-plan.json" claude.integrity)" "$apk_digest"
retain 2.1.295 "$("$TM_CORE" json-get "$signed/plan.json" claude.integrity)" "$apk_digest"
kept=("$("$TM_CORE" acquire-field "$valid/plan.json" claude-cache)" "$("$TM_CORE" acquire-field "$test_work/next-plan.json" claude-cache)"
      "$("$TM_CORE" acquire-field "$signed/plan.json" claude-cache)" "$("$TM_CORE" acquire-field "$valid/plan.json" musl-cache)")
[[ ${#kept[@]} == 4 && ${kept[0]} != "${kept[1]}" && ${kept[1]} != "${kept[2]}" ]]
zeros=0000000000000000000000000000000000000000000000000000000000000000
stale=("sha512-$zeros$zeros.archive" "sha256-$zeros.archive")
for name in "${kept[@]}" "${stale[@]}" notes.txt; do printf 'archive %s\n' "$name" > "$store/cache/$name"; done
printf preserve > "$test_work/prune-foreign"
ln -s "$test_work/prune-foreign" "$store/cache/sha256-${zeros/0/1}.archive"
mkdir -- "$store/cache/.acquire.leftover"
must_fail lock_required "$TM_CORE" acquire-prune "$store" "$valid/compatibility.json"
prune --dry-run > "$test_work/prune-dry.json"
[[ $("$TM_CORE" json-get "$test_work/prune-dry.json" count) == 2 && $("$TM_CORE" json-get "$test_work/prune-dry.json" complete) == true ]]
for name in "${stale[@]}"; do [[ -f $store/cache/$name ]] || fail 'dry run removed an archive'; done
prune > "$test_work/prune.json"
[[ $("$TM_CORE" json-get "$test_work/prune.json" count) == 2 && $("$TM_CORE" json-get "$test_work/prune.json" bytes) -gt 0 ]]
for name in "${stale[@]}"; do [[ ! -e $store/cache/$name ]] || fail 'unused archive was kept'; done
for name in "${kept[@]}" notes.txt; do [[ -f $store/cache/$name ]] || fail "cache cleanup removed $name"; done
[[ -L $store/cache/sha256-${zeros/0/1}.archive && $(<"$test_work/prune-foreign") == preserve && -d $store/cache/.acquire.leftover ]]
prune > "$test_work/prune-again.json"
[[ $("$TM_CORE" json-get "$test_work/prune-again.json" count) == 0 ]]
# A retained release whose receipt names no sources makes every archive worth keeping.
retain 2.1.296 '' ''
printf 'archive\n' > "$store/cache/${stale[1]}"
prune > "$test_work/prune-unknown.json"
[[ $("$TM_CORE" json-get "$test_work/prune-unknown.json" complete) == false && $("$TM_CORE" json-get "$test_work/prune-unknown.json" count) == 0 ]]
[[ -f $store/cache/${stale[1]} ]]
pass 'cache cleanup keeps pin and retained sources, removes the rest, and spares links, foreign files and unknown receipts'

# versions --available: one registry document labelled against the pin and the
# installation. Numeric ordering, limits, local releases and hostile tags.
listing=$test_work/listing
mkdir -- "$listing"
printf '%s\n' '{"schema":1,"claude":{"version":"2.1.10","pinned_since":"0.3.0","package":"@anthropic-ai/claude-code-linux-arm64-musl"},"pin_history":[{"version":"2.1.9","project_versions":{"first":"0.1.0","last":"0.2.0"},"verified_on":"2026-01-09","report":"compatibility/fixture.json"}]}' > "$listing/compatibility.json"
cat > "$listing/registry.json" <<'JSON'
{"name":"@anthropic-ai/claude-code-linux-arm64-musl",
 "dist-tags":{"latest":"2.1.11","stable":"2.1.9","Bad\u001b[31m":"2.1.11","next":"9.9.9"},
 "versions":{"2.1.8":{},"2.1.9":{},"2.1.10":{},"2.1.11":{"deprecated":"broken"},"2.1.12-beta.1":{},"0.0.0":{}},
 "time":{"2.1.8":"2026-01-08T00:00:00.000Z","2.1.9":"2026-01-09T00:00:00.000Z","2.1.10":"2026-01-10T00:00:00.000Z","2.1.11":"not a date"}}
JSON
fresh=$listing/fresh-root
"$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$fresh" all text > "$listing/all.txt"
[[ ! -e $fresh ]] || fail 'listing created an installation root'
# The wording Eric chose on 2026-12-14: a health line first, "kept for
# rollback", "pinned · tested on the project's phone" (Eric, 2026-12-15), only the latest and stable
# channels, and a two-line footer.
diff -u - "$listing/all.txt" <<'TEXT' || fail 'available listing text changed'
No Claude Code release is active; run termux-muscle install.

Claude Code releases for Termux (linux-arm64-musl), newest first:

VERSION    RELEASED    ON THIS DEVICE     NOTES
2.1.11     -                              latest, deprecated by Anthropic
2.1.10     2026-01-10                     pinned · tested on the project's phone
2.1.9      2026-01-09                     stable, device-tested with Termux Muscle 0.1.0 to 0.2.0
2.1.8      2026-01-08
0.0.0      -

termux-muscle update installs the newest; --claude-version X.Y.Z picks one.
Every release is checked before use; see termux-muscle versions --help.
TEXT
"$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$fresh" 1 text > "$listing/one.txt"
grep -Fq '2.1.11 ' "$listing/one.txt" && grep -Fq '2.1.10 ' "$listing/one.txt" || fail 'limit hid the pinned release'
! grep -Fq '2.1.9 ' "$listing/one.txt" || fail 'the short listing still carries pin history'
! grep -Fqi 'unverified' "$listing/all.txt" || fail 'a signed release is still called unverified'
! grep -Fq '2.1.8 ' "$listing/one.txt" || fail 'limit ignored'
grep -Fq 'Showing 2 of 5 releases; add --all' "$listing/one.txt" || fail 'limit summary missing'
root=$listing/root
"$TM_CORE" with-lock "$root" create -- true
old=$("$TM_CORE" with-lock "$root" existing -- bash "$test_root/tests/test_state.sh" --candidate "$TM_CORE" "$root" 2.1.8 activate)
"$TM_CORE" with-lock "$root" existing -- bash "$test_root/tests/test_state.sh" --candidate "$TM_CORE" "$root" 2.1.7 activate > /dev/null
"$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$root" 2 json > "$listing/local.json"
[[ -n $old && $("$TM_CORE" json-get "$listing/local.json" schema) == termux-muscle.available.v1 ]] || fail 'listing schema'
[[ $("$TM_CORE" json-get "$listing/local.json" active) == 2.1.7 ]] || fail 'active version'
[[ $("$TM_CORE" json-get "$listing/local.json" complete) == false ]] || fail 'partial listing reported complete'
[[ $("$TM_CORE" json-get "$listing/local.json" releases) == '[{"version":"2.1.11","released":null,"pinned":false,"formerly_pinned":null,"active":false,"retained":false,"tags":["latest"],"deprecated":true,"in_registry":true},{"version":"2.1.10","released":"2026-01-10","pinned":true,"formerly_pinned":null,"active":false,"retained":false,"tags":[],"deprecated":false,"in_registry":true},{"version":"2.1.9","released":"2026-01-09","pinned":false,"formerly_pinned":{"version":"2.1.9","project_versions":{"first":"0.1.0","last":"0.2.0"},"verified_on":"2026-01-09","report":"compatibility/fixture.json"},"active":false,"retained":false,"tags":["stable"],"deprecated":false,"in_registry":true},{"version":"2.1.8","released":"2026-01-08","pinned":false,"formerly_pinned":null,"active":false,"retained":true,"tags":[],"deprecated":false,"in_registry":true},{"version":"2.1.7","released":null,"pinned":false,"formerly_pinned":null,"active":true,"retained":false,"tags":[],"deprecated":false,"in_registry":false}]' ]] ||
    { cat -- "$listing/local.json" >&2; fail 'local releases were not labelled'; }
[[ $("$TM_CORE" json-get "$listing/local.json" pin_history) == '[{"version":"2.1.9","project_versions":{"first":"0.1.0","last":"0.2.0"},"verified_on":"2026-01-09","report":"compatibility/fixture.json"}]' ]] || fail 'pin history missing from the JSON listing'
# A manifest without pin_history (older project releases) still lists.
printf '%s\n' '{"schema":1,"claude":{"version":"2.1.10","package":"@anthropic-ai/claude-code-linux-arm64-musl"}}' > "$listing/legacy.json"
"$TM_CORE" acquire-available "$listing/legacy.json" "$listing/registry.json" "$fresh" all text | grep -Fxq '2.1.9      2026-01-09                     stable' || fail 'legacy manifest listing changed'
# A history entry naming the current pin never demotes the pin label.
printf '%s\n' '{"schema":1,"claude":{"version":"2.1.10","package":"@anthropic-ai/claude-code-linux-arm64-musl"},"pin_history":[{"version":"2.1.10","project_versions":{"first":"0.1.0","last":"0.2.0"}}]}' > "$listing/conflict.json"
"$TM_CORE" acquire-available "$listing/conflict.json" "$listing/registry.json" "$fresh" all text | grep -Fxq '2.1.10     2026-01-10                     pinned · tested on the project'\''s phone' || fail 'conflicting history demoted the pin'

# Installed releases: what the device runs, and the one real warning.
"$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$root" all text > "$listing/local.txt"
grep -Fxq '2.1.8      2026-01-08  kept for rollback' "$listing/local.txt" || fail 'release kept for rollback not marked'
grep -Fxq '2.1.7      -           active             no longer published' "$listing/local.txt" || fail 'active release not marked'
! grep -Fq 'signature check' "$listing/local.txt" || fail 'a release with no bypass receipt was flagged'
! grep -Fwq 'installed' "$listing/local.txt" || fail 'the old installed label is still shown'
printf '%s\n' '{"version":"2.1.8","compatibility_status":"unverified"}' > "$root/releases/$old/payload.json"
"$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$root" all text |
    grep -Fxq '2.1.8      2026-01-08  kept for rollback  installed without the signature check' || fail 'signature bypass not flagged'
printf '%s\n' '{"version":"2.1.8","compatibility_status":"signed"}' > "$root/releases/$old/payload.json"
"$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$root" all text |
    grep -Fxq '2.1.8      2026-01-08  kept for rollback' || fail 'signed installed release flagged'
printf '%s\n' '{"schema":1,"claude":{"version":"2.1.10","package":"@anthropic-ai/claude-code-linux-arm64-musl"},"pin_history":[{"version":"2.1.9","project_versions":{"first":"0.2.0","last":"0.2.0"}}]}' > "$listing/single.json"
"$TM_CORE" acquire-available "$listing/single.json" "$listing/registry.json" "$fresh" all text | grep -Fxq '2.1.9      2026-01-09                     stable, device-tested with Termux Muscle 0.2.0' || fail 'single-release history label'

# The health line: the active release against Anthropic's latest channel, and
# what verified it. A release ahead of the channel is up to date; a latest tag
# that is no exact version gives no status.
active_id=$("$TM_CORE" state "$root" current)
health() { "$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/health-registry.json" "$root" all text | head -n 1; }
for health_case in '2.1.11|Update available: 2.1.11. ' '2.1.7|Up to date. ' '2.1.6|Up to date. ' 'Bad|'; do
    sed "s/\"latest\":\"2.1.11\"/\"latest\":\"${health_case%%|*}\"/" "$listing/registry.json" > "$listing/health-registry.json"
    [[ $(health) == "${health_case#*|}Active: 2.1.7, verification unknown." ]] || fail "health line for latest ${health_case%%|*}"
done
sed 's/"latest":"2.1.11"/"latest":7/' "$listing/registry.json" > "$listing/health-registry.json"
[[ $(health) == 'Active: 2.1.7, verification unknown.' ]] || fail 'a non-string latest tag gave a status'
cp -- "$root/releases/$active_id/payload.json" "$listing/active-payload"
sed 's/"latest":"2.1.11"/"latest":"2.1.7"/' "$listing/registry.json" > "$listing/health-registry.json"
for policy_case in "signed|verified by Anthropic's signature" "pinned|verified by this project's device-tested pin" 'unverified|not verified (installed with --allow-unverified)'; do
    printf '{"version":"2.1.7","compatibility_status":"%s"}\n' "${policy_case%%|*}" > "$root/releases/$active_id/payload.json"
    [[ $(health) == "Up to date. Active: 2.1.7, ${policy_case#*|}." ]] || fail "health line for the ${policy_case%%|*} policy"
done
cp -- "$listing/active-payload" "$root/releases/$active_id/payload.json"

# Limits written out here: a listing limit up to 10000, tag names up to 32
# characters in JSON, and every note at once. The text view names only the
# latest and stable channels; next and other tags stay in JSON.
"$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$fresh" 10000 text > /dev/null
must_fail invalid_arguments "$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$fresh" 10001 text
tag32=abcdefghijklmnopqrstuvwxyz012345 tag33=abcdefghijklmnopqrstuvwxyz0123456
printf '%s\n' '{"schema":1,"claude":{"version":"2.1.10","package":"@anthropic-ai/claude-code-linux-arm64-musl"},"pin_history":[{"version":"2.1.8","project_versions":{"first":"0.1.0","last":"0.1.0"}}]}' > "$listing/notes.json"
printf '{"name":"@anthropic-ai/claude-code-linux-arm64-musl","dist-tags":{"t1":"2.1.8","t2":"2.1.8","next":"2.1.8","stable":"2.1.8","t5":"2.1.8","%s":"2.1.10","%s":"2.1.10","latest":"2.1.10"},"versions":{"2.1.8":{"deprecated":"x"},"2.1.10":{}},"time":{"2.1.8":"2026-01-08T00:00:00.000Z"}}\n' "$tag32" "$tag33" > "$listing/notes-registry.json"
printf '%s\n' '{"version":"2.1.8","compatibility_status":"unverified"}' > "$root/releases/$old/payload.json"
"$TM_CORE" acquire-available "$listing/notes.json" "$listing/notes-registry.json" "$root" all text > "$listing/notes.txt"
grep -Fxq '2.1.8      2026-01-08  kept for rollback  stable, device-tested with Termux Muscle 0.1.0, installed without the signature check, deprecated by Anthropic' "$listing/notes.txt" || fail 'combined notes'
grep -Fxq '2.1.10     -                              latest, pinned · tested on the project'\''s phone' "$listing/notes.txt" || fail 'channel and pin notes'
for hidden in t1 t5 next "$tag32" "$tag33"; do ! grep -Fwq -- "$hidden" "$listing/notes.txt" || fail "tag $hidden shown in the text listing"; done
grep -Fxq '2.1.7      -           active             no longer published' "$listing/notes.txt" || fail 'unpublished note'
"$TM_CORE" acquire-available "$listing/notes.json" "$listing/notes-registry.json" "$root" all json > "$listing/notes.json.out"
[[ $("$TM_CORE" json-get "$listing/notes.json.out" releases) == *'"tags":["'"$tag32"'","latest"]'*'"tags":["t1","t2","next","stable","t5"]'* ]] ||
    { cat -- "$listing/notes.json.out" >&2; fail 'the JSON listing lost a tag'; }
printf '%s\n' '{"version":"2.1.8","compatibility_status":"signed"}' > "$root/releases/$old/payload.json"

printf '%s\n' '{"name":"@evil/claude-code-linux-arm64-musl","versions":{}}' > "$listing/other.json"
must_fail invalid_metadata "$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/other.json" "$fresh" all text
must_fail invalid_arguments "$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$fresh" 0 text
must_fail invalid_arguments "$TM_CORE" acquire-available "$listing/compatibility.json" "$listing/registry.json" "$fresh" all yaml
pass 'available versions: health line, numeric order, device and device-tested labels, channels, signature-bypass warning, limits and safe tags'

# The listing downloads one registry document within 60 s and 16 MiB, the size
# MAX_REGISTRY_DOCUMENT lets tm-core read. The helper's JSON parser currently
# stops at TM_METADATA_MAX (1 MiB), so a 1 MiB document lists, while a 16 MiB
# one is downloaded and then refused as invalid JSON; one byte more than 16 MiB
# is refused by the download itself.
cp -- "$listing/registry.json" "$listing/registry.saved"
listing_run() {
    : > "$TM_TEST_CURL_LOG.args"
    TM_SOURCE=$listing TM_ROOT=$fresh TM_TEST_SOURCE=$listing tm_available_versions false false
}
pad_registry() {
    local missing=$(($1 - $(wc -c < "$listing/registry.json")))
    head -c "$missing" /dev/zero | tr '\0' ' ' >> "$listing/registry.json"
}
listing_run > "$listing/shell.txt"
cmp -- "$listing/all.txt" "$listing/shell.txt" || fail 'shell listing differs from the helper listing'
[[ $(<"$TM_TEST_CURL_LOG.args") == "-q --fail --silent --show-error --proto =https --connect-timeout 15 --max-time 60 --max-filesize 16777216 --output "*"/metadata.json --write-out %{http_code} -- https://registry.npmjs.org/@anthropic-ai%2fclaude-code-linux-arm64-musl" ]] ||
    { cat -- "$TM_TEST_CURL_LOG.args" >&2; fail 'registry listing transfer arguments changed'; }
pad_registry 1048576
listing_run > "$listing/padded.txt" || fail 'a 1 MiB registry document was refused'
cmp -- "$listing/all.txt" "$listing/padded.txt" || fail 'padded registry listing changed'
pad_registry 16777216
must_fail invalid_json listing_run
printf ' ' >> "$listing/registry.json"
must_fail registry_unavailable listing_run
mv -f -- "$listing/registry.saved" "$listing/registry.json"
pass 'registry listing: 60 s and a 16 MiB download cap; the helper parses up to 1 MiB'
printf 'Acquisition regression groups passed: %s\n' "$test_count"
