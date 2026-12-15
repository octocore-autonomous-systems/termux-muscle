#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
umask 077
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
core=$(realpath -- "${TM_CORE:-$repo/build/tm-core}")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tm-links-test.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

# A tiny test-only JSON editor synthesizes interrupted disk states. Production
# metadata is never sourced/evaluated and the mandatory suite needs no Python.
cat > "$scratch/fixture.c" <<'C'
#define _GNU_SOURCE 1
#include <json-c/json.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <sys/stat.h>
#include <unistd.h>
/* Scratch paths below are PATH_MAX bytes, a path's capacity. */
/* The editor's own statuses, one per setup step, so a broken fixture names the
 * step that failed. Any of them stops the test under set -e; the checks after
 * compilation write the numbers out. 64 is a usage error, as in sysexits. */
enum failure {
    BAD_USAGE = 64,
    MISSING_FIELD = 80,
    STAGE_NO_PARENT = 81,
    STAGE_CREATE_FAILED = 82,
    STAGE_STAT_FAILED = 83,
    STAGE_RECORD_FAILED = 84,
    INDEX_UNREADABLE = 85,
    BACKUP_WRITE_FAILED = 86,
    UNKNOWN_OPERATION = 87,
    PENDING_WRITE_FAILED = 88,
    INDEX_WRITE_FAILED = 89,
    LEGACY_WRITE_FAILED = 90,
    INSTALLED_WRITE_FAILED = 91,
};
enum argument { OPERATION = 1, ROOT, COMMAND, ARGUMENT_COUNT };
static json_object *field(json_object *j, const char *key) {
    json_object *value = NULL;
    if (!json_object_object_get_ex(j, key, &value)) exit(MISSING_FIELD);
    return value;
}
int main(int argc, char **argv) {
    if (argc != ARGUMENT_COUNT) return BAD_USAGE;
    char index_path[PATH_MAX], pending_path[PATH_MAX];
    snprintf(index_path, sizeof index_path, "%s/links.json", argv[ROOT]);
    snprintf(pending_path, sizeof pending_path, "%s/links-pending.json", argv[ROOT]);
    if (!strcmp(argv[OPERATION], "stage")) {
        json_object *operation = json_object_from_file(pending_path);
        char staged[PATH_MAX], *parent = strdup(argv[COMMAND]);
        char *slash = strrchr(parent, '/'); if (!slash) return STAGE_NO_PARENT; *slash = 0;
        const char *name = getenv("TM_TEST_STAGED_NAME");
        if (!name) name = ".tm-link-0123456789abcdef01234567.tmp";
        snprintf(staged, sizeof staged, "%s/%s", parent, name);
        FILE *file = fopen(staged, "w"); if (!file) return STAGE_CREATE_FAILED;
        fputs("partial original command", file); fclose(file);
        struct stat info; if (lstat(staged, &info)) return STAGE_STAT_FAILED;
        json_object_object_add(operation, "temporary", json_object_new_string(name));
        json_object_object_add(operation, "temporary_device", json_object_new_int64(info.st_dev));
        json_object_object_add(operation, "temporary_inode", json_object_new_int64(info.st_ino));
        int result = json_object_to_file_ext(pending_path, operation, JSON_C_TO_STRING_PRETTY);
        json_object_put(operation); free(parent); return result ? STAGE_RECORD_FAILED : 0;
    }
    json_object *index = json_object_from_file(index_path);
    if (!index) return INDEX_UNREADABLE;
    json_object *entries = field(index, "entries"), *entry = field(entries, argv[COMMAND]);
    if (!strcmp(argv[OPERATION], "backup")) {
        puts(json_object_get_string(field(entry, "backup"))); json_object_put(index); return 0;
    }
    if (!strcmp(argv[OPERATION], "bad-backup")) {
        const char *name = getenv("TM_TEST_BACKUP_NAME");
        json_object_object_add(entry, "backup", json_object_new_string(name ? name : "../../unrelated.bin"));
        int result = json_object_to_file_ext(index_path, index, JSON_C_TO_STRING_PRETTY);
        json_object_put(index); return result ? BACKUP_WRITE_FAILED : 0;
    }
    if (!strcmp(argv[OPERATION], "legacy-manual")) {
        json_object_object_del(entry, "installed");
        int result = json_object_to_file_ext(index_path, index, JSON_C_TO_STRING_PRETTY);
        json_object_put(index); return result ? LEGACY_WRITE_FAILED : 0;
    }
    if (!strcmp(argv[OPERATION], "bad-installed")) {
        json_object_object_add(field(entry, "installed"), "mode", json_object_new_int(0600));
        int result = json_object_to_file_ext(index_path, index, JSON_C_TO_STRING_PRETTY);
        json_object_put(index); return result ? INSTALLED_WRITE_FAILED : 0;
    }
    int restore = !strcmp(argv[OPERATION], "pending-restore");
    int update = !strcmp(argv[OPERATION], "pending-update");
    if (!restore && !update && strcmp(argv[OPERATION], "pending-install")) return UNKNOWN_OPERATION;
    json_object *operation = json_object_new_object(), *link = json_object_new_object();
    json_object_object_add(link, "kind", json_object_new_string("symlink"));
    json_object_object_add(link, "target", json_object_get(field(entry, "target")));
    json_object *installed = NULL;
    if (json_object_object_get_ex(entry, "installed", &installed)) {
        json_object_put(link); link = json_object_get(installed);
    }
    json_object_object_add(operation, "schema", json_object_new_int(1));
    json_object_object_add(operation, "installation_id", json_object_get(field(index, "installation_id")));
    json_object_object_add(operation, "action", json_object_new_string(restore ? "restore" : "install"));
    json_object_object_add(operation, "entry", json_object_get(entry));
    json_object_object_add(operation, "before", json_object_get(restore ? link : field(entry, "original")));
    json_object_object_add(operation, "after", json_object_get(restore ? field(entry, "original") : link));
    if (update) {
        char old_path[PATH_MAX];
        snprintf(old_path, sizeof old_path, "%s/test-old-links.json", argv[ROOT]);
        json_object *old_index = json_object_from_file(old_path);
        json_object *old_entry = field(field(old_index, "entries"), argv[COMMAND]);
        json_object_object_add(operation, "before", json_object_get(field(old_entry, "installed")));
        json_object_put(index); index = old_index;
    }
    if (json_object_to_file_ext(pending_path, operation, JSON_C_TO_STRING_PRETTY)) return PENDING_WRITE_FAILED;
    if (!restore && !update) json_object_object_del(entries, argv[COMMAND]);
    int result = json_object_to_file_ext(index_path, index, JSON_C_TO_STRING_PRETTY);
    json_object_put(operation); json_object_put(link); json_object_put(index);
    return result ? INDEX_WRITE_FAILED : 0;
}
C
# shellcheck disable=SC2046 # pkg-config deliberately supplies compiler arguments.
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror $(pkg-config --cflags json-c) \
    "$scratch/fixture.c" $(pkg-config --libs json-c) -o "$scratch/fixture"

