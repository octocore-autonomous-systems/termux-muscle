#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Real C verifier tests with explicitly synthetic reports; no account or network.
set -euo pipefail
repo=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/muscle-release-gate.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cat > "$work/driver.c" <<'C'
#include "tm.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
int tm_links_main(int argc, char **argv) {(void)argc;(void)argv;return 0;}
int tm_acquire_main(int argc, char **argv) {(void)argc;(void)argv;return 0;}
int tm_tooling_main(int argc, char **argv) {(void)argc;(void)argv;return 0;}
#ifndef OMIT_REPORT
int tm_report_main(int argc, char **argv) {(void)argc;(void)argv;return 0;}
#endif
/* The test-only JSON editor's one failure: the path, value or operation does
 * not fit the document (sysexits' EX_DATAERR). The checks below write 65 out. */
enum { EDIT_FAILED = 65 };
#define EDIT_PREFIX "fixture-"
int main(int argc, char **argv) {
    if (argc >= 4 && !strncmp(argv[1],EDIT_PREFIX,sizeof EDIT_PREFIX - 1)) {
        json_object *object=tm_json_read(argv[2]), *parent=object, *value=NULL;
        char *key=tm_strdup(argv[3]), *save=NULL, *part=strtok_r(key,".",&save);
        while(part) {
            char *next=strtok_r(NULL,".",&save);
            if(!next)break;
            if(json_object_is_type(parent,json_type_array)) parent=json_object_array_get_idx(parent,(size_t)atoi(part));
            else if(!json_object_object_get_ex(parent,part,&parent))return EDIT_FAILED;
            part=next;
        }
        if(!strcmp(argv[1],"fixture-get")) {
            if(!json_object_object_get_ex(parent,part,&value))return EDIT_FAILED;
            puts(json_object_get_string(value));
        } else if(!strcmp(argv[1],"fixture-delete")) {
            json_object_object_del(parent,part);tm_json_write(argv[2],object);
        } else if(!strcmp(argv[1],"fixture-duplicate")) {
            if(!json_object_object_get_ex(parent,part,&value))return EDIT_FAILED;
            json_object_array_add(value,json_object_get(json_object_array_get_idx(value,0)));
            tm_json_write(argv[2],object);
        } else if(argc==5 && !strcmp(argv[1],"fixture-set")) {
            value=json_tokener_parse(argv[4]);
            if(!value && strcmp(argv[4],"null"))return EDIT_FAILED;
            if(json_object_is_type(parent,json_type_array))json_object_array_put_idx(parent,(size_t)atoi(part),value);
            else json_object_object_add(parent,part,value);
            tm_json_write(argv[2],object);
        } else return EDIT_FAILED;
        json_object_put(object);free(key);return 0;
    }
    return tm_release_main(argc-1,argv+1);
}
C
version=$(cat "$repo/VERSION")
read -r -a cflags <<< "$(pkg-config --cflags json-c libarchive libcrypto)"
read -r -a libs <<< "$(pkg-config --libs json-c libarchive libcrypto)"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -I"$repo/src" "-DTM_VERSION=\"$version\"" "${cflags[@]}" \
    "$work/driver.c" "$repo/src/release.c" "$repo/src/common.c" "${libs[@]}" -o "$work/verifier"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -DOMIT_REPORT -I"$repo/src" "-DTM_VERSION=\"$version\"" "${cflags[@]}" \
    "$work/driver.c" "$repo/src/release.c" "$repo/src/common.c" "${libs[@]}" -o "$work/incomplete"
source="$work/source"
mkdir -p "$source/compatibility" "$source/src" "$source/bin" "$source/tests" "$source/lib"
for file in LICENSE CREDITS.md README.md CONTRIBUTING.md Makefile; do printf 'fixture source\n' > "$source/$file"; done
for file in main state runtime release tooling; do printf '/* fixture source */\n' > "$source/src/$file.c"; done
for file in tooling acquire diagnostics; do printf '# fixture hook\n' > "$source/lib/$file.sh"; done
printf '# fixture CLI\n' > "$source/bin/termux-muscle"
printf '# fixture tests\n' > "$source/tests/run.sh"
printf '%s\n' "$version" > "$source/VERSION"
printf '#!/bin/sh\nVERSION="%s"\n' "$version" > "$source/install.sh"
printf '# Changes\n\n## %s\n\nFixture release.\n' "$version" > "$source/CHANGELOG.md"
cp "$repo/compatibility.json" "$source/compatibility.json"
manifest="$source/compatibility.json"
# pin_history entries point at accepted reports of earlier pins; carry those
# reports and one release note per documented project release into the fixture.
mkdir -p "$source/docs/releases"
while IFS= read -r history_report; do
    cp "$repo/$history_report" "$source/$history_report"
