#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Packaging boundary tests; structured evidence validation belongs to tm-core tests.
set -euo pipefail
project=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/muscle-release-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
source="$work/source"
fixture_version=$(cat "$project/VERSION")
mkdir -p "$source/src" "$source/bin" "$source/lib" "$source/tests" "$source/scripts" "$source/docs"
mkdir -p "$source/.githooks" "$source/docs/man" "$source/docs/images"
mkdir -p "$source/tests/dev"
printf '# advisory check fixture\n' > "$source/scripts/check_numeric_literals.py"
printf '# advisory test fixture\n' > "$source/tests/dev/test_numeric_literals.py"
printf '# maintainer CLI schema generator fixture\n' > "$source/scripts/cli_schema.py"
printf '# maintainer README generator fixture\n' > "$source/scripts/readme_compatibility.py"
printf '# maintainer README generator test fixture\n' > "$source/tests/dev/test_readme_compatibility.py"
# A tiny fixed PNG tests byte preservation, without decoding or editing artwork.
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a1XkAAAAASUVORK5CYII=' | base64 --decode > "$source/docs/images/termux-muscle-hero.png"
printf '.TH TERMUX-MUSCLE 1\n.SH NAME\ntermux-muscle \- fixture manual\n' > "$source/docs/man/termux-muscle.1"
printf 'BasedOnStyle: LLVM\n' > "$source/.clang-format"
printf '#!/bin/sh\nexit 0\n' > "$source/.githooks/pre-commit"
cp "$project/install.sh" "$source/install.sh"
cp "$project/compatibility.json" "$source/compatibility.json"
printf '%s\n' "$fixture_version" > "$source/VERSION"
printf 'fixture license\n' > "$source/LICENSE"
printf 'fixture credits\n' > "$source/CREDITS.md"
printf 'fixture documentation\n' > "$source/README.md"
printf '/* fixture source */\n' > "$source/src/example.c"
printf '#!/usr/bin/env bash\nexit 0\n' > "$source/bin/termux-muscle"
printf '# shell fixture\n' > "$source/lib/fixture.sh"
printf '#!%s\n' "$(command -v bash)" > "$source/tests/mock-core.sh"
cat >> "$source/tests/mock-core.sh" <<'CORE'
# 42 simulates a release gate refusal, which the build must stop on; 99 is a
# request the build never makes.
gate_refused=42 unexpected_request=99
case "$1" in
    release-check) [[ -f "$2/compatibility/approved.json" ]] || { printf 'release evidence missing\n' >&2; exit "$gate_refused"; };;
    release-notes) printf '# Termux Muscle %s\n\nClaude Code: 2.1.270. Fixture release notes.\n' "$(cat "$2/VERSION")";;
    *) exit "$unexpected_request";;
esac
CORE
cat > "$source/Makefile" <<'MAKE'
all:
	@mkdir -p build
	@cp tests/mock-core.sh build/tm-core
	@chmod +x build/tm-core
