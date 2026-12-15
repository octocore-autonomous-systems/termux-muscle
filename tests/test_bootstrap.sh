#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
project=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/muscle-bootstrap-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
bash_path=$(command -v bash)
sh_path=$(command -v sh)
mkdir -p "$work/bin" "$work/remote" "$work/tmp space" "$work/com.termux/files/usr/etc/tls" "$work/com.termux/files/usr/bin"
ln -s "$bash_path" "$work/com.termux/files/usr/bin/bash"
printf 'test cert\n' > "$work/com.termux/files/usr/etc/tls/cert.pem"
export MOCK_WORK="$work"
export MOCK_CMP MOCK_STAT
MOCK_CMP=$(command -v cmp)
MOCK_STAT=$(command -v stat)
mock_bin="$work/bin"
for tool in bash grep awk mktemp rm sha256sum cmp cat mkdir cp chmod gzip tar sleep; do
    ln -s "$(command -v "$tool")" "$mock_bin/$tool"
done
# timeout(1) records its arguments, then runs the real one.
{
    printf '#!%s\n' "$bash_path"
    # shellcheck disable=SC2016 # expanded by the wrapper, not here
    printf '%s\n' 'printf "%s\n" "$*" >> "$MOCK_WORK/timeout.log"'
    printf 'exec %q "$@"\n' "$(command -v timeout)"
} > "$mock_bin/timeout"
chmod +x "$mock_bin/timeout"
printf '#!%s\n' "$bash_path" > "$work/mock"
cat >> "$work/mock" <<'MOCK'
set -eu
# A tool the installer must not run exits unexpected_tool. A failing make
# target exits make_failed (any nonzero status means a failed build), and
# curl's own 22 and 63 are what the installer must handle.
unexpected_tool=99 make_failed=47
case "${0##*/}" in
    uname) if [[ "$1" == -m ]]; then printf '%s\n' "${MOCK_ARCH:-aarch64}"; else printf '%s\n' "${MOCK_OS:-Linux}"; fi;;
    getprop) printf '%s\n' "${MOCK_SDK-36}";;
    pkg-config)
        if [[ "${MOCK_MISSING_LIBS:-0}" == 1 && ! -f "$MOCK_WORK/pkg.log" ]]; then exit 1; fi;;
    curl)
        output=; maximum=; url=${!#}; printf '%s\n' "$url" >> "$MOCK_WORK/curl.log"
        printf '%s\n' "$*" >> "$MOCK_WORK/curl-args.log"
        while (($#)); do
            case $1 in --output) output=$2; shift 2;; --max-filesize) maximum=$2; shift 2;; *) shift;; esac
        done
        [[ "${MOCK_DOWNLOAD_FAIL:-0}" == 0 ]] || exit 22
        if [[ "${MOCK_WAIT:-0}" == 1 ]]; then touch_marker="$MOCK_WORK/curl.running"; printf 'running\n' > "$touch_marker"; sleep 30; fi
        # Like curl, refuse a body larger than --max-filesize (exit 63).
        if [[ -n $maximum ]] && (($("$MOCK_STAT" -c %s -- "$MOCK_WORK/remote/${url##*/}") > maximum)); then exit 63; fi
        cp -- "$MOCK_WORK/remote/${url##*/}" "$output";;
    pkg)
        printf '%s\n' "$*" > "$MOCK_WORK/pkg.log"
        [[ "${MOCK_PKG_FAIL:-0}" == 0 ]] || exit 1
        if [[ ${MOCK_MISSING_CMP:-0} == 1 ]]; then cp "$MOCK_CMP" "$MOCK_WORK/bin/cmp"; fi
        if [[ ${MOCK_MISSING_MAN:-0} == 1 ]]; then cp "$MOCK_WORK/mock" "$MOCK_WORK/bin/man"; fi;;
    make)
        source=$2; target=${!#}; printf '%s\n' "$target" >> "$MOCK_WORK/make.log"
        if [[ -n "${MOCK_MAKE_SLEEP:-}" && "$target" == all ]]; then sleep "$MOCK_MAKE_SLEEP"; fi
        [[ "${MOCK_MAKE_FAIL:-}" != "$target" ]] || exit "$make_failed"
        mkdir -p "$source/build"
        printf '#!/bin/sh\nexit 0\n' > "$source/build/tm-core"
        chmod +x "$source/build/tm-core";;
    proot|patchelf|rg|gpgv|cc|man) :;;
    *) exit "$unexpected_tool";;
