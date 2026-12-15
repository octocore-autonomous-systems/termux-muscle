#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
umask 077
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
core=$(realpath -- "${TM_CORE:-$repo/build/tm-core}")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tm-tooling-test.XXXXXXXX")
holder=''
cleanup() { [[ ! $holder ]] || kill "$holder" 2>/dev/null || :; rm -rf -- "$scratch"; }
trap cleanup EXIT
count=0
pass() { printf 'PASS tooling: %s\n' "$1"; count=$((count + 1)); }
fail() { printf 'FAIL tooling: %s\n' "$1" >&2; exit 1; }
rejects() {
    local expected=$1; shift
    if "$@" > "$scratch/out" 2> "$scratch/error"; then fail "accepted $expected"; fi
    grep -Fq ": $expected:" "$scratch/error" || { cat "$scratch/error" >&2; fail "wrong failure for $expected"; }
}
expect_status() {
    local expected=$1 actual=0; shift
    "$@" > "$scratch/hook-output" 2> "$scratch/hook-error" || actual=$?
    [[ $actual == "$expected" ]] || fail "self-update exited $actual instead of $expected"
}
prefix=$scratch/prefix
mkdir -p -- "$prefix/bin" "$prefix/tmp" "$scratch/stage/bin" "$scratch/stage/libexec"
mkdir -p -- "$scratch/stage/docs/man"
mkdir -p -- "$scratch/stage/docs/completions"
printf '.TH TERMUX-MUSCLE 1\n.SH NAME\ntermux-muscle \\- fixture manual\n' > "$scratch/stage/docs/man/termux-muscle.1"
printf '# fixture Bash completion\n' > "$scratch/stage/docs/completions/termux-muscle.sh"
ln -s -- "$(command -v bash)" "$prefix/bin/bash"
stage=$scratch/stage
cp -- "$core" "$stage/libexec/tm-core"
printf '0.1.0\n' > "$stage/VERSION"
printf '{}\n' > "$stage/compatibility.json"
printf 'fixture notice\n' > "$stage/LICENSE"
printf 'fixture credits\n' > "$stage/CREDITS.md"
cat > "$stage/bin/termux-muscle" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == --root && $3 == --prefix ]]
root=$2; shift 4
case ${1:-} in
    hold) printf ready > "$2"; exec sleep 30 ;;
    lease) printf '%s' "$TM_TOOL_FD" ;;
    remove) exec "$TM_TEST_CORE" with-lock "$root" existing -- "$TM_TEST_CORE" tooling "$root" uninstall ;;
    *) printf '%s\0' "$@" ;;
esac
SH
chmod 700 "$stage/bin/termux-muscle"
export TM_TEST_CORE=$core
new_case() {
    root="$scratch/$1 installation '\$(false)"
    "$core" with-lock "$root" create -- true
}
tooling() { "$core" with-lock "$root" existing -- "$core" tooling "$root" "$@"; }
publish() { tooling publish "$stage" 0.1.0 "$prefix"; }
wait_holder() {
    # Up to 1.5 s: 150 checks, 10 ms apart.
    local holder_checks=150 holder_interval=0.01
    for ((i = 0; i < holder_checks; i++)); do [[ -f $scratch/ready ]] && return; sleep "$holder_interval"; done
    fail 'lease holder did not start'
}
stop_holder() { kill "$holder"; wait "$holder" 2>/dev/null || :; holder=''; rm -f -- "$scratch/ready"; }

new_case initial
rejects lock_required "$core" tooling "$root" publish "$stage" 0.1.0 "$prefix"
a=$(publish)
[[ $(readlink -- "$root/tools/current") == "$a" ]] || fail 'current pointer'
[[ -f $root/bin/.tm-dispatch && ! -L $root/bin/.tm-dispatch ]] || fail 'stable dispatcher not regular'
[[ $(head -1 "$root/bin/termux-muscle") == "#!$(realpath -- "$(command -v bash)")" ]] || fail 'absolute Termux Bash shebang'
# shellcheck disable=SC2016 # Deliberately literal shell syntax tests argv safety.
args=('one two' '' '$() *' $'line\nbreak' --root '/unchanged/claude/argument')
"$root/bin/termux-muscle" "${args[@]}" > "$scratch/actual"
printf '%s\0' "${args[@]}" > "$scratch/expected"
cmp "$scratch/actual" "$scratch/expected" || fail 'manager argv forwarding'
"$root/bin/claude" "${args[@]}" > "$scratch/actual"
printf '%s\0' run -- "${args[@]}" > "$scratch/expected"
cmp "$scratch/actual" "$scratch/expected" || fail 'Claude argv forwarding'
pass 'owned stable native launchers lease tooling and preserve every argument'

"$core" tooling "$root" run "$a" -- hold "$scratch/ready" & holder=$!
wait_holder
b=$(publish); c=$(publish)
tooling cleanup
[[ -d $root/tools/$a && -d $root/tools/$b && -d $root/tools/$c ]] || fail 'live old tools removed'
rejects busy tooling uninstall
[[ -x $root/bin/termux-muscle ]] || fail 'busy uninstall changed launchers'
stop_holder
tooling cleanup
[[ ! -e $root/tools/$a && -d $root/tools/$b && -d $root/tools/$c ]] || fail 'current/previous retention'
pass 'cleanup retains current, previous and live older tools; live uninstall is refused'

printf changed >> "$root/tools/$c/bin/termux-muscle"
rejects tooling_integrity "$root/bin/termux-muscle" --help
cp -- "$stage/bin/termux-muscle" "$root/tools/$c/bin/termux-muscle"
chmod 700 "$root/tools/$c/bin/termux-muscle"
printf foreign > "$root/bin/claude"
rejects tooling_conflict publish
[[ $(cat "$root/bin/claude") == foreign ]] || fail 'foreign stable launcher overwritten'
[[ -f $root/tooling-pending.json ]] || fail 'publication failure not journaled'
pass 'changed source and foreign stable launchers fail before execution or overwrite'

# Repair the saved known launcher, then rerun cleanup to recover publication.
"$core" tooling "$root" show > "$scratch/tool-state.json"
rm -- "$root/bin/claude"
tooling cleanup
[[ ! -e $root/tooling-pending.json && -x $root/bin/claude ]] || fail 'pending publication not recovered'
pass 'publication journal resumes an interrupted stable-wrapper/pointer transition'