count=0
pass() { printf 'PASS links: %s\n' "$1"; count=$((count + 1)); }
fail() { printf 'FAIL links: %s\n' "$1" >&2; exit 1; }
new_case() {
    root="$scratch/$1 installation"
    commands="$scratch/$1 commands"
    mkdir -p -- "$commands"
    # shellcheck disable=SC2016 # The child Bash expands its own positional argument.
    "$core" with-lock "$root" create -- bash -c 'printf "#!/bin/sh\nexit 0\n" > "$1/bin/launcher"; chmod 700 "$1/bin/launcher"' fixture "$root"
    target="$root/bin/launcher"
    command_path="$commands/claude"
}
links() { "$core" with-lock "$root" existing -- "$core" links "$root" "$@"; }
rejects() {
    local code=$1; shift
    if "$@" > "$scratch/rejected.out" 2> "$scratch/rejected.err"; then fail "expected rejection: $code"; fi
    grep -Fq -- ": $code:" "$scratch/rejected.err" || { cat "$scratch/rejected.err" >&2; fail "wrong category: $code"; }
}
original_file() { printf 'original launcher\n' > "$command_path"; chmod 751 "$command_path"; }
published_file() { original_file; links install "$command_path" "$target" --replace >/dev/null; }
restore_fixture_bytes() {
    rm -- "$command_path"
    printf 'original launcher\n' > "$command_path"; chmod 751 "$command_path"
}