esac
MOCK
chmod +x "$work/mock"
for tool in uname getprop pkg-config curl pkg make proot patchelf rg gpgv cc man; do ln -s "$work/mock" "$mock_bin/$tool"; done
# The mock's contract, written out here.
ln -s "$work/mock" "$work/unexpected-tool"
status=0; "$work/unexpected-tool" > /dev/null 2>&1 || status=$?
[[ $status == 99 ]] || { printf "FAIL bootstrap: unexpected tool exited %s\n" "$status" >&2; exit 1; }
rm -- "$work/unexpected-tool"
status=0; mkdir -p "$work/make-probe"; MOCK_WORK=$work MOCK_MAKE_FAIL=all "$mock_bin/make" -C "$work/make-probe" all > /dev/null 2>&1 || status=$?
[[ $status == 47 ]] || { printf "FAIL bootstrap: failing make target exited %s\n" "$status" >&2; exit 1; }
rm -rf -- "$work/make-probe" "$work/make.log"
fixture="$work/fixture/termux-muscle-0.1.0"
mkdir -p "$fixture/bin" "$fixture/src"
mkdir -p "$fixture/.githooks"
printf 'BasedOnStyle: LLVM\n' > "$fixture/.clang-format"
# The installer never runs a repository hook; this one would fail if it did.
printf '#!/bin/sh\nexit 99\n' > "$fixture/.githooks/pre-commit"
printf '0.1.0\n' > "$fixture/VERSION"
printf 'all:\n\t@true\ncheck:\n\t@true\n' > "$fixture/Makefile"
printf '/* fixture */\n' > "$fixture/src/main.c"
cat > "$fixture/bin/termux-muscle" <<'CLI'
#!/usr/bin/env bash
printf '%s\0' "$@" > "$MOCK_WORK/cli.args"
exit "${MOCK_CLI_STATUS:-0}"
CLI
chmod +x "$fixture/bin/termux-muscle"
asset=termux-muscle-0.1.0.tar.gz
archive() {
    tar --format=ustar -C "$work/fixture" -czf "$work/remote/$asset" termux-muscle-0.1.0
    (cd "$work/remote" && sha256sum "$asset" > SHA256SUMS)
}
archive
reset_logs() { rm -f "$work/cli.args" "$work/make.log" "$work/curl.log" "$work/curl-args.log" "$work/timeout.log" "$work/pkg.log"; }
run_install() {
    set +e
    env PATH="$mock_bin" PREFIX="$work/com.termux/files/usr" TMPDIR="$work/tmp space" PROOT_TMP_DIR= \
        "$sh_path" "$project/install.sh" --version 0.1.0 "$@" > "$work/output" 2> "$work/error"
    status=$?
    set -e
}
fail() { cat "$work/error" >&2; printf 'FAIL bootstrap: %s\n' "$*" >&2; exit 1; }
clean() { local paths=("$work/tmp space"/*); [[ ! -e "${paths[0]}" ]] || fail 'download scratch was not cleaned'; }
count=0
passed() { ((count += 1)); reset_logs; }

root_arg="$work/root ' \$(unexecuted)"
run_install --root "$root_arg" --prefix "$work/com.termux/files/usr" --no-install --no-link
[[ $status == 0 ]] || fail 'valid source install failed'
mapfile -d '' -t arguments < "$work/cli.args"
[[ ${arguments[0]} == bootstrap && ${arguments[1]} == --source-dir && ${arguments[3]} == --build-dir ]] || fail 'wrong bootstrap interface'
[[ ${arguments[5]} == --root && ${arguments[6]} == "$root_arg" && ${arguments[9]} == --no-install && ${arguments[10]} == --no-link ]] || fail 'literal arguments not preserved'
[[ $(cat "$work/make.log") == $'all\ncheck' && ! -e "$work/pkg.log" ]] || fail 'build/check order or prerequisite handling incorrect'
clean; passed

run_install
[[ $status == 0 ]] || fail 'default installation failed'
mapfile -d '' -t arguments < "$work/cli.args"
[[ ${#arguments[@]} == 5 ]] || fail 'default installation unexpectedly opted out of linking'
# Transfer and build limits, written out so that a changed installer value
# fails here: 15 s to connect, 180 s per attempt, 2 retries within 240 s, a
# 64 KiB checksum manifest and a 16 MiB source archive; 60 s for each archive
# pass and 600 s for each build step, then SIGKILL after 5 s.
transfer='--connect-timeout 15 --max-time 180 --retry 2 --retry-max-time 240 --max-filesize'
mapfile -t requests < "$work/curl-args.log"
[[ ${#requests[@]} == 2 &&
   ${requests[0]} == "-q "*" $transfer 65536 --output $work/tmp space/"*"/SHA256SUMS https://github.com/octocore-autonomous-systems/termux-muscle/releases/download/v0.1.0/SHA256SUMS" &&
   ${requests[1]} == "-q "*" $transfer 16777216 --output $work/tmp space/"*"/$asset https://github.com/octocore-autonomous-systems/termux-muscle/releases/download/v0.1.0/$asset" ]] ||
    { printf '%s\n' "${requests[@]}" >&2; fail 'installer download arguments changed'; }
sed -E -e 's/^(--kill-after=[0-9]+ [0-9]+ tar --[a-z]+) .*/\1/' \
    -e 's/^(--kill-after=[0-9]+ [0-9]+ make) -C .*\/termux-muscle-0\.1\.0 ([a-z]+)$/\1 \2/' "$work/timeout.log" > "$work/limits"
printf '%s\n' '--kill-after=5 60 tar --list' '--kill-after=5 60 tar --list' '--kill-after=5 60 tar --extract' \
    '--kill-after=5 600 make all' '--kill-after=5 600 make check' | cmp -s - "$work/limits" ||
    { cat "$work/timeout.log" >&2; fail 'archive or build time limits changed'; }
clean; passed

# Each byte cap admits exactly its size and refuses one byte more.
pad_to() {
    local missing=$(($2 - $(stat -c %s -- "$1")))
    head -c "$missing" /dev/zero | tr '\0' '#' >> "$1"
}
printf '\n' >> "$work/remote/SHA256SUMS"
pad_to "$work/remote/SHA256SUMS" 65536
run_install
[[ $status == 0 ]] || fail 'a 64 KiB checksum manifest was refused'
clean; reset_logs
printf '#' >> "$work/remote/SHA256SUMS"
run_install
[[ $status != 0 && ! -e "$work/make.log" ]] || fail 'a checksum manifest over 64 KiB was accepted'
grep -q 'download failed' "$work/error" || fail 'oversized checksum manifest diagnostic'
clean; passed; archive
mv "$work/remote/$asset" "$work/remote/$asset.saved"
for size in 16777216 16777217; do
    truncate -s "$size" "$work/remote/$asset"
    (cd "$work/remote" && sha256sum "$asset" > SHA256SUMS)
    run_install
    [[ $status != 0 && ! -e "$work/make.log" ]] || fail "a $size-byte junk archive was built"
    if ((size == 16777216)); then
        grep -q 'cannot list source archive' "$work/error" || fail 'a 16 MiB source archive was not downloaded'
    else
        grep -q 'download failed' "$work/error" || fail 'a source archive over 16 MiB was downloaded'
    fi
    rm -f -- "$work/remote/$asset"; clean; reset_logs
done
mv "$work/remote/$asset.saved" "$work/remote/$asset"; archive; passed
# Unpacked file bytes: pad the fixture to exactly 64 MiB, then one byte more.
unpacked=$(tar -tvzf "$work/remote/$asset" | awk '{ total += $3 } END { print total + 0 }')
truncate -s "$((67108864 - unpacked))" "$fixture/src/padding.c"
archive; run_install
[[ $status == 0 ]] || fail 'source of exactly 64 MiB was refused'
clean; reset_logs
truncate -s "$((67108864 - unpacked + 1))" "$fixture/src/padding.c"
archive; run_install
[[ $status != 0 && ! -e "$work/make.log" ]] || fail 'source over 64 MiB was built'
grep -q 'excessive size' "$work/error" || fail 'oversized source diagnostic'
rm "$fixture/src/padding.c"; archive; clean; passed

rm "$mock_bin/man"
export MOCK_MISSING_MAN=1
run_install
[[ $status == 0 ]] || fail 'missing man viewer was not provisioned'
grep -q mandoc "$work/pkg.log" || fail 'missing man did not request the real Termux mandoc package'
unset MOCK_MISSING_MAN
clean; passed

printf 'unexpected hook\n' > "$fixture/.githooks/post-install"
archive; run_install
[[ $status != 0 && ! -e "$work/make.log" ]] || fail 'unexpected hook archive path accepted'
rm "$fixture/.githooks/post-install"; clean; passed; archive

rm "$mock_bin/cmp"
export MOCK_MISSING_CMP=1
run_install
[[ $status == 0 ]] || fail 'missing cmp was not provisioned'
grep -q diffutils "$work/pkg.log" || fail 'missing cmp did not request diffutils'
unset MOCK_MISSING_CMP
clean; passed

printf '%064d  %s\n' 0 "$asset" > "$work/remote/SHA256SUMS"
run_install
[[ $status != 0 && ! -e "$work/make.log" && ! -e "$work/cli.args" ]] || fail 'bad digest reached build/execution'
grep -q 'checksum verification failed' "$work/error" || fail 'missing integrity diagnostic'
clean; passed; archive

cat "$work/remote/SHA256SUMS" >> "$work/remote/duplicate"
cat "$work/remote/SHA256SUMS" "$work/remote/duplicate" > "$work/remote/SHA256SUMS.new"
mv "$work/remote/SHA256SUMS.new" "$work/remote/SHA256SUMS"
run_install
[[ $status != 0 && ! -e "$work/make.log" ]] || fail 'duplicate checksum accepted'
clean; passed; archive

export MOCK_DOWNLOAD_FAIL=1
run_install
[[ $status != 0 && ! -e "$work/make.log" ]] || fail 'download failure built source'
# curl retries by itself; the installer does not repeat a failed download.
[[ $(wc -l < "$work/curl-args.log") == 1 ]] || fail 'a failed download was repeated by the installer'
unset MOCK_DOWNLOAD_FAIL
clean; run_install
[[ $status == 0 ]] || fail 'retry after download failure failed'
clean; passed

for architecture in x86_64 armv7l; do
    export MOCK_ARCH=$architecture
    run_install
    [[ $status != 0 && ! -e "$work/curl.log" && ! -e "$work/pkg.log" ]] || fail 'unsupported ABI reached mutations'
done
unset MOCK_ARCH; passed

export MOCK_MISSING_LIBS=1
run_install
[[ $status == 0 ]] || fail 'missing C libraries were not provisioned'
grep -q 'json-c libarchive openssl' "$work/pkg.log" || fail 'wrong C prerequisites'
passed
export MOCK_PKG_FAIL=1
run_install
[[ $status != 0 && ! -e "$work/curl.log" ]] || fail 'pkg failure reached network'
unset MOCK_PKG_FAIL MOCK_MISSING_LIBS; passed

for target in all check; do
    export MOCK_MAKE_FAIL=$target
    run_install
    [[ $status != 0 && ! -e "$work/cli.args" ]] || fail "$target failure reached publication"
    clean; passed
done
unset MOCK_MAKE_FAIL

ln -s /etc/passwd "$fixture/src/escape"
archive; run_install
[[ $status != 0 && ! -e "$work/make.log" ]] || fail 'archive symlink accepted'
rm "$fixture/src/escape"; clean; passed; archive

# Android may prohibit hardlink(2). Construct a genuine ustar hardlink header
# without requiring a hardlink-capable filesystem.
tar --format=ustar -C "$work/fixture" -cf "$work/hardlink.tar" termux-muscle-0.1.0/src/main.c
head -c 512 "$work/hardlink.tar" > "$work/header"
printf '00000000000\0' | dd of="$work/header" bs=1 seek=124 conv=notrunc status=none
printf '1' | dd of="$work/header" bs=1 seek=156 conv=notrunc status=none
printf 'termux-muscle-0.1.0/src/target.c\0' | dd of="$work/header" bs=1 seek=157 conv=notrunc status=none
printf '        ' | dd of="$work/header" bs=1 seek=148 conv=notrunc status=none
checksum=$(od -An -tu1 "$work/header" | awk '{for(i=1;i<=NF;i++)n+=$i} END{print n}')
printf '%06o\0 ' "$checksum" | dd of="$work/header" bs=1 seek=148 conv=notrunc status=none
cat "$work/header" > "$work/hardlink.tar"
dd if=/dev/zero bs=512 count=2 status=none >> "$work/hardlink.tar"
gzip -n -c "$work/hardlink.tar" > "$work/remote/$asset"
(cd "$work/remote" && sha256sum "$asset" > SHA256SUMS)
run_install
[[ $status != 0 && ! -e "$work/make.log" ]] || fail 'archive hardlink accepted'
grep -q 'links, special entries' "$work/error" || fail 'hardlink fixture was not checked as a link'
clean; passed; archive

tar --format=ustar --transform='s|termux-muscle-0.1.0/src/main.c|termux-muscle-0.1.0/../escape|' -C "$work/fixture" -czf "$work/remote/$asset" termux-muscle-0.1.0
(cd "$work/remote" && sha256sum "$asset" > SHA256SUMS)
run_install
[[ $status != 0 && ! -e "$work/make.log" ]] || fail 'archive traversal accepted'
clean; passed; archive

printf 'bad\n' > "$fixture/src/line"$'\n'"break.c"
archive; run_install
[[ $status != 0 && ! -e "$work/make.log" ]] || fail 'control-character archive name accepted'
rm "$fixture/src/line"$'\n'"break.c"; clean; passed; archive

export MOCK_CLI_STATUS=47
run_install
[[ $status == 47 ]] || fail 'CLI status was not preserved'
unset MOCK_CLI_STATUS; clean; passed

export MOCK_WAIT=1
set +e
env PATH="$mock_bin" PREFIX="$work/com.termux/files/usr" TMPDIR="$work/tmp space" PROOT_TMP_DIR= \
    timeout --signal=TERM --kill-after=2 2 "$sh_path" "$project/install.sh" --version 0.1.0 > "$work/output" 2> "$work/error"
status=$?
set -e
unset MOCK_WAIT
[[ $status != 0 && ! -e "$work/cli.args" ]] || fail 'interrupted download reached publication'
clean; run_install
[[ $status == 0 ]] || fail 'retry after interruption failed'
clean; passed
# A quiet self-update on a terminal shows a build spinner with elapsed
# seconds, erases it at the next stage or on failure, and leaves nothing
# running afterwards.
mkdir -p "$work/progress-bin"
for tool in wc date; do ln -s "$(command -v "$tool")" "$work/progress-bin/$tool"; done
progress_install() {
    : > "$work/events"
    : > "$work/transcript"
    set +e
    env PATH="$mock_bin:$work/progress-bin" PREFIX="$work/com.termux/files/usr" TMPDIR="$work/tmp space" PROOT_TMP_DIR= \
        TM_SELF_UPDATE_PROGRESS_MODE=concise TM_SELF_UPDATE_PROGRESS_LIVE=1 TM_SELF_UPDATE_EVENTS="$work/events" \
        TM_SELF_UPDATE_TRANSCRIPT_FILE="$work/transcript" MOCK_MAKE_SLEEP=1.2 \
        "$sh_path" "$project/install.sh" --version 0.1.0 --no-install --no-link \
        > "$work/output" 2> "$work/error" 3> "$work/progress"
    status=$?
    set -e
}
progress_settled() {
    local size
    size=$(stat -c %s -- "$work/progress")
    sleep 1.2
    [[ $(stat -c %s -- "$work/progress") == "$size" ]] || fail "build spinner kept writing after $1"
}
progress_install
[[ $status == 0 ]] || fail 'live-progress installation failed'
grep -aq $'\r''Building Termux Muscle locally\.\.\. [|/\\-] [01]s'$'\033''\[K' "$work/progress" ||
    fail "build spinner lacked a frame or elapsed seconds: $(od -c "$work/progress" | head -5)"
visible=$(sed 's/.*\r//' "$work/progress" | sed $'s/\033\\[K//g')
[[ $visible == $'Verifying source archive...\nBuilding Termux Muscle locally...\nRunning test programs: Installing verified manager...' ]] ||
    fail "build spinner was not erased at the next stage: $visible"
progress_settled success
clean; passed

export MOCK_MAKE_FAIL=all
progress_install
unset MOCK_MAKE_FAIL
[[ $status != 0 ]] || fail 'failed live-progress build succeeded'
[[ $(tail -c 40 "$work/progress"; printf x) == *$'\r''Building Termux Muscle locally...'$'\033''[K'$'\n'x ]] ||
    fail 'failed build left its spinner on the terminal'
progress_settled failure
clean; passed

progress_install
[[ $status == 0 ]] || fail 'live-progress retry failed'
: > "$work/progress"
set +e
env PATH="$mock_bin:$work/progress-bin" PREFIX="$work/com.termux/files/usr" TMPDIR="$work/tmp space" PROOT_TMP_DIR= \
    TM_SELF_UPDATE_PROGRESS_MODE=concise TM_SELF_UPDATE_EVENTS="$work/events" \
    TM_SELF_UPDATE_TRANSCRIPT_FILE="$work/transcript" MOCK_MAKE_SLEEP=0.6 \
    "$sh_path" "$project/install.sh" --version 0.1.0 --no-install --no-link \
    > "$work/output" 2> "$work/error" 3> "$work/progress"
status=$?
set -e
[[ $status == 0 && $(< "$work/progress") == $'Verifying source archive...\nBuilding Termux Muscle locally...\nRunning test programs: Installing verified manager...' ]] ||
    fail "non-terminal progress changed: $(od -c "$work/progress" | head -5)"
clean; passed
printf 'PASS: %s bootstrap regressions (shell only)\n' "$count"