ln -s -- "$scratch" "$stage/foreign"
rejects tooling_stage publish
rm -- "$stage/foreign"
tooling cleanup
shopt -s nullglob
drafts=("$root/tools"/.creating-*)
[[ ${#drafts[@]} == 0 ]] || fail 'owned interrupted copy not removed'
pass 'staging refuses symbolic links and recovers owned incomplete copies'

"$root/bin/termux-muscle" remove > "$scratch/removed.json"
[[ $("$core" json-get "$scratch/removed.json" status) == removed && ! -e $root ]] || fail 'own tooling lease uninstall'
pass 'the invoking manager can upgrade its own lease and fully uninstall'

new_case backup
publish >/dev/null
outside=$scratch/foreign-command
printf original > "$outside"; chmod 751 "$outside"
"$core" with-lock "$root" existing -- "$core" links "$root" install "$outside" "$root/bin/claude" --replace >/dev/null
rm -- "$outside"; printf replacement > "$outside"
mkdir -p -- "$scratch/home/.claude"
printf auth-sentinel > "$scratch/home/.claude/settings.json"
HOME=$scratch/home tooling uninstall > "$scratch/removed.json"
[[ $("$core" json-get "$scratch/removed.json" status) == removed_with_recovery ]] || fail 'missing backup retention status'
[[ $(cat "$outside") == replacement && -f $root/UNINSTALL-RECOVERY.txt && -f $root/installation.json ]] || fail 'changed link or recovery lost'
backups=("$root/backups"/*.bin)
[[ ${#backups[@]} == 1 && $(cat "${backups[0]}") == original ]] || fail 'original backup removed'
[[ $(cat "$scratch/home/.claude/settings.json") == auth-sentinel ]] || fail 'vendor settings changed'
pass 'uninstall preserves foreign replacement commands, original backup evidence and vendor settings'

new_case external
publish >/dev/null
outside=$scratch/restored-command
printf original > "$outside"; chmod 751 "$outside"
"$core" with-lock "$root" existing -- "$core" links "$root" install "$outside" "$root/bin/claude" --replace >/dev/null
tooling uninstall > "$scratch/removed.json"
[[ ! -e $root && $(cat "$outside") == original && $(stat -c %a "$outside") == 751 ]] || fail 'unchanged owned link restoration'
pass 'clean removal restores original command bytes and permissions'

new_case runtime
publish >/dev/null
runtime=$("$core" with-lock "$root" existing -- "$core" state "$root" candidate 1.0.0)
cat > "$scratch/lease-holder.c" <<'C'
#include <fcntl.h>
#include <stdio.h>
#include <sys/file.h>
#include <unistd.h>
/* The holder's own statuses, in the sysexits range; the checks after
 * compilation write the numbers out. */
enum failure { BAD_USAGE = 64, LEASE_FAILED = 65, READY_FILE_FAILED = 66 };
enum argument { LEASE = 1, READY_FILE, ARGUMENT_COUNT };
int main(int argc, char **argv) {
    if (argc != ARGUMENT_COUNT) return BAD_USAGE;
    int lease = open(argv[LEASE], O_RDWR);
    if (lease < 0 || flock(lease, LOCK_SH)) return LEASE_FAILED;
    FILE *ready = fopen(argv[READY_FILE], "w");
    if (!ready || fputs("ready", ready) < 0 || fclose(ready)) return READY_FILE_FAILED;
    for (;;) pause();
}
C
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror "$scratch/lease-holder.c" -o "$scratch/lease-holder"
status=0; "$scratch/lease-holder" "$root/releases/$runtime/.lease" || status=$?
[[ $status == 64 ]] || fail "lease holder usage status changed ($status)"
status=0; "$scratch/lease-holder" "$scratch/absent lease" "$scratch/ready" || status=$?
[[ $status == 65 && ! -e $scratch/ready ]] || fail "lease holder lease failure status changed ($status)"
status=0; "$scratch/lease-holder" "$root/releases/$runtime/.lease" "$scratch/absent directory/ready" || status=$?
[[ $status == 66 ]] || fail "lease holder ready-file failure status changed ($status)"
"$scratch/lease-holder" "$root/releases/$runtime/.lease" "$scratch/ready" & holder=$!
wait_holder
rejects busy tooling uninstall
[[ -d $root/releases/$runtime && -x $root/bin/claude ]] || fail 'busy runtime removal mutated files'
stop_holder
tooling uninstall >/dev/null
[[ ! -e $root ]] || fail 'runtime candidate not removed'
pass 'runtime execution leases block removal before command restoration or deletion'

new_case recovery
a=$(publish)
cp "$root/tooling.json" "$scratch/before-state.json"
b=$(publish)
identity=$("$core" json-get "$root/installation.json" id)
before=$("$core" json-get "$scratch/before-state.json" stable)
after=$(cat "$root/tooling.json")
printf '{"schema":1,"installation_id":"%s","id":"%s","old":"%s","before":%s,"state":%s}\n' \
    "$identity" "$b" "$a" "$before" "$after" > "$root/tooling-pending.json"
rm "$root/tools/current"; ln -s "$a" "$root/tools/current"
tooling cleanup
[[ $(readlink "$root/tools/current") == "$b" && ! -e $root/tooling-pending.json ]] || fail 'pointer recovery before commit'
printf '{"schema":1,"installation_id":"%s","id":"%s","old":"%s","before":%s,"state":%s}\n' \
    "$identity" "$b" "$a" "$before" "$after" > "$root/tooling-pending.json"
tooling cleanup
[[ $(readlink "$root/tools/current") == "$b" && ! -e $root/tooling-pending.json ]] || fail 'pointer recovery after commit'
pass 'publication journal recovers on either side of the atomic current-pointer commit'

c=$(publish)
dev=$(stat -c %d "$root/tools/$a"); inode=$(stat -c %i "$root/tools/$a")
tomb=.tool-delete-0123456789abcdef01234567
printf '{"schema":1,"installation_id":"%s","area":"tools","name":"%s","tomb":"%s","device":%s,"inode":%s}\n' \
    "$identity" "$a" "$tomb" "$dev" "$inode" > "$root/tooling-delete.json"
mv "$root/tools/$a" "$root/tools/$tomb"
rm "$root/tools/$tomb/.owned.json" "$root/tools/$tomb/.lease"
tooling cleanup
[[ ! -e $root/tools/$tomb && ! -e $root/tooling-delete.json ]] || fail 'partially deleted tool recovery'
pass 'inode-checked journal finishes interrupted deletion after tool metadata is gone'

dev=$(stat -c %d "$root/tools/$b"); inode=$(stat -c %i "$root/tools/$b")
printf '{"schema":1,"installation_id":"%s","area":"tools","name":"%s","tomb":"%s","device":%s,"inode":%s}\n' \
    "$identity" "$b" "$tomb" "$dev" "$inode" > "$root/tooling-delete.json"
mv "$root/tools/$b" "$scratch/retained-original"
mkdir "$root/tools/$tomb"; printf valuable > "$root/tools/$tomb/foreign"
rejects tooling_conflict tooling cleanup
[[ $(cat "$root/tools/$tomb/foreign") == valuable ]] || fail 'foreign deletion-path inode removed'
rm "$root/tooling-delete.json"
rm -r "$root/tools/$tomb"
mv "$scratch/retained-original" "$root/tools/$b"
pass 'a replacement directory at an interrupted deletion path is preserved'

printf '{"schema":1,"installation_id":"%s","current":"%s"}\n' "$identity" "$c" > "$root/tooling-uninstall.json"
rm -r "$root/tools/$c"
d=$(publish)
[[ $(readlink "$root/tools/current") == "$d" && ! -e $root/tooling-uninstall.json &&
   $("$core" json-get "$root/installation.json" id) == "$identity" ]] || fail 'source bootstrap removal recovery'
tooling uninstall >/dev/null
[[ ! -e $root ]] || fail 'post-recovery uninstall'
pass 'source publication finishes interrupted uninstall before rebuilding the same owned root'

new_case foreign-content
publish >/dev/null
mkdir "$root/user-folder"; printf valuable > "$root/user-folder/file"
tooling uninstall > "$scratch/removed.json"
[[ $(cat "$root/user-folder/file") == valuable && -f $root/UNINSTALL-RECOVERY.txt ]] || fail 'foreign root content deleted'
pass 'unrecognized installation-root content remains with explicit recovery evidence'

new_case tampering
a=$(publish)
mv "$root/tools/$a/libexec" "$scratch/real-libexec"
ln -s "$scratch/real-libexec" "$root/tools/$a/libexec"
rejects unsafe_path "$root/bin/termux-muscle" --help
rm "$root/tools/$a/libexec"
mv "$scratch/real-libexec" "$root/tools/$a/libexec"
cp "$root/tools/$a/.owned.json" "$scratch/owned-before.json"
sed -E 's/"schema"[[:space:]]*:[[:space:]]*1/"schema":2/' "$scratch/owned-before.json" > "$root/tools/$a/.owned.json"
rejects tooling_identity "$root/bin/termux-muscle" --help
cp "$scratch/owned-before.json" "$root/tools/$a/.owned.json"
chmod 600 "$root/bin/claude"
rejects tooling_conflict publish
[[ $(stat -c %a "$root/bin/claude") == 600 ]] || fail 'foreign stable mode changed'
chmod 700 "$root/bin/claude"
tooling cleanup
pass 'installed directory symlinks, future ownership schemas and foreign launcher modes are rejected'

identity=$("$core" json-get "$root/installation.json" id)
mkdir "$root/unrelated"
printf valuable > "$root/unrelated/file"
dev=$(stat -c %d "$root/unrelated"); inode=$(stat -c %i "$root/unrelated")
printf '{"schema":1,"installation_id":"%s","area":".","name":"unrelated","tomb":"%s","device":%s,"inode":%s}\n' \
    "$identity" "$tomb" "$dev" "$inode" > "$root/tooling-delete.json"
rejects tooling_journal tooling cleanup
[[ $(cat "$root/unrelated/file") == valuable ]] || fail 'out-of-scope journal deleted unrelated files'
rm "$root/tooling-delete.json"
tooling uninstall >/dev/null
pass 'deletion recovery rejects even matching inode records outside owned payload scopes'

# Exercise the shell hooks with real C ownership and mocked network/build tools.
mkdir -p "$scratch/mocks" "$scratch/source/build" "$scratch/hook-home/.local/bin" "$scratch/remote"
cp "$core" "$scratch/source/build/tm-core"
bootstrap_version=$(cat "$repo/VERSION")
printf '%s\n' "$bootstrap_version" > "$scratch/source/VERSION"
cp -R "$stage" "$scratch/bootstrap-stage"
printf '%s\n' "$bootstrap_version" > "$scratch/bootstrap-stage/VERSION"
printf '#!%s\n' "$(command -v bash)" > "$scratch/mocks/make"
cat >> "$scratch/mocks/make" <<'SH'
set -euo pipefail
for arg; do
    case $arg in DESTDIR=*) destination=${arg#DESTDIR=} ;; esac
done
mkdir -p -- "$destination"
cp -R -- "$TM_TEST_STAGE/." "$destination/"
SH
printf '#!%s\n' "$(command -v bash)" > "$scratch/mocks/curl"
cat >> "$scratch/mocks/curl" <<'SH'
set -euo pipefail
# 82 and 83 mean self-update asked for something it never should; 22 and 63
# are curl's own (HTTP error, larger than --max-filesize).
unread_config=82 unknown_url=83
[[ $1 == -q ]] || exit "$unread_config"
printf 'called\n' >> "$TM_TEST_REMOTE/calls"
printf '%s\n' "$*" >> "$TM_TEST_REMOTE/curl-args"
maximum=''
while (($#)); do
    case $1 in --output) output=$2; shift 2 ;; --max-filesize) maximum=$2; shift 2 ;; *) url=$1; shift ;; esac
done
[[ ${TM_TEST_CURL_FAIL:-0} != 1 ]] || exit 22
case $url in
    */releases/latest)
        printf '{"tag_name":"v%s"}\n' "${TM_TEST_LATEST_VERSION:-0.2.0}" > "$output"
        # Pad the document with trailing whitespace to an exact size.
        if [[ -n ${TM_TEST_LATEST_BYTES:-} ]]; then
            missing=$((TM_TEST_LATEST_BYTES - $(wc -c < "$output")))
            head -c "$missing" /dev/zero | tr '\0' ' ' >> "$output"
        fi ;;
    */SHA256SUMS) cp "$TM_TEST_REMOTE/SHA256SUMS" "$output" ;;
    */install.sh) cp "$TM_TEST_REMOTE/install.sh" "$output" ;;
    *) exit "$unknown_url" ;;