done < <(python3 -c 'import json,sys;[print(e["report"]) for e in json.load(open(sys.argv[1]))["pin_history"]]' "$manifest")
while IFS= read -r release_note; do
    printf '# fixture release %s\n' "$release_note" > "$source/docs/releases/$release_note.md"
done < <(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));[print(v) for e in d["pin_history"] for v in (e["project_versions"]["first"],e["project_versions"]["last"])];print(d["claude"]["pinned_since"])' "$manifest")
report="$source/compatibility/device.json"
date=$("$work/verifier" fixture-get "$manifest" models.checked_documentation_on)
claude=$("$work/verifier" fixture-get "$manifest" claude.version)
musl=$("$work/verifier" fixture-get "$manifest" musl.version)
set_json() { "$work/verifier" fixture-set "$1" "$2" "$3"; }
set_json "$manifest" verified_on "\"$date\""
set_json "$manifest" reports '["compatibility/device.json"]'
set_json "$manifest" models.verified '[]'
cat > "$report" <<JSON
{
  "schema":1,"generated_at":"${date}T12:00:00Z","project":{"name":"Termux Muscle","version":"$version"},
  "claude_code":{"version":"$claude","musl_version":"$musl"},"provenance":"maintainer",
  "environment":{"manufacturer":"Fixture","model":"Synthetic device","android_version":"16","android_api":36,"abi":"aarch64","kernel":"fixture-6.1","page_size":4096,"termux_version":"0.118.3","termux_source":"GitHub",
    "packages":{"bash":"fixture-1","coreutils":"fixture-1","curl":"fixture-1","ca-certificates":"fixture-1","proot":"fixture-1","ripgrep":"fixture-1","clang":"fixture-1","make":"fixture-1","pkg-config":"fixture-1","json-c":"fixture-1","libarchive":"fixture-1","openssl":"fixture-1"}},
  "checks":[{"id":"install","status":"PASS"},{"id":"startup_version","status":"PASS"},{"id":"startup_help","status":"PASS"},{"id":"shell_tools","status":"PASS"},{"id":"update","status":"PASS"},{"id":"rollback","status":"PASS"},{"id":"uninstall","status":"PASS"}],
  "models":[]
}
JSON
cp "$manifest" "$work/baseline-manifest.json"
cp "$report" "$work/baseline-report.json"
count=0
fail() { cat "$work/error" >&2; printf 'FAIL release gate: %s\n' "$*" >&2; exit 1; }
check() {
    set +e
    "$work/verifier" release-check "$source" > "$work/output" 2> "$work/error"
    status=$?
    set -e
}
reset() { cp "$work/baseline-manifest.json" "$manifest"; cp "$work/baseline-report.json" "$report"; }
reject() { check; [[ $status != 0 ]] || fail "$1"; ((count+=1)); reset; }
check; [[ $status == 0 ]] || fail 'valid synthetic evidence rejected'; ((count+=1))
# The editor's failure status, written out independently of the driver's name.
edit_fails() {
    set +e; "$work/verifier" "$@" > /dev/null 2> "$work/error"; status=$?; set -e
    [[ $status == 65 ]] || fail "test JSON editor did not fail with 65: $* (status $status)"
}
edit_fails fixture-get "$work/baseline-manifest.json" claude.absent_field
edit_fails fixture-get "$work/baseline-manifest.json" absent_object.version
edit_fails fixture-duplicate "$work/baseline-manifest.json" absent_array
edit_fails fixture-set "$work/baseline-manifest.json" claude.version 'not json'
edit_fails fixture-rename "$work/baseline-manifest.json" claude.version
cmp -s "$manifest" "$work/baseline-manifest.json" || fail 'a failed edit changed the manifest'
((count+=1))