# The editor's own failures, written out here. A read-only index or a directory
# in place of the pending record makes a write fail.
helper_fails() {
    local expected=$1 message=$2; shift 2
    local status=0; "$scratch/fixture" "$@" > /dev/null 2>&1 || status=$?
    [[ $status == "$expected" ]] || fail "$message (status $status)"
}
helper="$scratch/helper root"
mkdir -- "$helper"
helper_fails 64 'editor accepted a missing operand' backup "$helper"
helper_fails 85 'editor read an absent index' backup "$helper" /commands/claude
helper_fails 81 'editor staged a command without a directory' stage "$helper" claude
helper_fails 82 'editor staged into an absent directory' stage "$helper" "$scratch/absent directory/claude"
printf '{"installation_id":"fixture","entries":{"/commands/claude":{"target":"/t","original":{"kind":"absent"},"installed":{"kind":"symlink"},"backup":"b"}}}\n' > "$helper/links.json"
helper_fails 80 'editor found an absent entry' backup "$helper" /commands/other
helper_fails 87 'editor accepted an unknown operation' unknown "$helper" /commands/claude
[[ $("$scratch/fixture" backup "$helper" /commands/claude) == b ]] || fail 'editor did not read a synthetic entry'
mkdir -- "$helper/links-pending.json"
helper_fails 88 'editor wrote a pending record over a directory' pending-restore "$helper" /commands/claude
rmdir -- "$helper/links-pending.json"
# File modes do not stop root, so these run only for an ordinary user.
if ((EUID != 0)); then
    chmod 400 "$helper/links.json"
    helper_fails 86 'editor wrote a read-only index (backup)' bad-backup "$helper" /commands/claude
    helper_fails 90 'editor wrote a read-only index (legacy)' legacy-manual "$helper" /commands/claude
    helper_fails 91 'editor wrote a read-only index (installed)' bad-installed "$helper" /commands/claude
    helper_fails 89 'editor wrote a read-only index (pending)' pending-install "$helper" /commands/claude
    [[ -s $helper/links-pending.json ]] || fail 'editor did not write the pending record before the index'
    chmod 400 "$helper/links-pending.json"
    helper_fails 84 'editor wrote a read-only pending record (stage)' stage "$helper" "$helper/claude"
    [[ -f $helper/.tm-link-0123456789abcdef01234567.tmp ]] || fail 'editor did not stage its temporary file'
fi
pass 'test JSON editor reports each failed setup step with its own status'

new_case regular
original_file
rejects link_conflict links install "$command_path" "$target"
[[ ! -L $command_path && $(cat "$command_path") == 'original launcher' ]] || fail 'foreign file changed'
[[ $(links install "$command_path" "$target" --replace) == installed ]] || fail 'replace result'
backup=$("$scratch/fixture" backup "$root" "$command_path")
[[ $(stat -c %a "$root/backups/$backup") == 600 ]] || fail 'private backup permissions'
[[ $(links restore "$command_path") == restored ]] || fail 'restore result'
[[ ! -L $command_path && $(cat "$command_path") == 'original launcher' && $(stat -c %a "$command_path") == 751 ]] || fail 'original bytes or mode lost'
[[ ! -e $root/backups/$backup && ! -e $root/links-pending.json ]] || fail 'completed restoration retained its redundant backup'
pass 'foreign file opt-in replacement restores bytes/mode and retires its private backup'

for literal in ../absent /an/absent/absolute/target; do
    new_case "symlink-$count"
    ln -s -- "$literal" "$command_path"
    links install "$command_path" "$target" --replace >/dev/null
    links restore "$command_path" >/dev/null
    [[ $(readlink "$command_path") == "$literal" ]] || fail 'literal symlink target changed'
    pass 'relative or dangling symlink restores its exact literal target'
done

new_case missing
links install "$command_path" "$target" >/dev/null
links restore "$command_path" >/dev/null
[[ ! -e $command_path && ! -L $command_path ]] || fail 'new owned link not removed'
pass 'uninstall removes only a newly owned command entry'

new_case npm
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
rm -- "$command_path"; ln -s -- ../npm/new-claude "$command_path"
[[ $(links restore "$command_path") == foreign_change_preserved ]] || fail 'npm drift result'
[[ $(readlink "$command_path") == ../npm/new-claude ]] || fail 'npm replacement overwritten'
[[ $(cat "$root/backups/$backup") == 'original launcher' ]] || fail 'npm drift lost original backup'
"$core" links "$root" status > "$scratch/status"
grep -Eq '"owned"[[:space:]]*:[[:space:]]*false' "$scratch/status" || fail 'drift status'
pass 'later npm launcher replacement is preserved and reported'

new_case repeated
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
[[ $(links install "$command_path" "$target") == unchanged ]] || fail 'idempotent install'
rm -- "$command_path"
links install "$command_path" "$target" >/dev/null
[[ $("$scratch/fixture" backup "$root" "$command_path") == "$backup" ]] || fail 'repair lost original backup'
links restore "$command_path" >/dev/null
[[ $(cat "$command_path") == 'original launcher' ]] || fail 'repair lost original bytes'
pass 'repeat install and missing-link repair preserve the restoration record'