esac
# Like curl, refuse a body larger than --max-filesize (exit 63).
if [[ -n $maximum ]] && (($(wc -c < "$output") > maximum)); then rm -f -- "$output"; exit 63; fi
SH
printf '#!%s\n' "$(command -v bash)" > "$scratch/mocks/makewhatis"
cat >> "$scratch/mocks/makewhatis" <<'SH'
set -euo pipefail
unexpected_arguments=84
[[ $# == 3 && ( $1 == -d || $1 == -u ) && $2 == "$TM_PREFIX/share/man" &&
   $3 == man1/termux-muscle.1 && -f $2/$3 && ! -L $2/$3 ]] || exit "$unexpected_arguments"
printf '%s\n' "$1" >> "$TM_TEST_REMOTE/index-calls"
[[ ${TM_TEST_INDEX_FAIL:-0} != 1 ]]
SH
# timeout(1) records its arguments, then runs the real one.
{
    printf '#!%s\n' "$(command -v bash)"
    # shellcheck disable=SC2016 # expanded by the wrapper, not here
    printf '%s\n' 'printf "%s\n" "$*" >> "$TM_TEST_REMOTE/timeout-calls"'
    printf 'exec %q "$@"\n' "$(command -v timeout)"
} > "$scratch/mocks/timeout"
chmod 700 "$scratch/mocks/"*
# The mocks' contract, written out here.
mkdir -p "$scratch/mock-contract/share/man/man1"
: > "$scratch/mock-contract/share/man/man1/termux-muscle.1"
mock_status() { local status=0; TM_TEST_REMOTE=$scratch/mock-contract TM_PREFIX=$scratch/mock-contract "$@" > /dev/null 2>&1 || status=$?; printf '%s' "$status"; }
[[ $(mock_status "$scratch/mocks/curl" --output x https://example.invalid/) == 82 ]] || fail 'curl mock without -q'
[[ $(mock_status "$scratch/mocks/curl" -q --output "$scratch/mock-contract/out" https://example.invalid/) == 83 ]] ||
    fail 'curl mock with an unknown URL'
[[ $(TM_TEST_CURL_FAIL=1 mock_status "$scratch/mocks/curl" -q --output "$scratch/mock-contract/out" https://example.invalid/) == 22 ]] ||
    fail 'curl mock HTTP failure'
[[ $(mock_status "$scratch/mocks/makewhatis" -d "$scratch/mock-contract/share/man") == 84 ]] || fail 'makewhatis mock arguments'
[[ $(mock_status "$scratch/mocks/makewhatis" -d "$scratch/mock-contract/share/man" man1/termux-muscle.1) == 0 ]] ||
    fail 'makewhatis mock refused an expected call'
rm -rf -- "$scratch/mock-contract"
pass 'mocks: unexpected requests and simulated failures have their own statuses'
cat > "$scratch/hook.sh" <<'SH'
set -euo pipefail
tm_error() { printf 'termux-muscle: %s: %s\n' "$1" "$2" >&2; exit 1; }
tm_install_release() {
    [[ ${TM_TEST_RUNTIME_FAIL:-0} != 1 ]] || return 47
    printf 'runtime-installed\n' >> "$TM_TEST_REMOTE/runtime"
}
source "$TM_TEST_COMMANDS"
source "$TM_TEST_LIB"
[[ -z ${TM_TEST_STALE_CLAUDE:-} ]] || hash -p "$TM_TEST_STALE_CLAUDE" claude
operation=$1; shift
"tm_$operation" "$@"
SH
export TM_TEST_LIB=$repo/lib/tooling.sh TM_TEST_STAGE=$scratch/bootstrap-stage TM_TEST_REMOTE=$scratch/remote
export TM_TEST_COMMANDS=$repo/lib/commands.sh
export TM_SOURCE=$scratch/source TM_CORE=$core TM_PROJECT_VERSION=$bootstrap_version TM_PREFIX=$prefix
new_case shell-bootstrap
export TM_ROOT=$root
hook_home=$scratch/hook-home
shadow=$scratch/shadow-bin
mkdir -p "$shadow"
printf '#!%s\nprintf legacy-shadow\n' "$(command -v bash)" > "$shadow/claude"
chmod 751 "$shadow/claude"
printf legacy-home > "$hook_home/.local/bin/claude"
chmod 700 "$hook_home/.local/bin/claude"
ln -s "$shadow/claude" "$prefix/bin/claude"
hook_path=$shadow:$prefix/bin:$scratch/mocks:$PATH
[[ $(PATH="$hook_path" type -P claude) == "$shadow/claude" ]] || fail 'bootstrap fixture would discover a live host command'
printf original-manager > "$hook_home/.local/bin/termux-muscle"
# Model the real prefix fallback even when native Termux exports TMPDIR.
HOME=$hook_home PATH=$hook_path env -u TMPDIR "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" \
    bootstrap --source-dir "$TM_SOURCE" --build-dir "$TM_SOURCE/build" --no-install > "$scratch/hook-output"
[[ $(cat "$hook_home/.local/bin/termux-muscle") == original-manager && ! -e $scratch/remote/runtime ]] || fail 'foreign manager/default no-install'
[[ $(readlink "$prefix/bin/claude") == "$shadow/claude" && $(cat "$hook_home/.local/bin/claude") == legacy-home ]] || fail 'tool-only bootstrap changed Claude commands'
manual=$prefix/share/man/man1/termux-muscle.1
[[ -f $manual && ! -L $manual && $(stat -c %a "$manual") == 644 ]] || fail 'manual was not installed as a readable regular page'
cmp "$manual" "$TM_TEST_STAGE/docs/man/termux-muscle.1" || fail 'manual content mismatch'
[[ $(cat "$scratch/remote/index-calls") == -d && $(readlink "$prefix/bin/termux-muscle") == "$root/bin/termux-muscle" ]] || fail 'manual indexing or prefix manager command missing'
# Written out so that a changed limit fails: 120 s to stage the build and 30 s
# to index the manual, each followed by SIGKILL after 5 s.
printf '%s\n' "--kill-after=5 120 make -C $TM_SOURCE stage DESTDIR=" \
    "--kill-after=5 30 makewhatis -d $prefix/share/man man1/termux-muscle.1" > "$scratch/expected-timeouts"
sed -E 's/^(.* DESTDIR=).*/\1/' "$scratch/remote/timeout-calls" | cmp -s - "$scratch/expected-timeouts" ||
    { cat "$scratch/remote/timeout-calls" >&2; fail 'bootstrap time limits changed'; }
completion=$(HOME=$hook_home bash "$scratch/hook.sh" completion_path)
completion_target=$root/tools/current/docs/completions/termux-muscle.sh
[[ -L $completion && $(readlink -- "$completion") == "$completion_target" ]] || fail 'Bash completion missing from the user completion directory'
rm -- "$completion"
printf 'foreign completion\n' > "$completion"
HOME=$hook_home PATH=$hook_path env -u TMPDIR "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" \
    bootstrap --source-dir "$TM_SOURCE" --build-dir "$TM_SOURCE/build" --no-install > "$scratch/hook-output" 2> "$scratch/error"
[[ $(cat "$completion") == 'foreign completion' ]] || fail 'foreign Bash completion was replaced'
grep -q 'Existing Bash completion preserved' "$scratch/error" || fail 'foreign completion preservation lacked guidance'
rm -- "$completion"
ln -s -- "$completion_target" "$completion"
rm "$hook_home/.local/bin/termux-muscle"
HOME=$hook_home PATH=$hook_path env -u TMPDIR "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" \
    bootstrap --source-dir "$TM_SOURCE" --build-dir "$TM_SOURCE/build" --no-link > "$scratch/hook-output"
[[ $(readlink "$prefix/bin/claude") == "$shadow/claude" && $(cat "$hook_home/.local/bin/claude") == legacy-home && -s $scratch/remote/runtime ]] || fail 'no-link did not preserve Claude commands'
pass 'tool-only and no-link bootstrap preserve Claude commands while installing the manual'

rejects_fixture_bootstrap() {
    if HOME=$hook_home PATH=$hook_path env -u TMPDIR "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" \
        bootstrap --source-dir "$TM_SOURCE" --build-dir "$TM_SOURCE/build" > "$scratch/hook-output" 2> "$scratch/error"; then
        fail 'expected bootstrap failure succeeded'
    fi
}
export TM_TEST_RUNTIME_FAIL=1
rejects_fixture_bootstrap
unset TM_TEST_RUNTIME_FAIL
[[ $(readlink "$prefix/bin/claude") == "$shadow/claude" && $(cat "$hook_home/.local/bin/claude") == legacy-home ]] || fail 'failed runtime changed Claude commands'
pass 'runtime installation failure leaves default Claude entries unchanged'

printf '#!%s\nprintf stale-unrelated\n' "$(command -v bash)" > "$scratch/stale-claude"
chmod 700 "$scratch/stale-claude"
export TM_TEST_STALE_CLAUDE=$scratch/stale-claude
mv "$hook_home/.local/bin/claude" "$scratch/home-original"
mkdir "$hook_home/.local/bin/claude"
rejects_fixture_bootstrap
[[ -d $hook_home/.local/bin/claude && $(readlink "$shadow/claude") == "$root/bin/claude" && $(readlink "$prefix/bin/claude") == "$root/bin/claude" ]] || fail 'later link failure did not preserve the conflicting entry and earlier journals'
grep -q 'command setup is incomplete' "$scratch/error" || fail 'partial command setup failure lacked recovery guidance'
rmdir "$hook_home/.local/bin/claude"
mv "$scratch/home-original" "$hook_home/.local/bin/claude"
HOME=$hook_home PATH=$hook_path env -u TMPDIR "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" \
    bootstrap --source-dir "$TM_SOURCE" --build-dir "$TM_SOURCE/build" > "$scratch/hook-output"
[[ ! -e $hook_home/.local/bin/termux-muscle && ! -L $hook_home/.local/bin/termux-muscle &&
   $(readlink "$prefix/bin/termux-muscle") == "$root/bin/termux-muscle" &&
   $(readlink "$prefix/bin/claude") == "$root/bin/claude" && $(readlink "$shadow/claude") == "$root/bin/claude" &&
   $(readlink "$hook_home/.local/bin/claude") == "$root/bin/claude" && -s $scratch/remote/runtime ]] || fail 'shell bootstrap ownership/install/default links'
grep -q 'Command ownership record:' "$scratch/hook-output" || fail 'default takeover record not explained'
pass 'default bootstrap owns the PATH winner and standard entries; partial failure can be retried without losing original backups'
[[ ! -L $scratch/stale-claude && $("$scratch/stale-claude") == stale-unrelated ]] || fail 'stale hash replaced unrelated command'
unset TM_TEST_STALE_CLAUDE
pass 'default takeover clears a stale child-shell command hash before selecting the executable PATH winner'
prefix_scratch=("$prefix/tmp/"*)
[[ ${#prefix_scratch[@]} == 0 ]] || fail 'bootstrap fallback temporary directory not cleaned'

home_manager=$hook_home/.local/bin/termux-muscle
manager_bootstrap() {
    HOME=$hook_home PATH=$hook_path "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" bootstrap \
        --source-dir "$TM_SOURCE" --build-dir "$TM_SOURCE/build" --no-install > "$scratch/hook-output" 2> "$scratch/error"
}
manager_journaled() { "$core" links "$root" status | grep -qF "\"$1\""; }
# Releases before 0.22.0 also linked the manager into ~/.local/bin, so PATH
# and `compgen -c` listed it twice. An upgrade restores that owned entry.
"$core" with-lock "$root" existing -- "$core" links "$root" install "$home_manager" "$root/bin/termux-muscle" > /dev/null
[[ $(readlink "$home_manager") == "$root/bin/termux-muscle" ]] || fail 'legacy home manager fixture'
manager_bootstrap
[[ ! -e $home_manager && ! -L $home_manager && $(readlink "$prefix/bin/termux-muscle") == "$root/bin/termux-muscle" ]] ||
    fail 'upgrade kept a second owned manager entry'
! manager_journaled "$home_manager" || fail 'restored home manager entry remained in the journal'
ln -s -- "$root/bin/termux-muscle" "$home_manager"
manager_bootstrap
[[ $(readlink "$home_manager") == "$root/bin/termux-muscle" ]] || fail 'unjournaled home manager link was removed'
rm -- "$home_manager"
"$core" with-lock "$root" existing -- "$core" links "$root" restore "$prefix/bin/termux-muscle" > /dev/null
printf 'foreign prefix manager\n' > "$prefix/bin/termux-muscle"
manager_bootstrap
[[ $(cat "$prefix/bin/termux-muscle") == 'foreign prefix manager' && $(readlink "$home_manager") == "$root/bin/termux-muscle" ]] ||
    fail 'foreign prefix manager did not fall back to ~/.local/bin'
grep -q "Existing command preserved: $prefix/bin/termux-muscle" "$scratch/error" || fail 'foreign prefix manager lacked guidance'
rm -- "$prefix/bin/termux-muscle"
manager_bootstrap
[[ ! -e $home_manager && ! -L $home_manager && $(readlink "$prefix/bin/termux-muscle") == "$root/bin/termux-muscle" ]] ||
    fail 'freed prefix entry did not replace the ~/.local/bin fallback'
pass 'the manager has one PATH entry: prefix first, ~/.local/bin only behind a foreign prefix command, legacy owned duplicate restored'

printf '.SH UPDATED\nNew manual revision.\n' >> "$TM_TEST_STAGE/docs/man/termux-muscle.1"
HOME=$hook_home PATH=$hook_path "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" bootstrap \
    --source-dir "$TM_SOURCE" --build-dir "$TM_SOURCE/build" --no-install > "$scratch/hook-output"
cmp "$manual" "$TM_TEST_STAGE/docs/man/termux-muscle.1" || fail 'owned manual did not refresh'
pass 'tool-only upgrade refreshes the owned regular manual and its index'

cp "$manual" "$scratch/owned-manual"
printf 'foreign manual replacement\n' > "$manual"
before_index=$(wc -l < "$scratch/remote/index-calls")
HOME=$hook_home PATH=$hook_path "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" bootstrap \
    --source-dir "$TM_SOURCE" --build-dir "$TM_SOURCE/build" --no-install > "$scratch/hook-output" 2> "$scratch/error"
[[ $(cat "$manual") == 'foreign manual replacement' && $(wc -l < "$scratch/remote/index-calls") == "$before_index" ]] || fail 'foreign manual or index changed'
grep -q 'Existing manual preserved' "$scratch/error" || fail 'foreign manual preservation not explained'
cp "$scratch/owned-manual" "$manual"
pass 'upgrade preserves a later foreign manual and its index with direct-page guidance'

TM_TEST_INDEX_FAIL=1 HOME=$hook_home PATH=$hook_path "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" bootstrap \
    --source-dir "$TM_SOURCE" --build-dir "$TM_SOURCE/build" --no-install > "$scratch/hook-output" 2> "$scratch/error"
grep -q 'Manual index update failed' "$scratch/error" || fail 'index failure not explained'
[[ -f $manual ]] || fail 'index failure lost the readable page'
pass 'index failure leaves the installed page usable and explains how to refresh it'

current_tool=$(readlink "$root/tools/current")
"$core" tooling "$root" run "$current_tool" -- hold "$scratch/ready" & holder=$!
wait_holder
rejects busy env HOME="$hook_home" PATH="$hook_path" "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" uninstall
[[ $(tail -2 "$scratch/remote/index-calls") == $'-u\n-d' && -f $manual ]] || fail 'refused uninstall did not restore manual index'
stop_holder
pass 'busy uninstall restores the manual index and leaves the installation intact'

cat > "$scratch/remote/install.sh" <<'SH'
printf '%s\0' "$@" > "$TM_TEST_REMOTE/executed"
printf 'mock build output\nmock test output\n'
[[ ${TM_TEST_INSTALL_FAIL_STAGE:-} != build ]] || { printf 'mock compilation failed\n' >&2; exit 1; }
[[ ${TM_TEST_INSTALL_FAIL_STAGE:-} != test ]] || { printf 'mock tests failed\n' >&2; exit 1; }
[[ -z ${TM_TEST_INSTALL_EXIT:-} ]] || exit "$TM_TEST_INSTALL_EXIT"
SH
(cd "$scratch/remote" && sha256sum install.sh > SHA256SUMS)
cp "$root/state.json" "$scratch/runtime-before-self-update.json"
next_version=${bootstrap_version%.*}.$(( ${bootstrap_version##*.} + 1 ))
PATH=$scratch/mocks:$PATH bash "$scratch/hook.sh" project_version_newer 0.10.0 0.9.999 || fail 'numeric component length comparison'
PATH=$scratch/mocks:$PATH bash "$scratch/hook.sh" project_version_newer 999999999999999999999.0.0 999999999999999999998.99.99 || fail 'large component comparison'
if PATH=$scratch/mocks:$PATH bash "$scratch/hook.sh" project_version_newer 0.2.0 0.2.0; then fail 'equal version compared as newer'; fi
if PATH=$scratch/mocks:$PATH bash "$scratch/hook.sh" project_version_newer 0.2.9 0.3.0; then fail 'older minor version compared as newer'; fi
: > "$scratch/remote/calls"
before_calls=$(wc -l < "$scratch/remote/calls")
expect_status 2 env -u TMPDIR PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION="$bootstrap_version" bash "$scratch/hook.sh" self_update
grep -q ': already_current:.*No update performed.' "$scratch/hook-error" || fail 'latest equal version lacked no-op notice'
[[ ! -e $scratch/remote/executed && $(wc -l < "$scratch/remote/calls") == $((before_calls + 1)) ]] || fail 'latest equal version fetched installer or executed it'
prefix_scratch=("$prefix/tmp/"*)
[[ ${#prefix_scratch[@]} == 0 ]] || fail 'equal-version fallback temporary directory not cleaned'
before_calls=$(wc -l < "$scratch/remote/calls")
expect_status 2 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$bootstrap_version"
grep -q ': already_current:.*No update performed.' "$scratch/hook-error" || fail 'explicit equal version lacked no-op notice'
[[ ! -e $scratch/remote/executed && $(wc -l < "$scratch/remote/calls") == "$before_calls" ]] || fail 'explicit equal version reached network'
expect_status 3 env TM_PROJECT_VERSION="$next_version" PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$bootstrap_version"
grep -q ': target_older:.*No update performed.' "$scratch/hook-error" || fail 'older version lacked no-op notice'
[[ $(wc -l < "$scratch/remote/calls") == "$before_calls" ]] || fail 'explicit older version reached network'
expect_status 3 env PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION=0.2.0 bash "$scratch/hook.sh" self_update
grep -q ': target_older:' "$scratch/hook-error" || fail 'latest older version lacked its category'
[[ $(wc -l < "$scratch/remote/calls") == $((before_calls + 1)) ]] || fail 'latest older version fetched an installer'
pass 'equal and older manager versions report distinct nonzero status before installer download'

expect_status 0 env -u TMPDIR PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION="$next_version" bash "$scratch/hook.sh" self_update
[[ ! -s $scratch/hook-output ]] || fail 'default self-update leaked raw stdout'
grep -q 'Checking manager release' "$scratch/hook-error" || fail 'default update omitted release stage'
grep -q "Installed Termux Muscle $next_version" "$scratch/hook-error" || fail 'default update omitted completion'
if grep -q 'mock build output' "$scratch/hook-error"; then fail 'default update leaked compiler output'; fi
printf '%s\0' --version "$next_version" --root "$root" --prefix "$prefix" --no-install > "$scratch/expected"
cmp "$scratch/remote/executed" "$scratch/expected" || fail 'self-update immutable source forwarding'
cmp "$root/state.json" "$scratch/runtime-before-self-update.json" || fail 'self-update changed runtime state'
prefix_scratch=("$prefix/tmp/"*)
[[ ${#prefix_scratch[@]} == 0 ]] || fail 'self-update fallback temporary directory not cleaned'
rm "$scratch/remote/executed"
expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --force --version "$bootstrap_version"
printf '%s\0' --version "$bootstrap_version" --root "$root" --prefix "$prefix" --no-install > "$scratch/expected"
cmp "$scratch/remote/executed" "$scratch/expected" || fail '--force did not reinstall equal version'
rm "$scratch/remote/executed"
expect_status 0 env TM_PROJECT_VERSION="$next_version" PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update -f --version "$bootstrap_version"
cmp "$scratch/remote/executed" "$scratch/expected" || fail '-f did not permit compatible older version'
rm "$scratch/remote/executed"
printf corrupt >> "$scratch/remote/install.sh"
expect_status 1 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$next_version"
grep -q ': checksum_failed:' "$scratch/hook-error" || fail 'checksum failure lacked its category'
[[ ! -e $scratch/remote/executed ]] || fail 'unverified self-update code executed'
cat > "$scratch/remote/install.sh" <<'SH'
printf '%s\0' "$@" > "$TM_TEST_REMOTE/executed"
printf 'mock build output\nmock test output\n'
[[ ${TM_TEST_INSTALL_FAIL_STAGE:-} != build ]] || { printf 'mock compilation failed\n' >&2; exit 1; }
[[ ${TM_TEST_INSTALL_FAIL_STAGE:-} != test ]] || { printf 'mock tests failed\n' >&2; exit 1; }
[[ -z ${TM_TEST_INSTALL_EXIT:-} ]] || exit "$TM_TEST_INSTALL_EXIT"
SH
(cd "$scratch/remote" && sha256sum install.sh > SHA256SUMS)
expect_status 1 env TM_TEST_INSTALL_EXIT=3 PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$next_version"
grep -q ': update_failed:' "$scratch/hook-error" || fail 'installer failure lacked update error category'
grep -q 'during installer:' "$scratch/hook-error" || fail 'default failure omitted installer stage'
failure_log=$(sed -n 's/^Full log: //p' "$scratch/hook-error")
[[ -f $failure_log && $(stat -c %a -- "$failure_log") == 600 &&
   $(stat -c %a -- "${failure_log%/*}") == 700 ]] || fail 'failed update log is not private'
grep -q 'mock test output' "$failure_log" || fail 'failed update log lost details'
pass 'newer and forced compatible self-update verify checksums and distinguish installer failure from no-update status'

assert_update_json() {
    local wanted_result=$1 wanted_code=$2
    "$core" json-check "$scratch/hook-output" || fail 'self-update JSON is invalid'
    [[ $(wc -l < "$scratch/hook-output") == 1 ]] || fail 'self-update JSON is not one line'
    [[ $("$core" json-get "$scratch/hook-output" result) == "$wanted_result" ]] || fail 'self-update JSON result'
    [[ $("$core" json-get "$scratch/hook-output" exit_code) == "$wanted_code" ]] || fail 'self-update JSON exit code'
    [[ $("$core" json-get "$scratch/hook-output" schema) == termux-muscle.self-update.v1 ]] || fail 'self-update JSON schema'
    [[ $("$core" json-get "$scratch/hook-output" transcript.complete) == true ]] || fail 'incomplete self-update JSON transcript'
    [[ ! -s $scratch/hook-error ]] || fail 'self-update JSON leaked subprocess stderr'
}
printf '\000\377\012' > "$scratch/binary-transcript"
"$core" self-update-json "$bootstrap_version" - false failed 1 fixture fixture \
    "$scratch/binary-transcript" true - > "$scratch/binary-result.json"
"$core" json-check "$scratch/binary-result.json" || fail 'binary transcript broke JSON validity'
[[ $("$core" json-get "$scratch/binary-result.json" transcript.combined_output_base64) == AP8K ]] ||
    fail 'binary transcript lost bytes'
printf 'build 0\ntest 2\ninstallation 3\n' > "$scratch/stage-events"
"$core" self-update-json "$bootstrap_version" "$next_version" false installed 0 - - \
    "$scratch/binary-transcript" true "$scratch/stage-events" > "$scratch/stage-result.json"
stage_json=$("$core" json-get "$scratch/stage-result.json" transcript.stages)
[[ $stage_json == *'"name":"build"'* && $stage_json == *'"name":"test"'* &&
   $stage_json == *'"name":"installation"'* ]] || fail 'structured JSON stage boundaries'
# Serializer limits, written out here independently of src/main.c: exactly 11
# arguments, a transcript of at most 32 MiB (33554432 bytes), at most 7 stage
# events of names up to 23 characters, and a "manager" stage added in front
# when the first event does not start at 0.
serialize() { "$core" self-update-json "$bootstrap_version" "$next_version" false installed 0 - - "$@"; }
if serialize "$scratch/binary-transcript" true > /dev/null 2>&1; then fail 'ten serializer arguments accepted'; fi
if serialize "$scratch/binary-transcript" true - extra > /dev/null 2>&1; then fail 'twelve serializer arguments accepted'; fi
truncate -s 33554432 "$scratch/cap-transcript"
# The encoded result is larger than the 64 MiB file-size bound a self-update
# runs this suite under, so it is counted through a pipe, not written to a file.
cap_bytes=$(serialize "$scratch/cap-transcript" true - | wc -c) || fail '32 MiB transcript refused'
((cap_bytes > 44739242)) || fail '32 MiB transcript was not encoded whole'
truncate -s 33554433 "$scratch/cap-transcript"
if serialize "$scratch/cap-transcript" true - > /dev/null 2> "$scratch/cap-error"; then fail 'oversized transcript accepted'; fi
grep -q 'log_too_large' "$scratch/cap-error" || fail 'oversized transcript refused for another reason'
rm -f -- "$scratch/cap-transcript"
printf 'abcdefghij' > "$scratch/stage-transcript"
printf '%s\n' 'a 1' 'b 2' 'c 3' 'd 4' 'e 5' 'f 6' 'abcdefghijklmnopqrstuvw 7' > "$scratch/seven-events"
serialize "$scratch/stage-transcript" true "$scratch/seven-events" > "$scratch/seven.json" || fail 'seven stage events refused'
[[ $("$core" json-get "$scratch/seven.json" transcript.stages) == '[{"name":"manager","output_base64":"YQ=="},{"name":"a","output_base64":"Yg=="},{"name":"b","output_base64":"Yw=="},{"name":"c","output_base64":"ZA=="},{"name":"d","output_base64":"ZQ=="},{"name":"e","output_base64":"Zg=="},{"name":"f","output_base64":"Zw=="},{"name":"abcdefghijklmnopqrstuvw","output_base64":"aGlq"}]' ]] ||
    fail 'seven events and the implicit manager stage'
printf '%s\n' 'first 0' 'second 4' > "$scratch/zero-events"
serialize "$scratch/stage-transcript" true "$scratch/zero-events" > "$scratch/zero.json" || fail 'events from offset 0 refused'
[[ $("$core" json-get "$scratch/zero.json" transcript.stages) == '[{"name":"first","output_base64":"YWJjZA=="},{"name":"second","output_base64":"ZWZnaGlq"}]' ]] ||
    fail 'a first event at 0 gained a manager stage'
for events in $'a 0\nb 1\nc 2\nd 3\ne 4\nf 5\ng 6\nh 7' 'abcdefghijklmnopqrstuvwx 1' 'Upper 1' 'digit9 1' 'name' 'name 11' $'b 5\na 4' 'name 1 extra'; do
    printf '%s\n' "$events" > "$scratch/bad-events"
    if serialize "$scratch/stage-transcript" true "$scratch/bad-events" > /dev/null 2> "$scratch/bad-events.err"; then
        fail "invalid stage events accepted: $events"
    fi
    grep -q 'invalid_events' "$scratch/bad-events.err" || fail "stage events refused for another reason: $events"
done
pass 'self-update serializer: 11 arguments, 32 MiB transcripts, 7 events of up to 23 characters and the implicit manager stage'
expect_status 2 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --json --version "$bootstrap_version"
assert_update_json already_current 2
[[ $("$core" json-get "$scratch/hook-output" target_version) == "$bootstrap_version" ]] || fail 'equal JSON target'
expect_status 2 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update -V --version "$bootstrap_version"
grep -q ': already_current:' "$scratch/hook-error" || fail 'verbose equal target notice'
expect_status 3 env TM_PROJECT_VERSION="$next_version" PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$bootstrap_version" --json
assert_update_json target_older 3
expect_status 3 env TM_PROJECT_VERSION="$next_version" PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --verbose --version "$bootstrap_version"
grep -q ': target_older:' "$scratch/hook-error" || fail 'verbose older target notice'
expect_status 1 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --json --version '../../escape'
assert_update_json failed 1
[[ $("$core" json-get "$scratch/hook-output" error_code) == invalid_version ]] || fail 'invalid JSON error code'
[[ $("$core" json-get "$scratch/hook-output" target_version) == null ]] || fail 'invalid JSON target should be null'
expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --json --force --version "$bootstrap_version"
assert_update_json installed 0
[[ $("$core" json-get "$scratch/hook-output" forced) == true ]] || fail 'forced JSON flag'
cp "$scratch/hook-output" "$scratch/plain-json"
expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --verbose --json --force --version "$bootstrap_version"
cmp "$scratch/plain-json" "$scratch/hook-output" || fail '--verbose altered JSON output'
expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --json -V --force --version "$bootstrap_version"
cmp "$scratch/plain-json" "$scratch/hook-output" || fail '-V altered JSON output'
expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update -V --force --version "$bootstrap_version"
grep -q 'mock build output' "$scratch/hook-output" || fail '-V did not stream installer stdout'
expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --force --version "$bootstrap_version" --verbose
grep -q 'mock test output' "$scratch/hook-output" || fail '--verbose did not stream test stdout'
expect_status 1 env TM_TEST_INSTALL_EXIT=3 PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --json --version "$next_version"
assert_update_json failed 1
[[ $("$core" json-get "$scratch/hook-output" error_code) == update_failed ]] || fail 'installer JSON error code'
expect_status 1 env TM_TEST_INSTALL_EXIT=3 PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --verbose --version "$next_version"
grep -q 'mock test output' "$scratch/hook-output" || fail 'verbose failure hid test transcript'
grep -q ': update_failed:' "$scratch/hook-error" || fail 'verbose failure hid update error'
for failure_stage in build test; do
    expect_status 1 env TM_TEST_INSTALL_FAIL_STAGE="$failure_stage" PATH="$scratch/mocks:$PATH" \
        bash "$scratch/hook.sh" self_update -V --version "$next_version"
    if [[ $failure_stage == build ]]; then failure_text='mock compilation failed'; else failure_text='mock tests failed'; fi
    grep -q "$failure_text" "$scratch/hook-error" ||
        fail "verbose $failure_stage failure hid diagnostics"
done
expect_status 1 env TM_TEST_CURL_FAIL=1 PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --json --version "$next_version"
assert_update_json failed 1
[[ $("$core" json-get "$scratch/hook-output" error_code) == download_failed ]] || fail 'download JSON error code'
printf corrupt >> "$scratch/remote/install.sh"
expect_status 1 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --json --version "$next_version"
assert_update_json failed 1
[[ $("$core" json-get "$scratch/hook-output" error_code) == checksum_failed ]] || fail 'checksum JSON error code'
cat > "$scratch/remote/install.sh" <<'SH'
printf '%s\0' "$@" > "$TM_TEST_REMOTE/executed"
[[ -z ${TM_TEST_INSTALL_EXIT:-} ]] || exit "$TM_TEST_INSTALL_EXIT"
SH
(cd "$scratch/remote" && sha256sum install.sh > SHA256SUMS)
# Only the version gate yields 2 or 3. An installer that itself exits 2 or 3,
# like any other failure, is update_failed with status 1 in text and JSON.
for installer_status in 2 3; do
    expect_status 1 env TM_TEST_INSTALL_EXIT="$installer_status" PATH="$scratch/mocks:$PATH" \
        bash "$scratch/hook.sh" self_update --json --version "$next_version"
    assert_update_json failed 1
    [[ $("$core" json-get "$scratch/hook-output" error_code) == update_failed ]] || fail "installer exit $installer_status JSON error code"
    expect_status 1 env -u TMPDIR TM_TEST_INSTALL_EXIT="$installer_status" PATH="$scratch/mocks:$PATH" \
        bash "$scratch/hook.sh" self_update --version "$next_version"
    grep -q '^termux-muscle: update_failed: during installer:' "$scratch/hook-error" ||
        fail "installer exit $installer_status was not reported as update_failed"
    ! grep -Eq 'already_current|target_older' "$scratch/hook-error" || fail "installer exit $installer_status read as a no-update result"
done
# The latest-release lookup reaches the same results as an explicit version.
expect_status 2 env PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION="$bootstrap_version" \
    bash "$scratch/hook.sh" self_update --json
assert_update_json already_current 2
[[ $("$core" json-get "$scratch/hook-output" error_code) == already_current ]] || fail 'latest equal JSON error code'
expect_status 3 env PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION=0.2.0 bash "$scratch/hook.sh" self_update --json
assert_update_json target_older 3
[[ $("$core" json-get "$scratch/hook-output" error_code) == target_older &&
   $("$core" json-get "$scratch/hook-output" target_version) == 0.2.0 ]] || fail 'latest older JSON fields'
expect_status 0 env PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION="$next_version" bash "$scratch/hook.sh" self_update --json
assert_update_json installed 0
[[ $("$core" json-get "$scratch/hook-output" error_code) == null ]] || fail 'installed JSON carried an error code'
expect_status 0 env PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION="$next_version" bash "$scratch/hook.sh" self_update
grep -Fxq "Installed Termux Muscle $next_version." "$scratch/hook-error" || fail 'latest newer text result'
pass 'self-update JSON emits one versioned result across success and handled failures'

# Transfer limits, written out so that a changed production value fails here:
# 15 s to connect, 180 s per attempt, 2 retries within 240 s (the installer's
# policy), and caps of 1 MiB for release metadata (TM_METADATA_MAX), 64 KiB for
# the checksum manifest and 256 KiB for the installer.
transfer=--connect-timeout' 15 --max-time 180 --retry 2 --retry-max-time 240 --max-filesize'
: > "$scratch/remote/curl-args"
expect_status 0 env PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION="$next_version" bash "$scratch/hook.sh" self_update
mapfile -t requests < "$scratch/remote/curl-args"
[[ ${#requests[@]} == 3 &&
   ${requests[0]} == *" $transfer 1048576 --output "*/latest.json" -- https://api.github.com/repos/octocore-autonomous-systems/termux-muscle/releases/latest" &&
   ${requests[1]} == *" $transfer 65536 --output "*"/SHA256SUMS -- https://github.com/octocore-autonomous-systems/termux-muscle/releases/download/v$next_version/SHA256SUMS" &&
   ${requests[2]} == *" $transfer 262144 --output "*"/install.sh -- https://github.com/octocore-autonomous-systems/termux-muscle/releases/download/v$next_version/install.sh" ]] ||
    { printf '%s\n' "${requests[@]}" >&2; fail 'self-update transfer arguments changed'; }
# curl retries by itself; a failed download is requested once, not repeated.
: > "$scratch/remote/curl-args"
expect_status 1 env -u TMPDIR TM_TEST_CURL_FAIL=1 PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$next_version"
[[ $(wc -l < "$scratch/remote/curl-args") == 1 ]] || fail 'a failed download was repeated by the shell'
grep -q ': download_failed:' "$scratch/hook-error" || fail 'failed checksum download category'
# Each cap admits a body of exactly its size and refuses one byte more.
pad_to() {
    local missing=$(($2 - $(wc -c < "$1")))
    head -c "$missing" /dev/zero | tr '\0' '#' >> "$1"
}
cp "$scratch/remote/install.sh" "$scratch/install.original"
for size in 262144 262145; do
    cp "$scratch/install.original" "$scratch/remote/install.sh"
    printf '\n' >> "$scratch/remote/install.sh"
    pad_to "$scratch/remote/install.sh" "$size"
    (cd "$scratch/remote" && sha256sum install.sh > SHA256SUMS)
    rm -f -- "$scratch/remote/executed"
    if ((size == 262144)); then
        expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$next_version"
        [[ -e $scratch/remote/executed ]] || fail 'a 256 KiB installer was not run'
    else
        expect_status 1 env -u TMPDIR PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$next_version"
        grep -q ': download_failed: .*Cannot download the versioned source installer' "$scratch/hook-error" ||
            fail 'an installer over 256 KiB was not refused'
        [[ ! -e $scratch/remote/executed ]] || fail 'an oversized installer ran'
    fi
done
cp "$scratch/install.original" "$scratch/remote/install.sh"
for size in 65536 65537; do
    (cd "$scratch/remote" && sha256sum install.sh > SHA256SUMS)
    pad_to "$scratch/remote/SHA256SUMS" "$size"
    if ((size == 65536)); then
        expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$next_version"
    else
        expect_status 1 env -u TMPDIR PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version "$next_version"
        grep -q ': download_failed: .*Cannot download project checksums' "$scratch/hook-error" ||
            fail 'a checksum manifest over 64 KiB was not refused'
    fi
done
(cd "$scratch/remote" && sha256sum install.sh > SHA256SUMS)
expect_status 0 env PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION="$next_version" TM_TEST_LATEST_BYTES=1048576 \
    bash "$scratch/hook.sh" self_update
expect_status 1 env -u TMPDIR PATH="$scratch/mocks:$PATH" TM_TEST_LATEST_VERSION="$next_version" TM_TEST_LATEST_BYTES=1048577 \
    bash "$scratch/hook.sh" self_update
grep -q ': download_failed: .*Cannot resolve the latest project release' "$scratch/hook-error" ||
    fail 'release metadata over 1 MiB was not refused'
pass 'self-update downloads use the installer transfer policy and its byte caps admit exactly their size'

cat > "$scratch/remote/install.sh" <<'SH'
set -euo pipefail
stage() {
    printf '%s %s\n' "$1" "$(wc -c < "$TM_SELF_UPDATE_TRANSCRIPT_FILE")" >> "$TM_SELF_UPDATE_EVENTS"
    [[ ${TM_SELF_UPDATE_PROGRESS_MODE:-} == concise ]] || return 0
    case $1 in
        verification) printf 'Verifying source archive...\n' >&3 ;;
        build) printf 'Building Termux Muscle locally...\n' >&3 ;;
        test) printf 'Running test programs: ' >&3 ;;
        installation) printf 'Installing verified manager...\n' >&3 ;;
    esac
}
stage verification
printf 'verified source\n'
stage build
printf 'compiler command\n'
if [[ ${TM_TEST_PROGRESS_FAIL_STAGE:-} == build ]]; then printf 'compiler failed\n' >&2; exit 1; fi
stage test
printf 'RUN test_one\nPASS test_one\n'
if [[ ${TM_TEST_PROGRESS_FAIL_STAGE:-} == test ]]; then
    if [[ ${TM_SELF_UPDATE_PROGRESS_MODE:-} == concise ]]; then
        printf '\nTests: 0 passed, 0 skipped, 1 failed.\n' >&3
    fi
    printf 'test failed\n' >&2
    exit 1
fi
if [[ ${TM_SELF_UPDATE_PROGRESS_MODE:-} == concise ]]; then
    printf '.\nTests: 1 passed, 0 skipped, 0 failed.\n' >&3
fi
stage installation
if [[ ${TM_TEST_PROGRESS_FAIL_STAGE:-} == installation ]]; then printf 'publication failed\n' >&2; exit 1; fi
printf 'published manager\n'
if [[ ${TM_TEST_PROGRESS_FAIL_STAGE:-} == events ]]; then printf 'invalid event\n' >> "$TM_SELF_UPDATE_EVENTS"; fi
SH
(cd "$scratch/remote" && sha256sum install.sh > SHA256SUMS)
expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --force --version "$bootstrap_version"
[[ ! -s $scratch/hook-output ]] || fail 'concise update leaked raw stdout'
grep -q 'Running test programs: \.' "$scratch/hook-error" || fail 'concise update lacked completed-test dot'
grep -q 'Tests: 1 passed, 0 skipped, 0 failed.' "$scratch/hook-error" || fail 'concise update lacked test totals'
grep -q "Installed Termux Muscle $bootstrap_version" "$scratch/hook-error" || fail 'concise update lacked final status'
if grep -q 'compiler command' "$scratch/hook-error"; then fail 'concise update leaked compiler chatter'; fi
for failure_stage in build test installation; do
    expect_status 1 env TM_TEST_PROGRESS_FAIL_STAGE="$failure_stage" PATH="$scratch/mocks:$PATH" \
        bash "$scratch/hook.sh" self_update --force --version "$bootstrap_version"
    grep -q "during $failure_stage:" "$scratch/hook-error" || fail "concise $failure_stage failure omitted its stage"
    failure_log=$(sed -n 's/^Full log: //p' "$scratch/hook-error")
    [[ -f $failure_log && $(stat -c %a -- "$failure_log") == 600 ]] || fail 'concise failure log is not private'
done
expect_status 0 env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --json --force --version "$bootstrap_version"
assert_update_json installed 0
stage_json=$("$core" json-get "$scratch/hook-output" transcript.stages)
[[ $stage_json == *'"name":"verification"'* && $stage_json == *'"name":"build"'* &&
   $stage_json == *'"name":"test"'* && $stage_json == *'"name":"installation"'* ]] ||
    fail 'JSON omitted instrumented installer stages'
expect_status 1 env TM_TEST_PROGRESS_FAIL_STAGE=events PATH="$scratch/mocks:$PATH" \
    bash "$scratch/hook.sh" self_update --json --force --version "$bootstrap_version"
"$core" json-check "$scratch/hook-output" || fail 'stage-event fallback is not JSON'
[[ $("$core" json-get "$scratch/hook-output" error_code) == capture_failed &&
   $("$core" json-get "$scratch/hook-output" transcript.complete) == false ]] ||
    fail 'unreadable stage events lacked incomplete JSON result'
pass 'concise stages, completed-test dots and structured JSON share exact installer events'

before_calls=$(wc -l < "$scratch/remote/calls")
rejects invalid_version env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --version '../../escape'
rejects incompatible_tooling env PATH="$scratch/mocks:$PATH" bash "$scratch/hook.sh" self_update --force --version 0.1.0
[[ $(wc -l < "$scratch/remote/calls") == "$before_calls" ]] || fail 'invalid update version reached network'
HOME=$hook_home PATH=$hook_path "$core" with-lock "$root" existing -- bash "$scratch/hook.sh" uninstall >/dev/null
[[ $(tail -1 "$scratch/remote/index-calls") == -u ]] || fail 'uninstall did not remove the owned manual index while page existed'
[[ ! -e $root && ! -e $hook_home/.local/bin/termux-muscle && ! -e $prefix/bin/termux-muscle && ! -e $manual && ! -L $completion &&
   $(readlink "$prefix/bin/claude") == "$shadow/claude" && $(cat "$hook_home/.local/bin/claude") == legacy-home &&
   $(stat -c %a "$shadow/claude") == 751 && $("$shadow/claude") == legacy-shadow ]] || fail 'default commands were not restored or the manual was not removed'
pass 'invalid self-update selectors are rejected before network; shell-created entries uninstall cleanly'

shared_shell=''
for candidate in "$(command -v bash)" /usr/bin/bash /bin/bash; do
    if [[ -r $candidate && -x $candidate && $(stat -Lc %u "$candidate") != "$(id -u)" ]]; then
        shared_shell=$candidate; break
    fi
done
if [[ -n $shared_shell ]]; then
    new_case system-dependency
    mkdir -p "$scratch/system-prefix/bin"
    ln -s "$shared_shell" "$scratch/system-prefix/bin/bash"
    tooling publish "$stage" 0.1.0 "$scratch/system-prefix" >/dev/null
    tooling uninstall >/dev/null
    [[ ! -e $root && -x $shared_shell ]] || fail 'shared dependency was rejected or modified'
    pass 'a readable executable package shell may belong to another UID without becoming owned data'
else
    printf 'SKIP tooling: no readable executable Bash owned by another UID is available\n'
fi

# Staging limits, written out here independently of src/tooling.c: at most
# 1024 files, 16 directories deep and 32 MiB (33554432 bytes) in all.
limits=$scratch/limit-stage
stage_files() { find "$limits" -type f | wc -l; }
stage_bytes() { find "$limits" -type f -printf '%s\n' | awk '{ total += $1 } END { print total }'; }
reset_limits() { rm -rf -- "$limits"; cp -R -- "$stage" "$limits"; mkdir -p -- "$limits/docs/fill"; }
publish_limits() { tooling publish "$limits" 0.1.0 "$prefix"; }
reset_limits
for ((i = $(stage_files); i < 1024; i++)); do : > "$limits/docs/fill/$i"; done
[[ $(stage_files) == 1024 ]]
new_case files-1024
publish_limits > /dev/null || fail '1024 staged files refused'
: > "$limits/docs/fill/extra"
new_case files-1025
rejects tooling_stage publish_limits
reset_limits
deep=$limits/docs
for i in $(seq 2 16); do deep=$deep/d$i; done
mkdir -p -- "$deep" && : > "$deep/file"
new_case depth-16
publish_limits > /dev/null || fail 'a file 16 directories deep was refused'
mkdir -- "$deep/d17" && : > "$deep/d17/file"
new_case depth-17
rejects tooling_stage publish_limits
reset_limits
truncate -s $((33554432 - $(stage_bytes))) "$limits/docs/fill/bulk"
[[ $(stage_bytes) == 33554432 ]]
new_case bytes-32mib
publish_limits > /dev/null || fail 'a 32 MiB stage was refused'
: > "$limits/docs/fill/one" && printf x > "$limits/docs/fill/one"
new_case bytes-over
rejects tooling_stage publish_limits
rm -rf -- "$limits"
reset_limits
printf '0.1.0\n%122s' '' | tr ' ' '\n' > "$limits/VERSION"
[[ $(wc -c < "$limits/VERSION") == 128 ]]
new_case version-128
publish_limits > /dev/null || fail 'a 128-byte VERSION file was refused'
printf '\n' >> "$limits/VERSION"
new_case version-129
rejects invalid_file publish_limits
rm -rf -- "$limits"
pass 'staged tooling: 1024 files, 16 directories, 32 MiB and a 128-byte VERSION accepted, one more of each refused'

# Recorded tooling state: up to 4096 history entries; an inventory below four
# files is refused before any file is checked. Leases are kept on descriptor 10
# or above, and an inherited lease below 3 is refused.
new_case records
id=$(publish)
cp -- "$root/tooling.json" "$scratch/tools-before.json"
for n in 4096 4097; do
    awk -v n="$n" -v id="$id" '/"history":\[/ { printf "  \"history\":["; for (i = 0; i < n; i++) printf "%s\"%s\"", i ? "," : "", id; print "],"; skip = 1; next }
        skip { if (/\]/) skip = 0; next } { print }' "$scratch/tools-before.json" > "$root/tooling.json"
    [[ $(grep -o "\"0\.1\.0-[0-9a-f]*\"" "$root/tooling.json" | wc -l) == "$n" ]] || fail 'history fixture not written'
    if [[ $n == 4096 ]]; then
        "$core" tooling "$root" show > /dev/null || fail '4096 tool history entries refused'
    else
        rejects tooling_state "$core" tooling "$root" show
    fi
done
cp -- "$scratch/tools-before.json" "$root/tooling.json"
owned=$root/tools/$id/.owned.json
cp -- "$owned" "$scratch/owned-before.json"
for keep in 4 3; do
    awk -v keep="$keep" '/"files":\{/ { infiles = 1; print; next }
        infiles && /^    "/ { if (++seen > keep) { skip = 1 } else { skip = 0 } }
        infiles && /^  \}/ { infiles = 0; skip = 0 }
        !skip { print }' "$scratch/owned-before.json" | sed -z 's/},\n  }/}\n  }/' > "$owned"
    if [[ $keep == 4 ]]; then
        "$core" tooling "$root" run "$id" -- lease > /dev/null || { cat "$owned" >&2; fail 'a four-file inventory was refused'; }
    else
        rejects tooling_integrity "$core" tooling "$root" run "$id" -- lease
        grep -Fq 'inventory is incomplete' "$scratch/error" || fail 'three-file inventory refused for another reason'
    fi
done
cp -- "$scratch/owned-before.json" "$owned"
lease_fd=$("$core" tooling "$root" run "$id" -- lease)
[[ $lease_fd =~ ^[0-9]+$ && $lease_fd -ge 10 ]] || fail "tool lease on descriptor $lease_fd"
"$core" with-lock "$root" existing -- bash -c '[[ $TM_LOCK_FD -ge 10 ]]' || fail 'maintenance lease below descriptor 10'
for inherited in 2 3; do
    if env TM_TOOL_FD=$inherited TM_TOOL_ROOT="$root" TM_TOOL_ID="$id" "$core" with-lock "$root" existing -- \
        "$core" tooling "$root" uninstall > "$scratch/out" 2> "$scratch/error" 3< /dev/null; then
        fail "inherited lease $inherited accepted"
    fi
    if [[ $inherited == 2 ]]; then
        grep -Fq ': tooling_lease: Inherited tooling lease is invalid.' "$scratch/error" || { cat "$scratch/error" >&2; fail 'descriptor 2 not refused as invalid'; }
    else
        grep -Fq ': tooling_lease: Inherited tooling lease no longer matches' "$scratch/error" || { cat "$scratch/error" >&2; fail 'descriptor 3 not checked against the lease'; }
    fi
done
[[ -d $root/tools/$id ]] || fail 'refused uninstall changed the installation'
pass 'tool history up to 4096 entries, inventories from four files, leases at descriptor 10 or above and never below 3'

printf '%s tooling regression groups passed\n' "$count"