for id in 0 1 2 3 4 5 6; do
    set_json "$report" "checks.$id.status" '"SKIP"'; reject "required skipped check $id accepted"
done
set_json "$report" checks '[]'; reject 'missing lifecycle evidence accepted'
set_json "$report" checks.0.status '"MAYBE"'; reject 'unknown check status accepted'
"$work/verifier" fixture-duplicate "$report" checks; reject 'duplicate check IDs accepted'
set_json "$report" provenance '"community"'; reject 'community report promoted to maintainer'
set_json "$report" provenance '"unknown"'; reject 'unknown provenance accepted'
set_json "$report" project.version '"999.0.0"'; reject 'stale project evidence accepted'
set_json "$report" claude_code.version '"2.1.112"'; reject 'stale Claude evidence accepted'
set_json "$report" claude_code.musl_version '"1.0.0-r0"'; reject 'stale loader evidence accepted'
set_json "$report" generated_at '"2026-02-30T12:00:00Z"'; reject 'impossible report date accepted'
set_json "$report" generated_at '"2099-01-01T12:00:00Z"'; reject 'future report accepted'
set_json "$manifest" verified_on 'null'; reject 'undated release accepted'
"$work/verifier" fixture-delete "$report" environment.termux_version; reject 'missing Termux version accepted'
set_json "$report" environment.packages.clang '"unknown"'; reject 'unknown compiler version accepted'
"$work/verifier" fixture-delete "$report" environment.packages.libarchive; reject 'missing runtime library version accepted'
set_json "$report" environment.page_size '1234'; reject 'invalid page size accepted'
set_json "$report" environment.abi '"x86_64"'; reject 'unsupported device ABI accepted'
set_json "$manifest" reports '["compatibility/device.json","compatibility/device.json"]'; reject 'duplicate report references accepted'
set_json "$manifest" reports '["../external.json"]'; reject 'report traversal accepted'
cp "$report" "$work/external.json"
rm "$report"; ln -s "$work/external.json" "$report"
check; [[ $status != 0 ]] || fail 'symlink report accepted'; rm "$report"; reset; ((count+=1))
set_json "$manifest" claude.package '"@someone/claude-code"'; reject 'unofficial package accepted'
set_json "$manifest" claude.integrity '"sha512-invalid"'; reject 'malformed package integrity accepted'
# The gate's own SHA-512 check, written out independently of src/tm.h: 88
# base64 characters after the prefix, two of them padding, in canonical form.
sri=$("$work/verifier" fixture-get "$manifest" claude.integrity)
[[ ${#sri} == 95 ]] || fail 'fixture integrity is not 95 characters'
alphabet=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/
before=${alphabet%%"${sri:92:1}"*}
flipped=${alphabet:$(( ${#before} ^ 1 )):1}
for value in "${sri:0:94}" "${sri:0:93}A==" "${sri:0:93}A=" "${sri:0:20}*${sri:21}" "${sri:0:92}$flipped=="; do
    set_json "$manifest" claude.integrity "\"$value\""; reject "malformed package integrity $value accepted"
done
set_json "$manifest" musl.url '"https://attacker.example/musl.apk"'; reject 'unofficial loader accepted'
# A release pins the loader where Alpine keeps it: the root filesystem archive
# of a numbered release. Alpine replaces the package file whenever it rebuilds
# musl, and 0.22.0, which pinned that file, stopped installing on new devices.
alpine=https://dl-cdn.alpinelinux.org/alpine
[[ $("$work/verifier" fixture-get "$manifest" musl.url) =~ ^$alpine/v([0-9]+\.[0-9]+)/releases/aarch64/alpine-minirootfs-([0-9]+\.[0-9]+)\.[0-9]+-aarch64\.tar\.gz$ &&
    ${BASH_REMATCH[1]} == "${BASH_REMATCH[2]}" ]] || fail 'this release does not pin the loader in an Alpine release archive'
((count+=1))
set_json "$manifest" musl.url "\"$alpine/v3.24/main/aarch64/musl-$musl.apk\""
check; [[ $status != 0 ]] || fail 'replaceable Alpine package address accepted as a release pin'
grep -q 'replaces at every rebuild' "$work/error" || fail 'the package address was refused for the wrong reason'
((count+=1)); reset
for other in v3.24/releases/aarch64/alpine-minirootfs-3.23.4-aarch64.tar.gz v3.24/releases/aarch64/alpine-minirootfs-3.24.0_rc1-aarch64.tar.gz \
    v3.24/releases/x86_64/alpine-minirootfs-3.24.4-x86_64.tar.gz latest-stable/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz \
    edge/releases/aarch64/alpine-minirootfs-20261101-aarch64.tar.gz 'v3.24/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz?mirror=1' \
    v3.24/releases/aarch64/../aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz; do
    set_json "$manifest" musl.url "\"$alpine/$other\""; reject "loader address accepted: $other"
done
# Either backend can be a release's default. The native one runs a configured
# copy of the pinned loader, and that copy's digest has to be pinned as well.
for backend in unmodified-musl-proot musl-native; do
    set_json "$manifest" backend "\"$backend\""
    check; [[ $status == 0 ]] || fail "default backend $backend rejected"; ((count+=1)); reset
done
set_json "$manifest" backend '"chroot"'; reject 'unknown backend accepted'
set_json "$manifest" backend '"musl-native"'
"$work/verifier" fixture-delete "$manifest" musl.native_loader_sha256; reject 'native default accepted without its configured loader digest'
set_json "$manifest" musl.native_loader_sha256 '"not-a-digest"'; reject 'malformed configured loader digest accepted'
set_json "$manifest" backend '"unmodified-musl-proot"'
"$work/verifier" fixture-delete "$manifest" musl.native_loader_sha256
check; [[ $status == 0 ]] || fail 'a PRoot default was required to pin a native loader digest'; ((count+=1)); reset
set_json "$manifest" models.source '"https://code.claude.com.attacker.example/docs"'; reject 'lookalike model source accepted'
"$work/verifier" fixture-duplicate "$manifest" models.documented; reject 'duplicate documented models accepted'
set_json "$manifest" models.documented '[]'; reject 'absent documented models accepted'
set_json "$manifest" models.documented.0.minimum_claude_version '"999.0.0"'; reject 'model requiring a newer client accepted'
set_json "$manifest" models.verified '["claude-fable-5-1"]'; reject 'model claim without evidence accepted'
set_json "$manifest" models.verified '["claude-fable-5-1"]'
set_json "$report" models '[{"requested":"claude-fable-5-1","observed":["claude-opus-5"],"status":"PASS"}]'
reject 'model fallback accepted as requested-model success'
set_json "$manifest" models.verified '["claude-fable-5-1"]'
set_json "$report" models '[{"requested":"claude-fable-5-1","observed":["claude-fable-5-1"],"status":"PASS"}]'
check; [[ $status == 0 ]] || fail 'exact observed-model evidence rejected'; ((count+=1))
set_json "$manifest" models.verified '[{"requested":"claude-fable-5-1","status":"SKIP"}]'
reject 'conflicting failed/skipped verified-model status accepted'
set_json "$manifest" models.verified '["claude-fable-5-1"]'
set_json "$report" models '[{"requested":"claude-fable-5-1","observed":["claude-fable-5-1"],"status":"PASS"}]'
"$work/verifier" fixture-duplicate "$report" models; reject 'duplicate model results accepted'

# Pin history: formerly pinned versions must point at real accepted evidence,
# stay ordered before the current pin, and cover every documented release.
current_pin=$("$work/verifier" fixture-get "$manifest" claude.version)
history_count=$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))["pin_history"]))' "$manifest")
[[ $history_count -ge 2 ]] || fail 'fixture manifest lacks pin history to test'
"$work/verifier" fixture-delete "$manifest" claude.pinned_since; reject 'missing claude.pinned_since accepted'
set_json "$manifest" claude.pinned_since '"999.0.0"'; reject 'pinned_since after the project version accepted'
set_json "$manifest" pin_history.0.version "\"$current_pin\""; reject 'current pin listed as history accepted'
"$work/verifier" fixture-duplicate "$manifest" pin_history; reject 'duplicate pin history entry accepted'
set_json "$manifest" pin_history.0.version '"2.1.1"'; reject 'history version disagreeing with its report accepted'
set_json "$manifest" pin_history.1.report '"compatibility/missing.json"'; reject 'history report that does not exist accepted'
set_json "$manifest" pin_history.1.report '"docs/releases/0.7.0.md"'; reject 'history report outside compatibility/ accepted'
set_json "$manifest" pin_history.1.project_versions.last '"999.0.0"'; reject 'history range reaching the current pin accepted'
set_json "$manifest" pin_history.1.project_versions.first '"0.0.1"'; reject 'overlapping history ranges accepted'
set_json "$manifest" pin_history.0.verified_on '"2099-01-01"'; reject 'future history acceptance date accepted'
set_json "$manifest" pin_history.0.verified_on '"2026-01-01"'; reject 'history report newer than its acceptance date accepted'
printf '# fixture release\n' > "$source/docs/releases/0.0.9.md"
check; [[ $status != 0 ]] || fail 'documented release without a pin history entry accepted'
grep -q 'missing from pin_history' "$work/error" || fail 'moved-pin guard gave the wrong reason'
rm "$source/docs/releases/0.0.9.md"; reset; ((count+=1))
set_json "$manifest" pin_history '[]'; reject 'emptied pin history with documented earlier releases accepted'
check; [[ $status == 0 ]] || fail 'valid pin history rejected'; ((count+=1))
"$work/verifier" release-notes "$source" > "$work/notes" 2> "$work/error" || fail 'notes with pin history failed'
grep -q '## Claude Code pin history' "$work/notes" || fail 'notes omitted the pin history'
grep -q '0\\.1\\.0 to 0\\.3\\.2' "$work/notes" || fail 'notes omitted a history range'
((count+=1))

set +e
"$work/incomplete" release-check "$source" > "$work/output" 2> "$work/error"
status=$?
set -e
[[ $status != 0 ]] || fail 'missing mandatory module passed release gate'
grep -q 'commands are missing' "$work/error" || fail 'missing-module failure had wrong cause'
((count+=1))

set_json "$manifest" verified_on 'null'
set_json "$manifest" reports '[]'
"$work/verifier" release-notes "$source" > "$work/notes" 2> "$work/error" || fail 'draft notes failed'
grep -q 'No device acceptance is asserted' "$work/notes" || fail 'draft notes claimed acceptance'
grep -q 'No authenticated model checks' "$work/notes" || fail 'draft notes claimed model verification'
# shellcheck disable=SC2016 # Deliberately hostile literal input must not execute.
set_json "$manifest" models.documented.0.name '"Fable | <script> $(touch NEVER)"'
"$work/verifier" release-notes "$source" > "$work/notes" 2> "$work/error" || fail 'escaped note generation failed'
grep -Fq '&lt;script&gt;' "$work/notes" || fail 'HTML was not escaped'
grep -Fq '\|' "$work/notes" || fail 'table syntax was not escaped'
[[ ! -e "$source/NEVER" ]] || fail 'metadata was executed'
((count+=1))
# Release text refuses ASCII controls (0x1f and DEL 0x7f) but keeps UTF-8; a
# space in the model source link is percent-encoded with the angle brackets.
for control in '\u001f' '\u007f'; do
    set_json "$manifest" models.documented.0.name "\"Fable${control}x\""
    if "$work/verifier" release-notes "$source" > "$work/notes" 2> "$work/error"; then fail "control $control accepted"; fi
    grep -q 'control characters' "$work/error" || fail "control $control refused for another reason"
done
set_json "$manifest" models.documented.0.name '"Fable \u00e9t\u00e9"'
source_url=$("$TM_CORE" json-get "$manifest" models.source)
set_json "$manifest" models.source "\"${source_url}a b<c>\""
"$work/verifier" release-notes "$source" > "$work/notes" 2> "$work/error" || fail 'UTF-8 release text refused'
grep -Fq 'Fable été' "$work/notes" || fail 'UTF-8 release text changed'
grep -Fq "(<${source_url}a%20b%3Cc%3E>)" "$work/notes" || fail 'source link was not percent-encoded'
set_json "$manifest" models.source "\"$source_url\""
((count+=1))
printf 'PASS: %s C release-evidence regressions\n' "$count"
