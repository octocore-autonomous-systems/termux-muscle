#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
if [[ ${1:-} == --candidate ]]; then
    core=$2 root=$3 version=$4
    id=$("$core" state "$root" candidate "$version")
    release=$root/releases/$id
    mkdir -- "$release/lib"
    printf 'binary version %s\n' "$version" > "$release/claude"
    printf 'loader\n' > "$release/lib/ld-musl-aarch64.so.1"
    binary=$("$core" sha256 "$release/claude")
    loader=$("$core" sha256 "$release/lib/ld-musl-aarch64.so.1")
    printf '{"schema":1,"backend":"unmodified-musl-proot","version":"%s","claude":{"binary_sha256":"%s"},"musl":{"loader_sha256":"%s"}}\n' "$version" "$binary" "$loader" > "$release/payload.json"
    printf '{"status":"PASS","version":"%s"}\n' "$version" > "$release/test-acceptance.json"
    "$core" state "$root" validate "$id" "$release/test-acceptance.json"
    [[ ${5:-} != activate ]] || "$core" state "$root" activate "$id"
    printf '%s\n' "$id"
    exit
fi
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
core=$(realpath -- "${TM_CORE:-$repo/build/tm-core}")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tm-state-test.XXXXXXXX")
holder=
cleanup_test() { [[ ! $holder ]] || kill "$holder" 2>/dev/null || :; chmod -R u+rwX "$scratch" 2>/dev/null || :; rm -rf -- "$scratch"; }
trap cleanup_test EXIT
root=$scratch/install
count=0
pass() { printf 'PASS state: %s\n' "$1"; count=$((count + 1)); }
fail() { printf 'FAIL state: %s\n' "$1" >&2; exit 1; }
rejects() {
    local expected=$1; shift
    if "$@" > "$scratch/out" 2> "$scratch/error"; then fail "accepted $expected"; fi
    grep -Fq ": $expected:" "$scratch/error" || { cat "$scratch/error" >&2; fail "wrong failure for $expected"; }
}
locked() { "$core" with-lock "$root" existing -- "$core" state "$root" "$@"; }
new_release() { "$core" with-lock "$root" existing -- bash "$repo/tests/test_state.sh" --candidate "$core" "$root" "$1" "${2:-}"; }

"$core" with-lock "$root" create -- "$core" state "$root" show > "$scratch/initial.json"
[[ $("$core" json-get "$scratch/initial.json" current) == null ]] || fail 'initial current'
[[ $("$core" state "$root" versions) == 'No Claude Code release is active; run termux-muscle install.' ]] || fail 'versions view without a release'
[[ $(stat -c %a "$root/installation.json") == 600 ]] || fail 'identity permissions'
rejects lock_required "$core" state "$root" candidate 1.0.0
pass 'private initialization and explicit mutation lock boundary'

mkdir "$scratch/foreign"
printf 'do not truncate\n' > "$scratch/foreign/.lock"
cp "$scratch/foreign/.lock" "$scratch/foreign-before"
rejects invalid_json "$core" with-lock "$scratch/foreign" create -- true
cmp "$scratch/foreign/.lock" "$scratch/foreign-before" || fail 'foreign lock changed'
printf 'valuable\n' > "$scratch/foreign/data"
rejects foreign_root "$core" with-lock "$scratch/foreign" create -- true
[[ $(cat "$scratch/foreign/data") == valuable ]] || fail 'foreign files changed'
pass 'foreign installation and lock bytes are preserved before mutation'

"$core" with-lock "$root" existing -- bash -c 'printf ready > "$1"; exec sleep 30' _ "$scratch/ready" &
holder=$!
# Wait up to 1 s (100 checks, 10 ms apart) for the lock holder.
holder_checks=100 holder_interval=0.01
for ((i = 0; i < holder_checks; i++)); do [[ -f $scratch/ready ]] && break; sleep "$holder_interval"; done
[[ -f $scratch/ready ]] || fail 'lock holder did not start'
rejects busy "$core" with-lock "$root" existing -- true
kill -KILL "$holder"; wait "$holder" 2>/dev/null || :; holder=
"$core" with-lock "$root" existing -- true
pass 'concurrent mutation is rejected and SIGKILL releases the kernel lock'

a=$(new_release 1.0.0 activate)
b=$(new_release 1.0.1 activate)
[[ $("$core" state "$root" current) == "$b" ]] || fail 'new current'
[[ $("$core" json-get "$root/state.json" previous) == "$a" ]] || fail 'previous retained'
locked rollback
[[ $("$core" state "$root" current) == "$a" ]] || fail 'offline rollback'
locked rollback
[[ $("$core" state "$root" current) == "$b" ]] || fail 'rollback toggle'
pass 'atomic promotion and offline rollback retain both validated releases'

