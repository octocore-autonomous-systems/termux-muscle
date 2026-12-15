#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
umask 077
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tm-publication-test.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
fixture=$scratch/source
mkdir -p "$fixture/scripts" "$fixture/docs/releases" "$scratch/bin" "$scratch/trace" "$scratch/tmp"
cp "$repo/scripts/publish_release.sh" "$fixture/scripts/publish_release.sh"
cp "$repo/docs/releases/0.1.0.md" "$fixture/docs/releases/0.1.0.md"
printf '0.1.0\n' > "$fixture/VERSION"
export TM_PUBLICATION_TRACE=$scratch/trace TM_PUBLICATION_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
# The mocks' statuses: 89, 91, 93 and 95 mean publish_release.sh made a
# request it never should; 90, 92 and 94 simulate a failed build, a failed API
# call and an existing release, which it must report.
cat > "$fixture/scripts/build_release.sh" <<'SH'
set -euo pipefail
bad_arguments=89 simulated_build_failure=90
[[ $1 == --output && $3 == --release && $# == 3 ]] || exit "$bad_arguments"
[[ ${TM_PUBLICATION_CASE:-} != build_failure ]] || exit "$simulated_build_failure"
mkdir -p -- "$2"
printf 'built\n' > "$TM_PUBLICATION_TRACE/built"
printf 'source-only fixture\n' > "$2/termux-muscle-0.1.0.tar.gz"
printf '# source installer\n' > "$2/install.sh"
printf '{}\n' > "$2/compatibility.json"
printf 'Generated strict metadata fixture\n' > "$2/RELEASE_NOTES.md"
(cd -- "$2" && sha256sum termux-muscle-0.1.0.tar.gz install.sh compatibility.json RELEASE_NOTES.md > SHA256SUMS)
if [[ ${TM_PUBLICATION_CASE:-} == corrupt_assets ]]; then printf corrupt >> "$2/install.sh"; fi
SH
printf '#!%s\n' "$(command -v bash)" > "$scratch/bin/git"
cat >> "$scratch/bin/git" <<'SH'
set -euo pipefail
unexpected_request=91
other=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
case $1 in
    rev-parse)
        if [[ ${TM_PUBLICATION_CASE:-} == wrong_local_tag && $2 != HEAD ]]; then printf '%s\n' "$other";
        else printf '%s\n' "$TM_PUBLICATION_SHA"; fi ;;
    status)
        if [[ ${TM_PUBLICATION_CASE:-} == dirty || ( ${TM_PUBLICATION_CASE:-} == changed_during_build && -e $TM_PUBLICATION_TRACE/built ) ]]; then printf ' M VERSION\n'; fi ;;
    ls-remote)
        printf 'read\n' >> "$TM_PUBLICATION_TRACE/remote"
        sha=$TM_PUBLICATION_SHA
        if [[ ${TM_PUBLICATION_CASE:-} == wrong_remote || ( ${TM_PUBLICATION_CASE:-} == moved_remote && $(wc -l < "$TM_PUBLICATION_TRACE/remote") == 2 ) ]]; then sha=$other; fi
        if [[ ${TM_PUBLICATION_CASE:-} == lightweight ]]; then printf '%s\trefs/tags/v0.1.0\n' "$sha";
        else printf '%s\trefs/tags/v0.1.0\n%s\trefs/tags/v0.1.0^{}\n' "$other" "$sha"; fi ;;
    *) printf 'Unexpected fake git request\n' >&2; exit "$unexpected_request" ;;
esac
SH
printf '#!%s\n' "$(command -v bash)" > "$scratch/bin/gh"
cat >> "$scratch/bin/gh" <<'SH'
set -euo pipefail
simulated_api_failure=92 unexpected_endpoint=93 simulated_existing_release=94 unexpected_request=95
other=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
if [[ $1 == api ]]; then
    [[ ${TM_PUBLICATION_CASE:-} != api_failure ]] || exit "$simulated_api_failure"
    endpoint=''
    for argument; do [[ $argument != repos/* ]] || endpoint=$argument; done
    [[ $endpoint == repos/octocore-autonomous-systems/termux-muscle/actions/runs/123/attempts/1* ]] || exit "$unexpected_endpoint"
    if [[ $endpoint == */jobs\?* ]]; then
        [[ ${TM_PUBLICATION_CASE:-} != missing_both ]] || exit 0
        for compiler in gcc clang; do
            [[ ${TM_PUBLICATION_CASE:-} != missing_$compiler ]] || continue
            status=completed conclusion=success sha=$TM_PUBLICATION_SHA
            [[ ${TM_PUBLICATION_CASE:-} != failed_$compiler ]] || conclusion=failure
            [[ ${TM_PUBLICATION_CASE:-} != skipped_$compiler ]] || conclusion=skipped
            [[ ${TM_PUBLICATION_CASE:-} != pending_$compiler ]] || { status=in_progress; conclusion=null; }
            [[ ${TM_PUBLICATION_CASE:-} != wrong_job_sha ]] || sha=$other
            printf 'Linux / %s\t%s\t%s\t%s\n' "$compiler" "$status" "$conclusion" "$sha"
        done
        if [[ ${TM_PUBLICATION_CASE:-} == duplicate_gcc ]]; then printf 'Linux / gcc\tcompleted\tsuccess\t%s\n' "$TM_PUBLICATION_SHA"; fi
    else
        sha=$TM_PUBLICATION_SHA event=push path=.github/workflows/ci.yml attempt=1
        [[ ${TM_PUBLICATION_CASE:-} != wrong_run_sha ]] || sha=$other
        [[ ${TM_PUBLICATION_CASE:-} != wrong_run_event ]] || event=pull_request
        [[ ${TM_PUBLICATION_CASE:-} != wrong_workflow ]] || path=.github/workflows/other.yml
        [[ ${TM_PUBLICATION_CASE:-} != wrong_attempt ]] || attempt=2
        printf '%s\t%s\t%s\t%s\n' "$sha" "$event" "$path" "$attempt"
    fi