MAKE
count=0
fail() { cat "$work/error" >&2; printf 'FAIL release: %s\n' "$*" >&2; exit 1; }
run_build() {
    set +e
    bash "$project/scripts/build_release.sh" --root "$source" --output "$work/dist" "$@" > "$work/output" 2> "$work/error"
    status=$?
    set -e
}
passed() { ((count += 1)); }
# The mock helper's contract, written out here.
: > "$work/error"
mkdir -p "$work/no-evidence"
status=0; bash "$source/tests/mock-core.sh" unexpected > /dev/null 2>&1 || status=$?
[[ $status == 99 ]] || fail "mock helper: an unexpected request exited $status"
status=0; bash "$source/tests/mock-core.sh" release-check "$work/no-evidence" > /dev/null 2>&1 || status=$?
[[ $status == 42 ]] || fail "mock helper: a refused gate exited $status"
mkdir -p "$work/no-evidence/compatibility"; : > "$work/no-evidence/compatibility/approved.json"
bash "$source/tests/mock-core.sh" release-check "$work/no-evidence" > /dev/null 2>&1 || fail 'mock helper: a passing gate failed'
rm -rf -- "$work/no-evidence"
passed
run_build
[[ $status == 0 ]] || fail 'development build failed'
asset="termux-muscle-$fixture_version.tar.gz"
(cd "$work/dist" && sha256sum -c SHA256SUMS >/dev/null) || fail 'published hashes are invalid'
grep -q 'Development build' "$work/dist/RELEASE_NOTES.md" || fail 'development build claimed verification'
tar -tzf "$work/dist/$asset" > "$work/names"
grep -q 'src/example.c' "$work/names" || fail 'source omitted'
grep -q 'LICENSE' "$work/names" || fail 'license omitted'
grep -q '/docs/man/termux-muscle.1$' "$work/names" || fail 'manual omitted'
tar -xOzf "$work/dist/$asset" "termux-muscle-$fixture_version/docs/man/termux-muscle.1" > "$work/manual"
cmp "$work/manual" "$source/docs/man/termux-muscle.1" || fail 'manual bytes changed'
grep -q '/docs/images/termux-muscle-hero.png$' "$work/names" || fail 'approved hero image omitted'
tar -xOzf "$work/dist/$asset" "termux-muscle-$fixture_version/docs/images/termux-muscle-hero.png" > "$work/hero.png"
cmp "$work/hero.png" "$source/docs/images/termux-muscle-hero.png" || fail 'hero image bytes changed'
grep -q '/.clang-format$' "$work/names" || fail 'formatter configuration omitted'
grep -q '/.githooks/pre-commit$' "$work/names" || fail 'contributor hook omitted'
tar -tvzf "$work/dist/$asset" > "$work/modes"
grep -Eq '^-rwxr-xr-x .*[/]\.githooks/pre-commit$' "$work/modes" || fail 'contributor hook is not executable'
if grep -Eq '/build/|\.pyz$|\.pyc$|tm-core$' "$work/names"; then fail 'archive included compiler output or bytecode'; fi
for approved in scripts/check_numeric_literals.py tests/dev/test_numeric_literals.py scripts/cli_schema.py scripts/readme_compatibility.py tests/dev/test_readme_compatibility.py; do
    tar -xOzf "$work/dist/$asset" "termux-muscle-$fixture_version/$approved" > "$work/python-source"
    cmp "$work/python-source" "$source/$approved" || fail 'maintainer Python source omitted or changed'
done
passed

printf '# unapproved hook\n' > "$source/.githooks/other.sh"
run_build
[[ $status != 0 ]] || fail 'unexpected contributor hook accepted'
grep -q 'unexpected contributor hook' "$work/error" || fail 'wrong unexpected hook diagnostic'
rm "$source/.githooks/other.sh"
passed

first=$(sha256sum "$work/dist/$asset")
touch -t 200101010101 "$source/src/example.c" "$source/lib/fixture.sh"
chmod 600 "$source/lib/fixture.sh"
run_build
[[ $status == 0 && $(sha256sum "$work/dist/$asset") == "$first" ]] || fail 'source archive is not deterministic'
passed

mkdir -p "$source/compatibility/reports/empty" "$source/docs/local-empty"
run_build
[[ $status == 0 && $(sha256sum "$work/dist/$asset") == "$first" ]] || fail 'untracked empty directories changed source archive'
passed

rm -rf "$work/dist"
run_build --release
[[ $status != 0 && ! -e "$work/dist" ]] || fail 'failed release gate created artifacts'
grep -q 'release evidence missing' "$work/error" || fail 'release gate was bypassed'
passed
mkdir -p "$source/compatibility"
printf '{"fixture":true}\n' > "$source/compatibility/approved.json"
run_build --release
[[ $status == 0 ]] || fail 'accepted release gate failed'
if grep -q 'Development build' "$work/dist/RELEASE_NOTES.md"; then fail 'accepted release incorrectly marked development'; fi
passed

printf '%s+fixture-mismatch\n' "${fixture_version%%+*}" > "$source/VERSION"
run_build
[[ $status != 0 ]] || fail 'installer/source version mismatch accepted'
grep -q 'VERSION does not match' "$work/error" || fail 'wrong mismatch diagnostic'
printf '%s\n' "$fixture_version" > "$source/VERSION"
passed

for file in LICENSE CREDITS.md docs/man/termux-muscle.1; do
    mv "$source/$file" "$work/saved"
    run_build
    [[ $status != 0 ]] || fail "missing $file accepted"
    mv "$work/saved" "$source/$file"
done
passed

printf 'not a distributable vendor binary\n' > "$source/src/vendor.so"
run_build
[[ $status != 0 ]] || fail 'unexpected binary source accepted'
rm "$source/src/vendor.so"
passed

for unexpected in "$source/scripts/foreign.py" "$source/tests/dev/foreign.py" "$source/scripts/cli_schema.pyc"; do
    printf 'unexpected source or bytecode\n' > "$unexpected"
    run_build
    [[ $status != 0 ]] || fail 'non-allowlisted Python source or bytecode accepted'
    rm "$unexpected"