c=$(new_release 1.0.2)
cp "$root/state.json" "$scratch/state-before"
printf corrupt >> "$root/releases/$c/claude"
rejects integrity_failed "$core" with-lock "$root" existing -- "$core" state "$root" activate "$c"
cmp "$root/state.json" "$scratch/state-before" || fail 'failed promotion changed state'
printf corrupt >> "$root/releases/$a/lib/ld-musl-aarch64.so.1"
rejects integrity_failed "$core" with-lock "$root" existing -- "$core" state "$root" rollback
cmp "$root/state.json" "$scratch/state-before" || fail 'failed rollback changed state'
pass 'corrupt update or rollback preserves the complete active state record'

locked cleanup 2 --dry-run > "$scratch/dry.json"
[[ -d $root/releases/$c ]] || fail 'dry run deleted candidate'
locked cleanup 2 > "$scratch/deleted.json"
[[ ! -e $root/releases/$c && -d $root/releases/$a && -d $root/releases/$b ]] || fail 'retention boundary'
rejects invalid_retention "$core" with-lock "$root" existing -- "$core" state "$root" cleanup 1
pass 'bounded cleanup removes only inactive owned candidates and honors dry run'

d=$(new_release 1.0.3)
original=$root/releases/$d
tombstone=$root/releases/.deleting-$d
dev=$(stat -c %d "$original"); inode=$(stat -c %i "$original")
identity=$("$core" json-get "$root/installation.json" id)
generation=$("$core" json-get "$root/state.json" generation)
printf '{"schema":1,"installation_id":"%s","generation":%s,"current":"%s","previous":"%s","history":["%s","%s"],"deletions":[{"id":"%s","device":%s,"inode":%s}]}\n' "$identity" "$generation" "$b" "$a" "$b" "$a" "$d" "$dev" "$inode" > "$root/state.json"
mv -- "$original" "$tombstone"
rm -- "$tombstone/.owned.json" "$tombstone/.lease" "$tombstone/payload.json"
locked cleanup > "$scratch/recovered.json"
[[ ! -e $tombstone ]] || fail 'partial deletion not recovered'
[[ $("$core" json-get "$root/state.json" deletions) == '[]' ]] || fail 'deletion journal not cleared'
pass 'inode journal recovers a partially deleted release after ownership files are gone'

e=$(new_release 1.0.4)
original=$root/releases/$e
tombstone=$root/releases/.deleting-$e
dev=$(stat -c %d "$original"); inode=$(stat -c %i "$original")
printf '{"schema":1,"installation_id":"%s","generation":%s,"current":"%s","previous":"%s","history":["%s","%s"],"deletions":[{"id":"%s","device":%s,"inode":%s}]}\n' "$identity" "$generation" "$b" "$a" "$b" "$a" "$e" "$dev" "$inode" > "$root/state.json"
mv "$original" "$scratch/retained-original"
mkdir "$tombstone"; printf valuable > "$tombstone/foreign"
rejects cleanup_conflict "$core" with-lock "$root" existing -- "$core" state "$root" cleanup
[[ $(cat "$tombstone/foreign") == valuable ]] || fail 'replacement inode was deleted'
pass 'recovery preserves a foreign replacement at the journaled deletion path'

restart=$scratch/restart
mkdir "$restart"
printf '{"schema":1,"owner":"termux-muscle","installation_id":"11111111-2222-4333-a444-555555555555","phase":"initializing"}\n' > "$restart/.lock"
printf '{partial' > "$restart/.installation.json-0123456789abcdef01234567.tmp"
"$core" with-lock "$restart" create -- true
[[ $("$core" json-get "$restart/installation.json" id) == 11111111-2222-4333-a444-555555555555 ]] || fail 'initialization identity changed'
[[ ! -e $restart/.installation.json-0123456789abcdef01234567.tmp ]] || fail 'initial draft not recovered'
pass 'interrupted identity publication recovers the same journaled installation'