new_case hostile
command_path="$commands/claude '\$(false) * line"$'\n''break'
published_file
links restore "$command_path" >/dev/null
[[ $(cat "$command_path") == 'original launcher' ]] || fail 'hostile filename restoration'
pass 'quotes, shell metacharacters and newlines in paths remain literal'

new_case special
mkdir -- "$command_path"; printf keep > "$command_path/work"
rejects link_conflict links install "$command_path" "$target" --replace
[[ $(cat "$command_path/work") == keep ]] || fail 'directory overwritten'
rejects invalid_link_target links install "$target" "$target" --replace
outside="$scratch/outside launcher"; printf '#!/bin/sh\n' > "$outside"; chmod 700 "$outside"
rejects invalid_link_target links install "$commands/other" "$outside"
pass 'directories, self-links and targets outside root/bin are rejected'

new_case corrupt
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
printf corruption > "$root/backups/$backup"
rejects backup_invalid links restore "$command_path"
[[ $(readlink "$command_path") == "$target" ]] || fail 'corrupt backup replaced the active link'
pass 'corrupted backup cannot replace the owned launcher'

new_case traversal
published_file
"$scratch/fixture" bad-backup "$root" "$command_path"
rejects invalid_state links restore "$command_path"
[[ $(readlink "$command_path") == "$target" ]] || fail 'unsafe backup record changed command'
pass 'backup metadata cannot escape private backup storage'

# A backup is named with 24 lowercase hex digits and .bin (28 characters).
# The lengths are written out here, independently of src/links.c.
new_case backupnames
published_file
[[ $("$scratch/fixture" backup "$root" "$command_path") =~ ^[0-9a-f]{24}\.bin$ ]] || fail 'backup name form'
for name in 0123456789abcdef0123456.bin 0123456789abcdef012345678.bin 0123456789ABCDEF01234567.bin \
    0123456789abcdef01234567.bak; do
    TM_TEST_BACKUP_NAME=$name "$scratch/fixture" bad-backup "$root" "$command_path"
    rejects invalid_state links restore "$command_path"
    [[ $(readlink "$command_path") == "$target" ]] || fail "malformed backup name $name changed command"
done
pass 'backup names round-trip as 24 hex digits and .bin; other lengths, cases and suffixes are refused'

new_case backupsymlink
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
mv -- "$root/backups/$backup" "$scratch/saved backup"
ln -s -- "$scratch/saved backup" "$root/backups/$backup"
rejects unsafe_path links restore "$command_path"
[[ $(readlink "$command_path") == "$target" ]] || fail 'symlink backup changed command'
pass 'backup symlinks are rejected without replacing the launcher'

new_case beforepublish
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
"$scratch/fixture" pending-install "$root" "$command_path"
restore_fixture_bytes
[[ $(links recover) == not_applied ]] || fail 'before-publication recovery'
[[ ! -e $root/links-pending.json && $(cat "$command_path") == 'original launcher' ]] || fail 'before-publication recovery mutated original'
[[ ! -e $root/backups/$backup ]] || fail 'abandoned installation retained an unnecessary backup'
pass 'interruption before publication preserves the original and retires its unneeded backup'

new_case afterpublish
published_file
"$scratch/fixture" pending-install "$root" "$command_path"
[[ $(links recover) == committed ]] || fail 'after-publication recovery'
links restore "$command_path" >/dev/null
[[ $(cat "$command_path") == 'original launcher' ]] || fail 'recovered index lost restoration'
pass 'interruption after publication completes ownership bookkeeping'

