# Releasing

Project releases use [Semantic Versioning](https://semver.org/), independently of Claude Code's version. Tag releases `vMAJOR.MINOR.PATCH`.

## When to release

Release when Termux Muscle itself changes. A new Claude Code version is not a reason: installations follow Anthropic's release channel and admit each version on Anthropic's signature, so `termux-muscle update` reaches it without us. From 0.8.0 to 0.20.0 the project released thirteen times in eleven days. Twelve of those releases existed to move the pin to a new Claude Code version (0.9.0 added pin history), and the nine from 0.12.0 on state that no harness code changed. That practice ended with channel-following updates.

Each release still names one Claude Code version as its pin: the version its device acceptance ran against, installable offline and with `--claude-version pinned`. Move the pin to the current upstream release when cutting a release for another reason, so the tested baseline stays close to what installations run. A release that only moves the pin is worth cutting in two cases: an upstream change breaks installation or startup and needs a harness fix anyway, or the pin has aged so far that a fresh installation with `--claude-version pinned` is no longer useful.

## Required evidence

Every release states:

- The exact Claude Code and musl versions selected by default, with official source URLs and digests.
- The date and official source for documented model IDs and required client versions.
- Which models were actually checked, with observed IDs, and the account-entitlement limitation.
- The exact tested device, Android/API, Termux build/source, kernel, page size and relevant package versions.
- Known limitations, FAIL/SKIP outcomes and meaningful changes since the previous release.

Update `VERSION`, the embedded `install.sh` version and `compatibility.json` together. `compatibility.json` also names the release's default backend and, for the native backend, pins the SHA-256 of the configured musl loader (`musl.native_loader_sha256`); when the loader pin changes, extract the new loader, check it against `musl.loader_sha256`, and run `build/tm-core native-loader-sha256 LOADER` to obtain the value to pin.

Pin the loader in an Alpine release archive. `musl.url` names the root filesystem archive of a numbered Alpine release, `https://dl-cdn.alpinelinux.org/alpine/vX.Y/releases/aarch64/alpine-minirootfs-X.Y.Z-aarch64.tar.gz`. Alpine keeps these archives: on 2026-11-13 it still served every one back to 3.5.0 of December 2016. Never pin the musl package under `main/aarch64/`. Alpine replaces that file whenever it rebuilds musl, which left 0.22.0 uninstallable on new devices, and the release gate refuses it. To move the loader pin, download the archive and the `.asc` file beside it, and verify the signature against Alpine's release key, whose fingerprint is printed on [Alpine's downloads page](https://alpinelinux.org/downloads/). Set `musl.sha256` to the archive's SHA-256. Extract `./lib/ld-musl-aarch64.so.1` and set `musl.loader_sha256` to its SHA-256. Set `musl.version` to the version of the `musl` package recorded in the archive's `./lib/apk/db/installed`. The archive must stay within the 8 MiB limit for this download (`MAX_LOADER` in `src/acquire.c`).

When the Claude Code pin moves, append the outgoing pin to `pin_history` in the same commit:
its exact version, `project_versions.first` and `.last` (the project releases that pinned it),
`verified_on` and the `report` of the last of those releases, which must be a maintainer report
passing every required lifecycle check. Set `claude.pinned_since` to the new project version. The
release gate refuses a manifest whose history leaves any `docs/releases/X.Y.Z.md` older than
`pinned_since` uncovered, so a moved pin cannot silently drop a verified version. Make supplies the C helper version from `VERSION`. Add the versioned `CHANGELOG.md` entry. Update the [device compatibility matrix](device-compatibility.md) only from reviewed evidence. A newer upstream model announcement is not an authenticated compatibility result.

## Build and verify

Run the deterministic suite and then device acceptance, which `scripts/maintainer_acceptance.sh` performs in an isolated installation as described in [testing.md](testing.md#maintainer-device-acceptance):

```sh
make check
bash scripts/maintainer_acceptance.sh --model claude-opus-5-5
bash scripts/build_release.sh --output dist --release
```

The release build rejects inconsistent versions, missing notices/model metadata, or missing qualifying device evidence. A development build without `--release` is useful while preparing acceptance; its generated notes explicitly do not assert device acceptance. Do not publish it as a verified release.

Artifacts are `termux-muscle-VERSION.tar.gz` containing project source, `install.sh`, `compatibility.json`, generated `RELEASE_NOTES.md` and `SHA256SUMS`. Verify that no vendor executable, credential, private log or personal path has entered the source or release. Build the same commit twice and compare source-archive checksums. Installed helpers are compiled locally; binary reproducibility across different toolchains is not claimed. Do not mutate release assets after publishing; fix a release with a new semantic version.

## Maintainer helpers

Two scripts cover the steps after publication. Each checks its own preconditions, stops at the first failure and never commits, tags or publishes. Both need an untraced shell: a native Termux shell, or a Claude Code session on the native backend.

| Step | Command | Effect |
| --- | --- | --- |
| Verify publication | `bash scripts/release_public_verify.sh P LOCAL_SHA256SUMS OUT` | Compares the public assets with the local build and runs the public installer in a disposable root, proving the live installation unchanged. |
| Upgrade the device | `bash scripts/release_live_upgrade.sh P OUT` | Runs `self-update`, follows the release channel with `update`, moves the active Claude Code version to the release's default backend if it is on the other one, and records versions and `doctor`. |

`scripts/release_edits.py` makes the mechanical preparation and registration edits, so that only prose is written by hand. `python3 -B scripts/release_edits.py prepare P [--claude-version X]` sets `VERSION`, the installer's `VERSION=`, the manual's `.TH` line (today's UTC date), the README install URL and `compatibility.json`: the project version, the acceptance-pending model fields and, when the pin moves, the `claude` block and the outgoing `pin_history` entry. It reads the npm integrity and Anthropic's `linux-arm64-musl` checksum for X unless `--claude-integrity` and `--claude-binary-sha256` give them. `python3 -B scripts/release_edits.py register compatibility/reports/acceptance-P-….json` moves the report to `compatibility/<device>-P-YYYYMMDD.json`, points its `evidence_notes` at the matching `.md`, sets `models.verified`, `reports` and `verified_on` from the report, adds the [device compatibility matrix](device-compatibility.md) row and regenerates the README tables. Each command prints what is left to write by hand: the changelog entry, `docs/releases/VERSION.md`, the report notes, the README banner, `models.availability_note` and the matrix footnote. **Copy every date, duration, count and commit in that prose from a command's output or from the report, never from memory.** `python3 -B scripts/release_edits.py check` then compares the prose with the registered report: nothing still says pending, every `N ms` is the measured duration, every cited commit is the report's source commit and each evidence paragraph gives the report's date. `python3 -B scripts/readme_compatibility.py` regenerates the README's release and model tables from the manifest and the release-note filenames; add `--check` to detect stale tables. `python3 -B scripts/cli_schema.py` regenerates the CLI help and completion files. All three are maintainer tools; installation requires no Python.

Earlier scripts that wrote whole pin-only releases, prose included (`release_prepare.py`, `release_register.py`, `release_validate.sh`), were removed with the practice they served. They are in the history up to 0.20.0.

## Publish

Use the reviewed source commit after both branch CI compiler jobs pass. Add reviewed human notes at `docs/releases/VERSION.md`; they are combined with the generated, verified metadata on the release page. Preserve mixed model results, failed features and untested workflows explicitly.

Merge the release pull request into `main`; nothing is pushed to `main` directly. Then tag the merge commit with a matching annotated tag and push only the tag:

```sh
git fetch origin
git tag -a vX.Y.Z -m "Release X.Y.Z" origin/main
git push origin vX.Y.Z
```

The tag starts a fresh GCC/Clang matrix. The `Publish verified tag` job depends on the entire matrix and receives release write permission only after its success condition is satisfied. `scripts/publish_release.sh` independently verifies that this exact workflow attempt has one completed successful GCC job and one completed successful Clang job for the checked-out commit. It rejects branch/manual/PR contexts, tag/version mismatches, changed checkouts, missing or failed jobs, and a remote tag that differs from the tested commit. It builds strict release assets from that checkout, verifies their checksums, rechecks the remote tag, and creates the release without overwriting existing releases or assets.

Use this automated publication path; do not substitute a manual `gh release create` command. GitHub administrators can still bypass repository automation manually, so this is a guarantee of the documented workflow, not a claim that administrators have lost their GitHub permissions. A failing, cancelled, skipped or incomplete matrix cannot reach the workflow's publication job. GitHub's [job dependency semantics](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#jobsjob_idneeds) underpin that dependency; the publisher also checks the live job evidence.

Inspect the public repository visibility, tag, release notes and downloaded asset hashes. Then test the actual public `curl ... | sh` path on Termux with an isolated root. A successful local build does not prove the public asset names, redirects or install command are correct. Record that result in the release engineering evidence.

## Daily release source check

A published release pins two downloads in its `compatibility.json`: the Claude Code package from npm, with its SHA-512 integrity and the SHA-256 of the `claude` executable inside it, and the Alpine archive that musl comes from, with its SHA-256. A phone that has them cached never downloads them again. The repository's other checks run only when its code changes. So a source can vanish or change unseen: in October 2026 Alpine replaced the musl package an earlier release pinned, and about three weeks passed before anyone noticed.

The `Release sources` workflow (`.github/workflows/release-sources.yml`) runs once a day. It reads the `compatibility.json` asset of the latest published release, downloads each pinned file and compares its digests (`scripts/check_release_sources.py`). It only reads: it changes no release, pin or installation, makes no model request, and uses no secret beyond the repository's own token.

**When it fails**, the run fails, so GitHub emails the failure, and it opens one issue labelled `release-source-outage` that stays open, without duplicates, until a run passes and closes it. The issue says which download failed and how: an HTTP status such as 404 means the file is gone, and a digest mismatch means it changed. Devices that already installed the release keep working, but a fresh installation or a repair from an empty cache fails until the source is fixed. To respond:

- Check by hand with `python3 -B scripts/check_release_sources.py compatibility.json`, in a checkout of the release's tag.
- If the file is gone, or its digest changed, make a release that pins a source that is served. For musl, see the steps above for moving the musl pin to another Alpine release archive and recording its new digests. For Claude Code, `release_edits.py prepare` moves the pin to the current upstream release.
- If the failure was transient (an npm or CDN outage), the next passing run closes the issue.

**To test the alert**, start the workflow by hand with `musl_url` set to an address that no longer exists, such as `https://dl-cdn.alpinelinux.org/alpine/v3.24/main/aarch64/musl-1.2.6-r2.apk`. The run fails and opens the issue; a normal run afterwards closes it.

GitHub turns off scheduled workflows in a public repository after 60 days without activity; each release counts as activity. If it was turned off, re-enable it under Actions, `Release sources`, "Enable workflow".

## Maintenance policy

Installations follow Anthropic's download channel (`https://downloads.claude.ai/claude-code-releases/latest`, the version `claude update` installs on supported platforms). The channel can lead npm's `latest` tag by hours; `update` then reports that the package is not yet available and the next attempt succeeds. The ARM64 musl package is still acquired from npm and verified against the registry's SHA-512 integrity, and its executable against the SHA-256 in Anthropic's signed manifest. A version Anthropic withdraws is replaced by the next release; `termux-muscle rollback` restores the previous runtime meanwhile.

No job in this repository watches upstream for new versions. The scheduled tracker that opened a testing issue for every new Claude Code version was removed: nothing waits on such an issue any more. One daily job checks that the downloads the latest release already pins are still served; see the next section. To keep a device current, run `termux-muscle update` on whatever schedule suits it; the command changes nothing when the active release is current.

Candidate checks run before activation, on every device, for every version. Preserve a rollback option and bound retained storage without deleting a leased release. A failed check is a reason to keep the working runtime, not to lower the gate.

If an upstream release changes package format, loader requirements, subprocess behavior or its signing key, signed installs or candidate checks fail closed on devices and the pin stays installable. Fix the harness, add a regression and fresh device evidence, and release. An urgent fix still needs evidence for the behavior it changes.

Record release decisions and acceptance evidence in the project's engineering records. Publish sanitized summaries that omit credentials, private paths and raw conversations.