# Generated names, written out independently of src/state.c: a version 4 UUID
# with variant a, and release IDs of the version and 12 hex digits.
[[ $identity =~ ^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-a[0-9a-f]{3}-[0-9a-f]{12}$ ]] || fail 'identity form'
[[ $d =~ ^1\.0\.3-[0-9a-f]{12}$ && $e =~ ^1\.0\.4-[0-9a-f]{12}$ ]] || fail 'release ID form'
for id in 11111111-2222-4333-a444-55555555555 11111111-2222-4333-a444-5555555555555 \
    111111112-222-4333-a444-555555555555 11111111-2222-4333-a444-55555555555G; do
    shifted=$scratch/identity-${#id}-${id:8:1}-${id: -1}
    mkdir "$shifted"
    "$core" with-lock "$shifted" create -- true
    printf '{"schema":1,"id":"%s","owner":"termux-muscle"}\n' "$id" > "$shifted/installation.json"
    rejects invalid_state "$core" with-lock "$shifted" existing -- true
done
# Only tm_atomic_write's staged identity, .installation.json- with 24 hex
# digits and .tmp, may share a new root with the lock.
for draft in .installation.json-0123456789abcdef0123456.tmp .installation.json-0123456789abcdef012345678.tmp \
    .installation.json-0123456789abcdef01234567.tmq; do
    foreign=$scratch/draft-${#draft}-${draft: -1}
    mkdir "$foreign"
    printf '{partial' > "$foreign/$draft"
    rejects foreign_root "$core" with-lock "$foreign" create -- true
    [[ -e "$foreign/$draft" && ! -e "$foreign/installation.json" ]] || fail "foreign draft $draft changed"
done
pass 'identity and release IDs keep their forms; malformed identities and drafts are refused'

linkroot=$scratch/linkroot
ln -s "$restart" "$linkroot"
rejects unsafe_root "$core" with-lock "$linkroot/" create -- true
cp "$restart/state.json" "$scratch/valid-state"
printf '{"schema":1,"installation_id":"11111111-2222-4333-a444-555555555555","generation":0,"current":"../../escape","previous":null,"history":[]}\n' > "$restart/state.json"
rejects invalid_state "$core" state "$restart" show
pass 'symlink roots and traversal identifiers cannot become managed releases'
# Limits written out here independently of src/state.c: a root at least three
# directories below /, 10000 history entries, retention 2 (default) to 10000,
# lock descriptors from 3 and kept at 10 or above, trees 32 directories deep.
rejects unsafe_root "$core" root-check /proc/termux-muscle-limit
[[ $("$core" root-check /proc/sys/termux-muscle-limit) == /proc/sys/termux-muscle-limit ]] || fail 'three-level root refused'
root=$scratch/limits/install
"$core" with-lock "$root" create -- true
a=$(new_release 2.0.0 activate); b=$(new_release 2.0.1 activate); c=$(new_release 2.0.2 activate)
cp "$root/state.json" "$scratch/limits-state"
for n in 10000 10001; do
    awk -v n="$n" -v id="$a" '/"history":\[/ { printf "  \"history\":["; for (i = 0; i < n; i++) printf "%s\"%s\"", i ? "," : "", id; print "],"; skip = !/\]/; next }
        skip { if (/\]/) skip = 0; next } { print }' "$scratch/limits-state" > "$root/state.json"
    [[ $(grep -o "\"$a\"" "$root/state.json" | wc -l) == "$n" ]] || fail 'history fixture not written'
    if [[ $n == 10000 ]]; then
        "$core" state "$root" show > /dev/null || fail '10000 history entries refused'
    else
        rejects invalid_state "$core" state "$root" show
        grep -Fq 'Release history exceeds its limit.' "$scratch/error" || fail 'history limit message'
    fi
done
cp "$scratch/limits-state" "$root/state.json"
rejects lock_required env TM_LOCK_FD=2 TM_LOCK_ROOT="$root" "$core" state "$root" candidate 2.0.3
grep -Fq 'Maintenance lock descriptor is invalid.' "$scratch/error" || fail 'descriptor 2 accepted as a lock'
rejects lock_required env TM_LOCK_FD=3 TM_LOCK_ROOT="$root" "$core" state "$root" candidate 2.0.3 3< /dev/null
grep -Fq 'Maintenance lock descriptor is invalid.' "$scratch/error" && fail 'descriptor 3 refused by number'
"$core" with-lock "$root" existing -- bash -c '[[ $TM_LOCK_FD -ge 10 ]]' || fail 'maintenance lock kept below descriptor 10'
locked cleanup 10000 --dry-run > /dev/null || fail 'retention 10000 refused'
rejects invalid_retention "$core" with-lock "$root" existing -- "$core" state "$root" cleanup 10001
mkdir -p "$root/releases/$a/$(printf 'd/%.0s' $(seq 32))"
locked cleanup 3 > /dev/null
[[ -d $root/releases/$a ]] || fail 'retention 3 removed the third release'
locked cleanup > /dev/null
[[ ! -e $root/releases/$a && -d $root/releases/$b && -d $root/releases/$c ]] || fail 'default retention is not current and previous'
d=$(new_release 2.0.3 activate)
mkdir -p "$root/releases/$b/$(printf 'd/%.0s' $(seq 33))"
rejects cleanup_failed "$core" with-lock "$root" existing -- "$core" state "$root" cleanup
grep -Fq 'nesting limit' "$scratch/error" || fail 'deep tree refused for another reason'
pass 'root depth, history, retention, lock descriptors and removal depth keep their limits'
printf '%s state regression groups passed\n' "$count"