done
passed

for unexpected in "$source/docs/man/foreign.1" "$source/src/payload.1"; do
    printf 'unexpected manual-shaped payload\n' > "$unexpected"
    run_build
    [[ $status != 0 ]] || fail 'non-allowlisted manual path accepted'
    rm "$unexpected"
done
passed

for unexpected in "$source/docs/images/foreign.png" "$source/src/termux-muscle-hero.png"; do
    cp "$source/docs/images/termux-muscle-hero.png" "$unexpected"
    run_build
    [[ $status != 0 ]] || fail 'non-allowlisted PNG path accepted'
    rm "$unexpected"
done
passed

ln -s /etc/passwd "$source/src/secret.c"
run_build
[[ $status != 0 ]] || fail 'source symlink accepted'
rm "$source/src/secret.c"
printf 'bad filename\n' > "$source/src/line"$'\n'"break.c"
run_build
[[ $status != 0 ]] || fail 'control character source filename accepted'
rm "$source/src/line"$'\n'"break.c"
passed

# The build applies the size caps of the installer it packages: lowering either
# cap in the fixture's install.sh below this small archive makes the build
# refuse it, and a cap install.sh does not state is an error.
cp "$source/install.sh" "$work/install.saved"
for cap in source_archive_max_bytes source_unpacked_max_bytes; do
    grep -Eq "^$cap=[0-9]+ # [0-9]+ MiB$" "$source/install.sh" || fail "install.sh does not state $cap"
    sed -E -i "s/^$cap=[0-9]+/$cap=512/" "$source/install.sh"
    run_build
    [[ $status != 0 ]] || fail "build ignored the installer's $cap"
    grep -q 'source archive exceeds bootstrap size limits' "$work/error" || fail "wrong diagnostic for $cap"
    cp "$work/install.saved" "$source/install.sh"
    sed -i "/^$cap=/d" "$source/install.sh"
    run_build
    [[ $status != 0 ]] || fail "build accepted an installer without $cap"
    grep -q "install.sh does not state $cap once" "$work/error" || fail "wrong missing-cap diagnostic for $cap"
    cp "$work/install.saved" "$source/install.sh"
done
run_build
[[ $status == 0 ]] || fail 'build failed with the restored installer caps'
passed

printf 'outside sentinel\n' > "$work/sentinel"
rm "$work/dist/$asset"
ln -s "$work/sentinel" "$work/dist/$asset"
run_build
[[ $status != 0 && $(cat "$work/sentinel") == 'outside sentinel' ]] || fail 'output symlink overwrote unrelated data'
passed
make_source="$work/make source"
mkdir -p "$make_source/src" "$make_source/bin" "$make_source/lib" "$make_source/docs"
cp "$project/Makefile" "$make_source/Makefile"
for file in VERSION compatibility.json LICENSE CREDITS.md README.md; do cp "$source/$file" "$make_source/$file"; done
printf 'fixture contribution guide\n' > "$make_source/CONTRIBUTING.md"
printf '/* empty fixture header */\n' > "$make_source/src/tm.h"
printf 'int main(void) { return 0; }\n' > "$make_source/src/main.c"
mkdir -p "$make_source/src/native"
cp "$project/src/native/tm-resolver.c" "$make_source/src/native/tm-resolver.c"
cp "$source/bin/termux-muscle" "$make_source/bin/termux-muscle"
cp "$source/lib/fixture.sh" "$make_source/lib/fixture.sh"
mkdir -p "$make_source/docs/man"
cp "$source/docs/man/termux-muscle.1" "$make_source/docs/man/termux-muscle.1"
destination="$work/stage ' literal \$(unexecuted)"
make -C "$make_source" stage "DESTDIR=$destination" > "$work/output" 2> "$work/error" || fail 'make staging failed with literal path'
[[ -x "$destination/libexec/tm-core" && -f "$destination/bin/termux-muscle" ]] || fail 'make expanded literal destination characters'
[[ -x "$destination/libexec/tm-resolver.so" ]] || fail 'make staging omitted the native resolver object'
cmp "$destination/docs/man/termux-muscle.1" "$source/docs/man/termux-muscle.1" || fail 'make staging omitted or changed manual'
set +e
make -C "$make_source" stage "DESTDIR=$destination" > "$work/output" 2> "$work/error"
status=$?
set -e
[[ $status != 0 && -x "$destination/libexec/tm-core" ]] || fail 'make stage accepted a nonempty destination'
passed
printf 'PASS: %s source release regressions (shell only)\n' "$count"