elif [[ $1 == release && $2 == create ]]; then
    printf '%s\0' "$@" > "$TM_PUBLICATION_TRACE/create.args"
    [[ ${TM_PUBLICATION_CASE:-} != existing_release ]] || exit "$simulated_existing_release"
    while (($#)); do
        if [[ $1 == --notes-file ]]; then cp -- "$2" "$TM_PUBLICATION_TRACE/public-notes.md"; shift 2; else shift; fi
    done
    printf 'mock publication only\n'
else
    printf 'Unexpected fake gh request\n' >&2; exit "$unexpected_request"
fi
SH
chmod 700 "$scratch/bin/git" "$scratch/bin/gh"
# The mocks' contract, written out here.
mock_status() { local status=0; "$@" > /dev/null 2>&1 || status=$?; printf '%s' "$status"; }
[[ $(mock_status bash "$fixture/scripts/build_release.sh" --output x --draft) == 89 ]] || { printf 'build mock usage\n' >&2; exit 1; }
[[ $(mock_status env TM_PUBLICATION_CASE=build_failure bash "$fixture/scripts/build_release.sh" --output x --release) == 90 ]] ||
    { printf 'build mock failure\n' >&2; exit 1; }
[[ $(mock_status "$scratch/bin/git" fetch) == 91 ]] || { printf 'git mock request\n' >&2; exit 1; }
[[ $(mock_status env TM_PUBLICATION_CASE=api_failure "$scratch/bin/gh" api x) == 92 ]] || { printf 'gh mock API failure\n' >&2; exit 1; }
[[ $(mock_status "$scratch/bin/gh" api repos/elsewhere) == 93 ]] || { printf 'gh mock endpoint\n' >&2; exit 1; }
[[ $(mock_status env TM_PUBLICATION_CASE=existing_release "$scratch/bin/gh" release create v0.1.0) == 94 ]] ||
    { printf 'gh mock existing release\n' >&2; exit 1; }
[[ $(mock_status "$scratch/bin/gh" pr list) == 95 ]] || { printf 'gh mock request\n' >&2; exit 1; }
rm -f -- "$scratch/trace/create.args"
count=0
pass() { printf 'PASS publication gate: %s\n' "$1"; count=$((count + 1)); }
fail() { cat "$scratch/error" >&2; printf 'FAIL publication gate: %s\n' "$1" >&2; exit 1; }
invoke() {
    env PATH="$scratch/bin:$PATH" RUNNER_TEMP="$scratch/tmp" \
        GITHUB_ACTIONS=true GITHUB_EVENT_NAME=push GITHUB_REF_TYPE=tag \
        GITHUB_REPOSITORY=octocore-autonomous-systems/termux-muscle GITHUB_SERVER_URL=https://github.com \
        GITHUB_REF_NAME=v0.1.0 GITHUB_REF=refs/tags/v0.1.0 GITHUB_SHA="$TM_PUBLICATION_SHA" \
        GITHUB_RUN_ID=123 GITHUB_RUN_ATTEMPT=1 TM_CHECKS_RESULT=success "$@" \
        bash "$fixture/scripts/publish_release.sh" > "$scratch/output" 2> "$scratch/error"
}
reset_trace() { rm -f "$scratch/trace/"*; }
rejects() {
    local label=$1; shift
    reset_trace
    if invoke "$@"; then fail "accepted $label"; fi
    [[ ! -e $scratch/trace/create.args ]] || fail "publication reached for $label"
    case $label in
        moved_remote|changed_during_build|corrupt_assets) ;;
        *) [[ ! -e $scratch/trace/built ]] || fail "build reached for $label" ;;
    esac
    pass "$label is rejected before publication"
}