new_case driftrecovery
published_file
"$scratch/fixture" pending-install "$root" "$command_path"
rm -- "$command_path"; printf 'newer independent edit' > "$command_path"
[[ $(links recover) == foreign_change_preserved ]] || fail 'interrupted drift recovery'
[[ $(cat "$command_path") == 'newer independent edit' ]] || fail 'drift recovery overwrote command'
shopt -s nullglob; archives=("$root"/backups/link-conflict-*.json); shopt -u nullglob
[[ ${#archives[@]} -eq 1 ]] || fail 'missing conflict evidence'
pass 'interrupted independent edits are preserved with conflict evidence'

new_case staging
published_file
"$scratch/fixture" pending-install "$root" "$command_path"
restore_fixture_bytes
"$scratch/fixture" stage "$root" "$command_path"
[[ $(links recover) == not_applied ]] || fail 'partial staging recovery'
[[ ! -e "$commands/.tm-link-0123456789abcdef01234567.tmp" ]] || fail 'owned partial staging was not removed'
pass 'journaled partial staging is removed by recorded inode identity'

# A staging name is .tm-link-, 24 lowercase hex digits and .tmp (37 characters).
for name in .tm-link-0123456789abcdef0123456.tmp .tm-link-0123456789abcdef012345678.tmp \
    .tm-link-0123456789abcdef0123456g.tmp .tm-lnk-0123456789abcdef01234567.tmp; do
    new_case "staging-${#name}-${name:9:4}"
    published_file
    "$scratch/fixture" pending-install "$root" "$command_path"
    restore_fixture_bytes
    TM_TEST_STAGED_NAME=$name "$scratch/fixture" stage "$root" "$command_path"
    rejects invalid_state links recover
    [[ -e "$commands/$name" ]] || fail "malformed staging name $name was removed"
done
pass 'pending staging names with the wrong length, digits or prefix are refused and kept'

new_case stagingreplacement
published_file
"$scratch/fixture" pending-install "$root" "$command_path"
restore_fixture_bytes
"$scratch/fixture" stage "$root" "$command_path"
staged="$commands/.tm-link-0123456789abcdef01234567.tmp"
mv -- "$staged" "$scratch/retained staging inode"
printf 'foreign staging replacement' > "$staged"
[[ $(links recover) == foreign_change_preserved ]] || fail 'staging replacement result'
[[ $(cat "$staged") == 'foreign staging replacement' ]] || fail 'replacement staging inode deleted'
pass 'a replacement staging inode is preserved rather than cleaned'

new_case afterrestore
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
"$scratch/fixture" pending-restore "$root" "$command_path"
restore_fixture_bytes
[[ $(links recover) == committed ]] || fail 'restore-after-publication recovery'
[[ $(links restore "$command_path") == not_owned ]] || fail 'restored entry still owned'
[[ ! -e $root/backups/$backup ]] || fail 'restoration replay retained a completed backup'
pass 'interrupted restoration removes only completed ownership records'

new_case afterbackupretired
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
"$scratch/fixture" pending-restore "$root" "$command_path"
restore_fixture_bytes
rm -- "$root/backups/$backup"
[[ $(links recover) == committed ]] || fail 'replay after backup unlink'
[[ ! -e $root/links-pending.json && $(cat "$command_path") == 'original launcher' ]] || fail 'backup retirement replay changed restored original'
pass 'restoration recovery tolerates a crash after completed backup retirement'

new_case changedretiredbackup
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
"$scratch/fixture" pending-restore "$root" "$command_path"
restore_fixture_bytes
printf 'independent backup edit' > "$root/backups/$backup"
[[ $(links recover) == foreign_change_preserved ]] || fail 'changed retirement backup was not reported'
[[ $(cat "$root/backups/$backup") == 'independent backup edit' && $(cat "$command_path") == 'original launcher' ]] || fail 'changed backup or restored command lost'
shopt -s nullglob; archives=("$root"/backups/link-conflict-*.json); shopt -u nullglob
[[ ${#archives[@]} == 1 ]] || fail 'changed retirement backup lacks recovery evidence'
pass 'a changed backup after restoration is preserved with conflict evidence'

new_case conflictbackup
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
"$scratch/fixture" pending-install "$root" "$command_path"
"$scratch/fixture" stage "$root" "$command_path"
staged="$commands/.tm-link-0123456789abcdef01234567.tmp"
mv -- "$staged" "$scratch/conflict staging inode"
printf 'foreign staging replacement' > "$staged"
[[ $(links recover) == foreign_change_preserved ]] || fail 'conflict fixture did not archive evidence'
links restore "$command_path" >/dev/null
[[ $(cat "$command_path") == 'original launcher' && $(cat "$root/backups/$backup") == 'original launcher' ]] || fail 'completed restore removed archived recovery backup'
shopt -s nullglob; archives=("$root"/backups/link-conflict-*.json); shopt -u nullglob
[[ ${#archives[@]} == 1 && $(cat "$staged") == 'foreign staging replacement' ]] || fail 'conflict evidence was discarded'
pass 'successful later restoration retains backups needed by archived conflicts'

new_case unrelatedbackup
published_file
backup=$("$scratch/fixture" backup "$root" "$command_path")
printf 'independent file' > "$root/backups/user-note.txt"
links restore "$command_path" >/dev/null
[[ ! -e $root/backups/$backup && $(cat "$root/backups/user-note.txt") == 'independent file' ]] || fail 'retirement swept unrelated backup storage'
pass 'backup retirement targets only the completed operation and preserves unrelated files'

new_case restoreall
original_file
links install "$command_path" "$target" --replace >/dev/null
links install "$commands/second" "$target" >/dev/null
links restore-all > "$scratch/restored-all"
[[ $(cat "$command_path") == 'original launcher' && ! -L $commands/second ]] || fail 'restore-all behavior'
pass 'restore-all restores originals and removes newly created aliases'

# Manuals are copied as owned regular files so mandoc can index them. Updating
# a tool refreshes only matching owned bytes, retaining the original backup.
manual_fixture() {
    local id=$1 contents=$2
    mkdir -p -- "$root/tools/$id/docs/man"
    printf '%s\n' "$contents" > "$root/tools/$id/docs/man/termux-muscle.1"
    chmod 600 "$root/tools/$id/docs/man/termux-muscle.1"
    ln -s -- "$id" "$root/tools/.manual-next"
    mv -T -- "$root/tools/.manual-next" "$root/tools/current"
    manual_target="$root/tools/current/docs/man/termux-muscle.1"
    manual_path="$commands/termux-muscle.1"
}
new_case manual
manual_fixture 0.1.0-aaaaaaaaaaaa 'manual version one'
[[ $(links install-manual "$manual_path" "$manual_target") == installed ]] || fail 'manual was not installed'
[[ ! -L $manual_path && $(stat -c %a "$manual_path") == 644 && $(cat "$manual_path") == 'manual version one' ]] || fail 'manual is not the expected regular public file'
manual_fixture 0.1.1-bbbbbbbbbbbb 'manual version two'
[[ $(cat "$manual_path") == 'manual version one' ]] || fail 'source change modified published manual prematurely'
[[ $(links install-manual "$manual_path" "$manual_target") == installed && $(cat "$manual_path") == 'manual version two' ]] || fail 'owned manual did not update'
[[ $(links install-manual "$manual_path" "$manual_target") == unchanged ]] || fail 'manual update changed ownership'
links restore-all > /dev/null
[[ ! -e $manual_path && ! -L $manual_path && -d $commands ]] || fail 'manual uninstall changed parent or left owned link'
pass 'regular mode0644 manual updates owned bytes and removal preserves its directory'

new_case manual_foreign
manual_fixture 0.1.0-aaaaaaaaaaaa 'owned manual'
printf 'foreign existing manual\n' > "$manual_path"
chmod 640 "$manual_path"
[[ $(links install-manual "$manual_path" "$manual_target") == foreign_preserved ]] || fail 'automatic manual install did not report foreign preservation'
rejects link_conflict links install "$manual_path" "$manual_target"
[[ ! -L $manual_path && $(cat "$manual_path") == 'foreign existing manual' && $(stat -c %a "$manual_path") == 640 ]] || fail 'unrequested manual replacement'
links install "$manual_path" "$manual_target" --replace > /dev/null
backup=$("$scratch/fixture" backup "$root" "$manual_path")
manual_fixture 0.1.1-bbbbbbbbbbbb 'new owned manual'
links install-manual "$manual_path" "$manual_target" > /dev/null
[[ $("$scratch/fixture" backup "$root" "$manual_path") == "$backup" ]] || fail 'manual update replaced the original backup record'
links restore-all > /dev/null
[[ ! -L $manual_path && $(cat "$manual_path") == 'foreign existing manual' && $(stat -c %a "$manual_path") == 640 && ! -e $root/backups/$backup ]] || fail 'manual original or permissions were not restored'
pass 'foreign manual is preserved by default; explicit replacement restores original bytes and mode'

new_case manual_drift
manual_fixture 0.1.0-aaaaaaaaaaaa 'owned manual'
links install "$manual_path" "$manual_target" > /dev/null
rm -- "$manual_path"; printf 'later foreign manual\n' > "$manual_path"
[[ $(links restore "$manual_path") == foreign_change_preserved && $(cat "$manual_path") == 'later foreign manual' ]] || fail 'manual drift was overwritten'
pass 'manual changed after installation is preserved with ownership evidence'

new_case manual_removed_target
manual_fixture 0.1.0-aaaaaaaaaaaa 'owned manual'
links install "$manual_path" "$manual_target" > /dev/null
rm -- "$root/tools/current"
links restore-all > /dev/null
[[ ! -e $manual_path && ! -L $manual_path ]] || fail 'manual restore required a surviving target'
pass 'interrupted uninstall can restore a manual entry after its target disappears'

new_case manual_scope
manual_fixture 0.1.0-aaaaaaaaaaaa 'owned manual'
printf 'unrelated text\n' > "$root/tools/0.1.0-aaaaaaaaaaaa/docs/man/other.1"
rejects invalid_link_target links install "$manual_path" "$root/tools/current/docs/man/other.1"
rejects invalid_link_target links install "$manual_path" "$root/tools/0.1.0-aaaaaaaaaaaa/docs/man/termux-muscle.1"
rm -- "$root/tools/current"
ln -s -- ../../external "$root/tools/current"
rejects invalid_link_target links install "$manual_path" "$manual_target"
[[ ! -e $manual_path && ! -L $manual_path ]] || fail 'invalid manual source created entry'
pass 'manual exception rejects arbitrary targets and a foreign current pointer'

new_case manual_legacy
manual_fixture 0.1.0-aaaaaaaaaaaa 'legacy manual migration'
links install-manual "$manual_path" "$manual_target" > /dev/null
"$scratch/fixture" legacy-manual "$root" "$manual_path"
rm -- "$manual_path"; ln -s -- "$manual_target" "$manual_path"
[[ $("$core" links "$root" manual-status "$manual_path") == owned ]] || fail 'legacy owned manual status'
[[ $(links install-manual "$manual_path" "$manual_target") == installed && ! -L $manual_path ]] || fail 'owned legacy manual symlink was not migrated'
links restore-all > /dev/null
[[ ! -e $manual_path ]] || fail 'migrated manual lost removal metadata'
pass 'an owned legacy manual symlink migrates to an indexable regular file'

for phase in before after foreign; do
    new_case "manual-interruption-$phase"
    manual_fixture 0.1.0-aaaaaaaaaaaa 'first managed manual'
    printf 'original manual\n' > "$manual_path"; chmod 640 "$manual_path"
    links install "$manual_path" "$manual_target" --replace > /dev/null
    backup=$("$scratch/fixture" backup "$root" "$manual_path")
    cp "$root/links.json" "$root/test-old-links.json"
    cp "$manual_path" "$scratch/old-manual"
    manual_fixture 0.1.1-bbbbbbbbbbbb 'updated managed manual'
    links install-manual "$manual_path" "$manual_target" > /dev/null
    "$scratch/fixture" pending-update "$root" "$manual_path"
    if [[ $phase == before ]]; then
        cp "$scratch/old-manual" "$manual_path"; chmod 644 "$manual_path"
        "$scratch/fixture" stage "$root" "$manual_path"
        [[ $(links recover) == not_applied && $(cat "$manual_path") == 'first managed manual' ]] || fail 'interrupted manual update before publication'
        [[ ! -e $commands/.tm-link-0123456789abcdef01234567.tmp ]] || fail 'manual interrupted stage left residue'
        links install-manual "$manual_path" "$manual_target" > /dev/null
    elif [[ $phase == after ]]; then
        [[ $(links recover) == committed && $(cat "$manual_path") == 'updated managed manual' ]] || fail 'interrupted manual update after publication'
    else
        printf 'foreign manual after interruption\n' > "$manual_path"
        [[ $(links recover) == foreign_change_preserved && $(cat "$manual_path") == 'foreign manual after interruption' ]] || fail 'interrupted foreign manual overwritten'
        [[ $(cat "$root/backups/$backup") == 'original manual' ]] || fail 'interrupted foreign manual lost original backup'
        pass 'manual update interruption preserves a later foreign edit and original backup'
        continue
    fi
    links restore-all > /dev/null
    [[ $(cat "$manual_path") == 'original manual' && $(stat -c %a "$manual_path") == 640 && ! -e $root/backups/$backup ]] || fail 'manual interrupted update lost original restoration'
    pass "manual update interruption $phase publication retains original restoration and recovers"
done

new_case manual_invalid_record
manual_fixture 0.1.0-aaaaaaaaaaaa 'managed manual'
links install-manual "$manual_path" "$manual_target" > /dev/null
"$scratch/fixture" bad-installed "$root" "$manual_path"
rejects invalid_state links install-manual "$manual_path" "$manual_target"
rejects invalid_state "$core" links "$root" manual-status "$manual_path"
[[ $(cat "$manual_path") == 'managed manual' ]] || fail 'malformed ownership changed manual'
pass 'malformed manual ownership remains fatal and preserves the file'

new_case manual_source_paths
manual_fixture 0.1.0-aaaaaaaaaaaa 'safe manual'
mkdir -p "$scratch/outside-docs/man"
printf 'outside sentinel\n' > "$scratch/outside-docs/man/termux-muscle.1"
mv "$root/tools/0.1.0-aaaaaaaaaaaa/docs" "$root/tools/0.1.0-aaaaaaaaaaaa/saved-docs"
ln -s "$scratch/outside-docs" "$root/tools/0.1.0-aaaaaaaaaaaa/docs"
rejects unsafe_path links install-manual "$manual_path" "$manual_target"
[[ $(cat "$scratch/outside-docs/man/termux-muscle.1") == 'outside sentinel' && ! -e $manual_path ]] || fail 'manual source ancestor escaped'
rm "$root/tools/0.1.0-aaaaaaaaaaaa/docs"
mv "$root/tools/0.1.0-aaaaaaaaaaaa/saved-docs" "$root/tools/0.1.0-aaaaaaaaaaaa/docs"
rm "$root/tools/0.1.0-aaaaaaaaaaaa/docs/man/termux-muscle.1"
ln -s "$scratch/outside-docs/man/termux-muscle.1" "$root/tools/0.1.0-aaaaaaaaaaaa/docs/man/termux-muscle.1"
rejects unsafe_path links install-manual "$manual_path" "$manual_target"
pass 'manual source rejects ancestor and final-file symlinks without touching outside data'

new_case manual_source_bound
manual_fixture 0.1.0-aaaaaaaaaaaa 'safe manual'
truncate -s 1048577 "$root/tools/0.1.0-aaaaaaaaaaaa/docs/man/termux-muscle.1"
rejects invalid_link_target links install-manual "$manual_path" "$manual_target"
[[ ! -e $manual_path && ! -e $root/links-pending.json ]] || fail 'oversized manual reached publication'
pass 'manual acquisition is bounded before journaling or publication'

new_case manual_status
manual_fixture 0.1.0-aaaaaaaaaaaa 'managed status manual'
[[ $("$core" links "$root" manual-status "$manual_path") == not_owned ]] || fail 'untracked manual status'
links install "$command_path" "$target" > /dev/null
[[ $("$core" links "$root" manual-status "$command_path") == not_owned ]] || fail 'command link treated as a manual'
links install-manual "$manual_path" "$manual_target" > /dev/null
before_status=$(sha256sum "$root/links.json")
[[ $("$core" links "$root" manual-status "$manual_path") == owned ]] || fail 'regular owned manual status'
printf 'foreign edited manual\n' > "$manual_path"
[[ $("$core" links "$root" manual-status "$manual_path") == changed && $(cat "$manual_path") == 'foreign edited manual' ]] || fail 'changed manual status'
rm "$manual_path"
[[ $("$core" links "$root" manual-status "$manual_path") == changed && $(sha256sum "$root/links.json") == "$before_status" ]] || fail 'status changed ownership metadata'
pass 'read-only manual status distinguishes owned, changed, missing and unrelated entries'

# The ownership index holds at most 1024 entries (written out here,
# independently of src/links.c). The count is checked before any entry, so
# 1024 malformed entries fail on their content and 1025 on the count.
cp "$root/links.json" "$scratch/links-before.json"
identity=$("$core" json-get "$root/installation.json" id)
for n in 1024 1025; do
    awk -v n="$n" -v id="$identity" 'BEGIN { printf "{\"schema\":1,\"installation_id\":\"%s\",\"entries\":{", id
        for (i = 0; i < n; i++) printf "%s\"/limit/%d\":{}", i ? "," : "", i; print "}}" }' > "$root/links.json"
    if "$core" links "$root" status > "$scratch/out" 2> "$scratch/error"; then fail "$n malformed entries accepted"; fi
    if [[ $n == 1024 ]]; then
        grep -Fq 'exceeds its supported limit' "$scratch/error" && fail '1024 entries refused by count'
    else
        grep -Fq ': invalid_state: Command ownership index exceeds its supported limit.' "$scratch/error" || { cat "$scratch/error" >&2; fail '1025 entries not refused by count'; }
    fi
done
cp "$scratch/links-before.json" "$root/links.json"
"$core" links "$root" status > /dev/null || fail 'restored index unreadable'
pass 'the ownership index admits 1024 entries and refuses 1025 before reading them'

printf 'PASS: %s launcher ownership behavior groups\n' "$count"
