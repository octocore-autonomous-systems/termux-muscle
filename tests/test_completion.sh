#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if command -v python3 >/dev/null 2>&1; then
    python3 "$repo/scripts/cli_schema.py" --check
fi
source "$repo/docs/completions/termux-muscle.sh"
fail() { printf 'FAIL completion: %s\n' "$1" >&2; exit 1; }
complete_for() {
    COMP_WORDS=(termux-muscle "$@")
    COMP_CWORD=$((${#COMP_WORDS[@]} - 1))
    _termux_muscle_complete
}
contains() {
    local expected=$1 value
    for value in "${COMPREPLY[@]}"; do [[ $value != "$expected" ]] || return 0; done
    fail "missing $expected in ${COMPREPLY[*]}"
}
excludes() {
    local excluded=$1 value
    for value in "${COMPREPLY[@]}"; do [[ $value != "$excluded" ]] || fail "unexpected $excluded"; done
}
complete_for ''
contains install
contains self-update
excludes bootstrap
excludes _locked
complete_for --ro
contains --root
complete_for install --
contains --claude-version
contains --no-link
excludes --force
complete_for self-update -
contains -f
contains --force
contains -V
contains --verbose
contains --json
complete_for --root /tmp install --
contains --offline
complete_for install --claude-version latest --
contains --offline
complete_for update --claude-version l
contains latest
complete_for versions --
contains --available
contains --all
complete_for help ''
contains install
contains self-update
excludes --root
complete_for help install ''
((${#COMPREPLY[@]} == 0)) || fail 'help completed a second topic'
complete_for run --mo
((${#COMPREPLY[@]} == 0)) || fail 'manager completed vendor options'
complete_for run -- --mo
((${#COMPREPLY[@]} == 0)) || fail 'manager completed pass-through arguments'
complete_for run --root ''
((${#COMPREPLY[@]} == 0)) || fail 'manager completed vendor path option'
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tm-completion.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
touch "$scratch/report.json"
complete_for doctor --output "$scratch/re"
contains "$scratch/report.json"
complete_for test --model ''
((${#COMPREPLY[@]} == 0)) || fail 'completion guessed a model identifier'

# The generated Bash validator and displayed help are loaded without the C
# helper, network, an installed Claude runtime, or Python at command runtime.
help=$("$repo/bin/termux-muscle" self-update --help)
[[ $help == *'--force'* && $help == *'--verbose'* && $help == *'--json'* ]] || fail 'help differs from completion options'
# Help dimensions from scripts/cli_schema.py, written out here so that a changed
# width or name field fails: every topic wraps within 78 columns, and in the
# overview a summary starts in column 16 (two spaces, an 11-column name field
# and two more spaces) and continues there.
for topic in '' help install run update rollback repair versions doctor migration test link cleanup self-update uninstall; do
    "$repo/bin/termux-muscle" help ${topic:+"$topic"} > "$scratch/help"
    widest=$(awk '{ if (length > widest) widest = length } END { print widest + 0 }' "$scratch/help")
    ((widest <= 78)) || fail "help ${topic:-overview} is $widest columns wide"
done
"$repo/bin/termux-muscle" help > "$scratch/overview"
summaries=0 listing=false
while IFS= read -r line; do
    case $line in
        'Claude Code:') listing=true; continue ;;
        'Global options:') break ;;
    esac
    [[ $listing == true ]] || continue
    case $line in
        '  '[a-z]*)
            name=${line:2:11}; name=${name%% *}
            [[ ${line:0:15} == "  $(printf '%-11s' "$name")  " && ${line:15:1} != ' ' ]] ||
                fail "overview summary for $name does not start in column 16: $line"
            summaries=$((summaries + 1)) ;;
        ' '*) [[ $line =~ ^\ {15}[^\ ] ]] || fail "overview continuation is not in column 16: $line" ;;
    esac
done < "$scratch/overview"
((summaries == 14)) || fail "overview listed $summaries commands"
grep -Fxq '  self-update  Upgrade Termux Muscle itself (not Claude Code)' "$scratch/overview" ||
    fail 'the longest command name no longer fills its field'
printf '%s\n' '  doctor       Check that the device, the claude launcher and the active' \
    '               Claude Code release all work, without contacting Anthropic' > "$scratch/doctor"
grep -A1 -- '^  doctor ' "$scratch/overview" | cmp -s - "$scratch/doctor" || fail 'overview summary wrapping changed'
"$repo/bin/termux-muscle" help install > "$scratch/help"
printf '%s\n' "Without --claude-version, the release named by Anthropic's latest channel is" \
    'used (the project pin with --offline). stable names Anthropic'"'"'s delayed' > "$scratch/epilog"
grep -A1 -- '^Without --claude-version' "$scratch/help" | cmp -s - "$scratch/epilog" || fail 'argparse help wrapping changed'
# The self-update exit statuses are public (lib/tooling.sh); help repeats them.
"$repo/bin/termux-muscle" help self-update | grep -Fxq '  0  installed    2  already current    3  target is older    1  failed' ||
    fail 'self-update help lost its exit statuses'
if "$repo/bin/termux-muscle" repair --claude-version latest > /dev/null 2> "$scratch/error"; then
    fail 'parser accepted an option absent from the repair schema'
fi
grep -Fq 'Unknown repair option' "$scratch/error" || fail 'repair rejected before schema validation'
if "$repo/bin/termux-muscle" install --claude-version > /dev/null 2> "$scratch/error"; then
    fail 'parser accepted an option without its value'
fi
grep -Fq -- '--claude-version needs a value' "$scratch/error" || fail 'missing value was not reported by schema validation'
if "$repo/bin/termux-muscle" install --not-a-manager-option > /dev/null 2> "$scratch/error"; then
    fail 'parser accepted an unknown option'
fi
grep -Fq 'Unknown install option' "$scratch/error" || fail 'unknown option was not reported by schema validation'
printf '%s\n' 'PASS completion: ArgParse generation, Bash completion and runtime grammar'