for state in failure cancelled skipped pending ''; do rejects "matrix $state" "TM_CHECKS_RESULT=$state"; done
for event in pull_request workflow_dispatch; do rejects "$event context" "GITHUB_EVENT_NAME=$event"; done
rejects 'foreign repository' GITHUB_REPOSITORY=another/repository
rejects 'branch ref' GITHUB_REF_TYPE=branch GITHUB_REF=refs/heads/main
rejects 'tag and version mismatch' GITHUB_REF_NAME=v9.0.0 GITHUB_REF=refs/tags/v9.0.0
rejects 'wrong checkout commit' GITHUB_SHA=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
for scenario in wrong_local_tag dirty api_failure wrong_run_sha wrong_run_event wrong_workflow wrong_attempt missing_both \
    missing_gcc missing_clang failed_gcc failed_clang skipped_gcc skipped_clang pending_gcc pending_clang wrong_job_sha duplicate_gcc \
    wrong_remote moved_remote changed_during_build build_failure corrupt_assets; do
    rejects "$scenario" "TM_PUBLICATION_CASE=$scenario"
done

reset_trace
invoke || fail 'valid matrix and annotated tag were rejected'
mapfile -d '' -t args < "$scratch/trace/create.args"
[[ ${args[0]} == release && ${args[1]} == create && ${args[2]} == v0.1.0 ]] || fail 'wrong release operation'
[[ " ${args[*]} " == *' --verify-tag '* && " ${args[*]} " == *" --target $TM_PUBLICATION_SHA "* &&
   " ${args[*]} " != *' --clobber '* ]] || fail 'missing immutable tag binding'
[[ $(wc -l < "$scratch/trace/remote") == 2 ]] || fail 'tag not checked before and after build'
grep -Fq 'Fable 5.1 answered a direct launcher check' "$scratch/trace/public-notes.md" || fail 'Fable limitation missing'
grep -Fq 'upstream fallback/refusal' "$scratch/trace/public-notes.md" || fail 'Fable automated failure missing'
grep -Fq 'Default cross-session messaging was disabled' "$scratch/trace/public-notes.md" || fail 'messaging limitation missing'
grep -Fq 'actual MCP tool invocation are untested' "$scratch/trace/public-notes.md" || fail 'untested workflow limitation missing'
grep -Fq 'Generated strict metadata fixture' "$scratch/trace/public-notes.md" || fail 'strict generated metadata missing'
shopt -s nullglob dotglob
temporary=("$scratch/tmp/"*)
[[ ${#temporary[@]} == 0 ]] || fail 'publication scratch not cleaned'
pass 'exact successful compiler jobs and annotated tag reach only immutable mocked publication with qualified notes'
reset_trace
invoke TM_PUBLICATION_CASE=lightweight || fail 'matching lightweight tag was rejected'
pass 'matching lightweight tag retains exact commit checks'
reset_trace
if invoke TM_PUBLICATION_CASE=existing_release; then fail 'existing release failure was ignored'; fi
[[ -e $scratch/trace/create.args ]] || fail 'existing-release fixture did not run'
pass 'an existing release fails without any update or clobber fallback'

# Configuration checks cover the security boundary that cannot be executed by
# local Bash: GitHub must wait for the whole matrix before granting publication.
awk '/^  publish:/{copy=1}copy' "$repo/.github/workflows/ci.yml" > "$scratch/publisher.yml"
grep -Eq '^    needs: checks$' "$scratch/publisher.yml" || fail 'publisher lacks whole-matrix dependency'
grep -Fq "success() && needs.checks.result == 'success'" "$scratch/publisher.yml" || fail 'publisher lacks explicit success condition'
grep -Fq "github.event_name == 'push' && github.ref_type == 'tag'" "$scratch/publisher.yml" || fail 'publisher lacks tag-push restriction'
grep -Fq 'run: bash scripts/publish_release.sh' "$scratch/publisher.yml" || fail 'workflow bypasses tested publication guard'
[[ $(grep -c 'contents: write' "$repo/.github/workflows/ci.yml") == 1 ]] || fail 'write permission is not publisher-scoped'
grep -Fq 'compiler: [gcc, clang]' "$repo/.github/workflows/ci.yml" || fail 'required compiler matrix changed'
grep -Eq 'run: make -j2 CFLAGS=.*-Werror' "$repo/.github/workflows/ci.yml" || fail 'production compiler warnings are not enforced'
if grep -Eq 'continue-on-error:[[:space:]]*true' "$repo/.github/workflows/ci.yml"; then fail 'CI is allowed to hide failures'; fi
pass 'workflow waits for both compilers and confines write permission to guarded tag publication'
# scripts/release_live_upgrade.sh against a stand-in manager. The first
# self-update may install (0) or find the release current (2); the second must
# report already_current with 2. target_older (3) and failures (1) stop it. The
# statuses are written out so that a changed production value fails here.
live=$scratch/live
mkdir -p "$live/bin" "$live/data/termux-muscle/tools/current"
printf '{"claude": {"backend": "musl-native"}}\n' > "$live/data/termux-muscle/tools/current/compatibility.json"
printf '#!%s\n' "$(command -v bash)" > "$live/bin/termux-muscle"
cat >> "$live/bin/termux-muscle" <<'SH'
set -euo pipefail
case $1 in
    self-update)
        calls=$(($(cat "$TM_LIVE/calls" 2>/dev/null || printf 0) + 1))
        printf '%s\n' "$calls" > "$TM_LIVE/calls"
        read -r -a statuses <<< "$TM_LIVE_STATUSES"
        status=${statuses[calls - 1]}
        case $status in
            2) [[ ${TM_LIVE_QUIET:-} == "$calls" ]] ||
                   printf 'termux-muscle: already_current: Termux Muscle 0.1.0 is already installed. No update performed.\n' >&2 ;;
            3) printf 'termux-muscle: target_older: 0.2.0 is installed; 0.1.0 is older. No update performed.\n' >&2 ;;
        esac
        exit "$status" ;;
    --version) printf 'Termux Muscle 0.1.0\nClaude Code 2.1.270 (active)\n' ;;
    update) printf 'Claude Code 2.1.270 is current.\n' ;;
    versions)
        if [[ ${2:-} == --available ]]; then printf '{}\n'
        else printf 'Role     Claude Code  Backend  Verified by\nCurrent  2.1.270      native   signature\n'; fi ;;
    doctor) for ((check = 1; check <= ${TM_LIVE_PASSES:-7}; check++)); do printf '{"check":%s,"status":"PASS"}\n' "$check"; done
        [[ -z ${TM_LIVE_FAILS:-} ]] || printf '{"check":8,"status":"FAIL"}\n' ;;
    *) exit 96 ;; # an unexpected manager request
esac
SH
printf '#!%s\nprintf "2.1.270 (Claude Code)\\n"\n' "$(command -v bash)" > "$live/bin/claude"
chmod 700 "$live/bin/termux-muscle" "$live/bin/claude"
live_upgrade() {
    rm -rf -- "$live/out" "$live/calls"
    env PATH="$live/bin:$PATH" XDG_DATA_HOME="$live/data" TM_LIVE="$live" TM_LIVE_STATUSES="$1" "${@:2}" \
        bash "$repo/scripts/release_live_upgrade.sh" 0.1.0 "$live/out" > "$scratch/output" 2> "$scratch/error"
}
if grep -q '^TracerPid:[[:space:]]*0$' /proc/self/status; then
    for statuses in '0 2' '2 2'; do
        live_upgrade "$statuses" || fail "live upgrade refused self-update statuses $statuses"
        grep -Fxq 'LIVE UPGRADE PASS: Termux Muscle 0.1.0, Claude Code 2.1.270 on the native backend, doctor 7 PASS' "$scratch/output" ||
            fail "live upgrade with statuses $statuses did not pass"
    done
    for statuses in 3 1; do
        if live_upgrade "$statuses"; then fail "live upgrade accepted a first self-update exit $statuses"; fi
        grep -Fxq "self-update failed (exit $statuses)" "$scratch/error" || fail "first self-update exit $statuses message"
    done
    for statuses in '0 0' '0 3' '0 1'; do
        if live_upgrade "$statuses"; then fail "live upgrade accepted a second self-update exit ${statuses#* }"; fi
        grep -Fxq "second self-update did not report already_current (exit ${statuses#* })" "$scratch/error" ||
            fail "second self-update exit ${statuses#* } message"
    done
    if live_upgrade '0 2' TM_LIVE_QUIET=2; then fail 'live upgrade accepted exit 2 without already_current'; fi
    grep -Fxq 'second self-update did not report already_current (exit 2)' "$scratch/error" || fail 'unlabelled exit 2 message'
    # doctor must report exactly seven PASS and no FAIL.
    for doctor in TM_LIVE_PASSES=6 TM_LIVE_PASSES=8 TM_LIVE_FAILS=1; do
        if live_upgrade '0 2' "$doctor"; then fail "live upgrade accepted doctor with $doctor"; fi
        grep -q '^doctor: .* (want 7 and 0)$' "$scratch/error" || fail "doctor with $doctor message"
    done
    pass 'live upgrade accepts installed or already current, then requires already_current and doctor 7 PASS'
else
    printf 'SKIP publication gate: release_live_upgrade.sh refuses a traced shell\n'
fi
printf '%s publication gate regression groups passed (mocked GitHub; no git/gh dependency or publication)\n' "$count"
