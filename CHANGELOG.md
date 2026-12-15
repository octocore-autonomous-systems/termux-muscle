# Changes

## 0.25.0

- Reword the `versions` listings. Both views open with a line about the active release, such as `Active: 2.1.347, verified by Anthropic's signature.`; `versions --available` starts with `Up to date.` or `Update available: X.Y.Z.` A release kept for rollback reads `kept for rollback` instead of `installed`, and the pin reads `pinned · tested on the project's phone`. The notes name only Anthropic's `latest` and `stable` channels, and the eight-line footer is two lines; its explanation moved to `versions --help`. Both `--json` outputs are unchanged.
- Check every day that the downloads the latest release pins (the Claude Code package and the musl archive) are still served with their recorded digests. A failure emails the maintainer and opens one issue until a later run passes. The check runs on GitHub and changes nothing on devices.
- Correct stale and wrong documentation: the loader description, the man page's `install --link`, version selection in the architecture notes, the dependency list, the troubleshooting and testing pages, and the musl build date in the 0.23.0 notes (2026-10-21).
- Keep the Claude Code pin at 2.1.347. The musl pin, installation formats and runtime behavior are unchanged.

On 2026-12-15, all 15 test programs passed on clean commit `c28af7d`.
Isolated lifecycle checks, the native authenticated Opus 5.5 Bash fixture
and PRoot startup passed on the Galaxy S26 Ultra. See the
[device report](compatibility/galaxy-s26-ultra-0.25.0-20261215.md) for scope and skips.

## 0.24.3

- Fix `termux-muscle self-update` to 0.24.2, which failed in its local test stage. A transcript test wrote a file larger than the 64 MiB limit self-update applies while testing; it now counts that output through a pipe.
- Run the test suite under the same 64 MiB file-size limit in `make check` and CI, so tests run under the same conditions as a self-update.
- Keep the Claude Code pin at 2.1.347. The musl pin, outputs, formats and runtime behavior are unchanged.

On 2026-12-15, all 15 test programs passed on clean commit `11184d7`.
Isolated lifecycle checks, the native authenticated Opus 5.5 Bash fixture
and PRoot startup passed on the Galaxy S26 Ultra. See the
[device report](compatibility/galaxy-s26-ultra-0.24.3-20261215.md) for scope and skips.

## 0.24.2

- Name the limits, layouts and statuses that the C source repeated as bare numbers: ELF, archive, digest, metadata, transcript, transfer, storage, release-gate and command-layout limits, child and probe statuses, standard descriptors and probe budgets. Each changed threshold is tested on both sides.
- Name the test fixtures' layouts and budgets, and give each shell mock named statuses that separate requests that must never happen from simulated failures. The mocks are tested directly.
- Keep the Claude Code pin at 2.1.347. The musl pin, outputs, formats and runtime behavior are unchanged.

On 2026-12-15, all 15 test programs passed on clean commit `6025038`.
Isolated lifecycle checks, the native authenticated Opus 5.5 Bash fixture
and PRoot startup passed on the Galaxy S26 Ultra. See the
[device report](compatibility/galaxy-s26-ultra-0.24.2-20261215.md) for scope and skips.

## 0.24.1

- Name the offline patchelf fixture's arguments and results. Report failing operations on stderr and test the parent's error handling.
- Document numeric constants and add an optional C review command for contributors.
- Add maintainer tooling for release preparation, evidence registration and prose checks.
- Move the Claude Code pin to 2.1.347 and retain 2.1.329 in pin history. The musl pin and runtime behavior are unchanged.

On 2026-12-14, all 15 test programs passed on clean commit `7376c29`.
Isolated lifecycle checks, the native authenticated Opus 5.5 Bash fixture
and PRoot startup passed on the Galaxy S26 Ultra. See the
[device report](compatibility/galaxy-s26-ultra-0.24.1-20261214.md) for scope and skips.

## 0.24.0

- **New installations no longer break when Alpine rebuilds musl.** Termux Muscle takes the musl loader from Alpine Linux and checks it against a pinned SHA-256. Up to 0.23.0 the pin named the musl package file in Alpine's rolling repository (`v3.24/main/aarch64/musl-VERSION.apk`). Alpine replaces that file, and removes the old one, whenever it rebuilds musl; from that day a first installation, and any install, update or repair on a device without the file in its cache, stopped at `download_failed`. That happened to 0.22.0 after Alpine published 1.2.6-r3 on 2026-10-21, and 0.23.0 repaired it on 2026-11-13 only by moving the pin. The pin now names the root filesystem archive of a numbered Alpine release, `alpine-minirootfs-3.24.4-aarch64.tar.gz`, which Alpine publishes once and keeps. Its loader is byte for byte the one 0.23.0 pins, so `musl.loader_sha256` and `musl.native_loader_sha256` are unchanged; `musl.url` and `musl.sha256` move. Only `lib/ld-musl-aarch64.so.1` is taken from the archive, and an archive whose `lib` is a link is refused. The download grows from about 0.4 MB to about 4 MB.
- **The release gate refuses a package address for musl in a new release.** The downloader still reads one in a receipt, because releases installed by 0.23.0 and earlier record it and are repaired and rolled back from their receipts and cached archives. A receipt written by 0.24.0 names the release archive, which 0.23.0 and earlier cannot read: going back to an older Termux Muscle cannot repair or roll back a release installed by 0.24.0.
- `docs/troubleshooting.md` describes the `download_failed` of a first installation with 0.23.0 or earlier; `docs/architecture.md` and `docs/releasing.md` describe the new musl source and how to move its pin.
- **The tested pin moves to Claude Code 2.1.329** (`claude.pinned_since` **0.24.0**), the release Anthropic's `latest` channel names; the executable's SHA-256 is the `linux-arm64-musl` checksum in Anthropic's signed manifest for 2.1.329. 2.1.323 joins `pin_history` with its 0.23.0 report.

- Verify **Opus 5.5** on the new pin and the musl release archive, on the native backend, with an exact authenticated Bash-tool fixture whose tool process is untraced; start the PRoot backend from the same verified cache.

[Galaxy S26 Ultra evidence from 2026-11-20 UTC](compatibility/galaxy-s26-ultra-0.24.0-20261120.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `9a0f67f`, run from inside a native-backend Claude Code session. Install from an empty cache, which downloads musl from the Alpine 3.24.4 release archive, isolated startup, authenticated tools, offline update/rollback and removal passed on the native backend on Claude Code 2.1.329 with musl 1.2.6-r3, and the PRoot backend passed its startup checks. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite.

## 0.23.0

- **The version listings say what a user needs to know.** `versions --available` labelled every release that was not a project pin `unverified`. On a healthy device that put "unverified" on every recent row, including the active one, and read as a fault. It described this project's device-test history, not the release: Anthropic signs each one, and `update` installs it only after that signature verifies and the startup checks pass. The listing now has an `ON THIS DEVICE` column (`active`, `installed`) and a `NOTES` column with Anthropic's channels, the device-tested pin, `deprecated by Anthropic`, `no longer published`, and `installed without the signature check` only for a release really installed with `--allow-unverified`. The default text view shows the ten newest releases plus the pin and the installed ones; `--all` adds every release and marks those earlier Termux Muscle versions were device-tested with. The footer explains the checks in plain words. `versions --available --json` is unchanged.
- **`termux-muscle versions` says what verified each installed release.** Its columns are now `Role`, `Claude Code`, `Backend` and `Verified by`, with `Anthropic's signature`, `this project's device-tested pin` or `nothing (installed with --allow-unverified)` where it printed `signed`, `pinned` or `unverified`. A script that read the backend from the fourth column must read the third. `versions --json` is unchanged.
- **The tested pin moves to Claude Code 2.1.323** (`claude.pinned_since` **0.23.0**), the release Anthropic's `latest` channel names; the executable's SHA-256 is the `linux-arm64-musl` checksum in Anthropic's signed manifest for 2.1.323. 2.1.299 joins `pin_history` with its 0.22.0 report.
- **The musl pin moves to 1.2.6-r3, which repairs new installations.** Alpine 3.24 replaced `musl-1.2.6-r2.apk` with `musl-1.2.6-r3.apk` and no longer serves the old file, so the pinned download returned 404: a first installation of 0.22.0, and any install or update on a device without the archive in its cache, stopped at `download_failed`. Devices that already had the archive cached were unaffected. The new archive's SHA-256, its loader's SHA-256 and the configured native loader's SHA-256 are pinned as before; the archive carries Alpine's signature (key `alpine-devel@lists.alpinelinux.org-616ae350`), which verifies, and three Alpine mirrors serve identical bytes.
- Verify **Opus 5.5** on the new pin and the new musl, on the native backend, with an exact authenticated Bash-tool fixture whose tool process is untraced; start the PRoot backend from the same verified cache.

[Galaxy S26 Ultra evidence from 2026-11-13 UTC](compatibility/galaxy-s26-ultra-0.23.0-20261113.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `5142f9f`, run from inside a native-backend Claude Code session. Install from an empty cache, isolated startup, authenticated tools, offline update/rollback and removal passed on the native backend on Claude Code 2.1.323 with musl 1.2.6-r3, and the PRoot backend passed its startup checks. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite.

## 0.22.0

- **The manager has one PATH entry.** Installation linked `termux-muscle` into both `$PREFIX/bin` and `~/.local/bin`. Both are on PATH, so `type -a termux-muscle` found it twice and `compgen -c termux-`, the list behind Bash command-name completion, printed it twice. The manager is now linked only into `$PREFIX/bin`, which Termux always has on PATH; `~/.local/bin/termux-muscle` is used only when an unrelated command already holds the prefix entry. Upgrading restores (removes) the owned `~/.local/bin` entry earlier releases created, through its ownership journal; a link there that Termux Muscle does not own is left alone. Claude command entries are unchanged. A shell that cached the old path needs `hash -r` or a new shell.
- **The tested pin moves to Claude Code 2.1.299** (`claude.pinned_since` **0.22.0**), the release Anthropic's `latest` channel names; the executable's SHA-256 is the `linux-arm64-musl` checksum in Anthropic's signed manifest for 2.1.299. 2.1.296 joins `pin_history` with its 0.21.1 report. Musl stays at **1.2.6-r2**.
- Verify **Opus 5.5** on the new pin, on the native backend, with an exact authenticated Bash-tool fixture whose tool process is untraced; start the PRoot backend from the same verified cache.

[Galaxy S26 Ultra evidence from 2026-10-14 UTC](compatibility/galaxy-s26-ultra-0.22.0-20261014.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `6fdb9a3`, run from inside a native-backend Claude Code session. Install, isolated startup, authenticated tools, offline update/rollback and removal passed on the native backend on Claude Code 2.1.299, and the PRoot backend passed its startup checks. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite.

## 0.21.1

- **The test suite passes inside a Claude Code session.** On the native backend a session hands its commands `TM_RESOLV_CONF`, `SSL_CERT_FILE` and `CLAUDE_CODE_TMPDIR`. The launcher honours the first two as overrides and keeps the third, so `make check` run from such a session failed `tests/test_runtime.sh` with "missing precise bind": its fixture launches used the session's resolver and certificate paths. The test runner now clears the three variables before any test program runs, and a regression test covers it. The installer runs the same suite, so `install.sh` and `termux-muscle self-update` started from inside a session were refused at "local tests failed"; they now proceed. A plain Termux shell, CI and the device's scheduled update never set these variables and were unaffected.
- No runtime change: `tm-core run` still honours `TM_RESOLV_CONF` and `SSL_CERT_FILE`. The pin stays at Claude Code **2.1.296** (`claude.pinned_since` **0.20.0**) and musl at **1.2.6-r2**.

- Verify **Opus 5.5** on the pin, on the native backend, with an exact authenticated Bash-tool fixture whose tool process is untraced; start the PRoot backend from the same verified cache.

[Galaxy S26 Ultra evidence from 2026-10-13 UTC](compatibility/galaxy-s26-ultra-0.21.1-20261013.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `618677f`, both run from inside a Claude Code session on the native backend, where the suite failed at 0.21.0. Install, isolated startup, authenticated tools, offline update/rollback and removal passed on the native backend and the PRoot backend passed its startup checks. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite.

## 0.21.0

- **Updates follow Anthropic's release channel.** `termux-muscle update` (and `claude update`) installs the version Anthropic's `latest` channel names; `--claude-version stable`, `pinned` or `X.Y.Z` chooses otherwise. A release other than the pin is admitted only when Anthropic's detached signature on its `manifest.json` verifies against the release key built into the manager and the executable has the SHA-256 that manifest signs; `--allow-unverified` is the only way past that. A channel never replaces the active release with an older one. A new Claude Code version no longer needs a Termux Muscle release.
- **Claude Code runs without PRoot by default.** The new native backend prepares a release once, at installation: it sets the executable's loader path, configures a private copy of the musl loader and installs a small resolver object. Claude Code and the commands it runs are then ordinary, untraced Termux processes. Measured through the Bash tool on the reference device, process creation is about 3 times faster than under PRoot and file-heavy commands 3 to 5 times faster. The PRoot backend is unchanged and selectable per release with `--backend proot`; `versions` shows each release's backend. Three differences are documented: hooks run through Android's `/bin/sh`, a script started without a shell cannot use a `/usr/bin/env` shebang, and `/tmp` is not writable.
- **The source cache is pruned.** `update` and `cleanup` remove cached archives that neither the pin nor a retained release refers to. Earlier versions kept every archive they ever downloaded.
- The pin stays at Claude Code **2.1.296**, now as the device-tested baseline, and `claude.pinned_since` stays **0.20.0**. Musl stays at **1.2.6-r2**; `musl.native_loader_sha256` pins the configured loader.
- `gpgv` and `patchelf` become prerequisites, and the installer adds them. Device reports record the backend and both package versions.
- Removed: the scheduled upstream tracker and the pin-only release helpers (`release_validate.sh`, `release_prepare.py`, `release_register.py`). `release_live_upgrade.sh` now follows the channel, and `tm-core native-loader-sha256` names the digest to pin for a loader.

- Verify **Opus 5.5** on the pin, on the native backend, with an exact authenticated Bash-tool fixture whose tool process is untraced; start the PRoot backend from the same verified cache.

[Galaxy S26 Ultra evidence from 2026-10-10 UTC](compatibility/galaxy-s26-ultra-0.21.0-20261010.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `5026120`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing on the native backend and the PRoot backend passing its startup checks. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; the host probes passed separately the same day. The report also records an update through Anthropic's live channel and signature in a disposable root, and the timings of both backends.

## 0.20.0

- Move the default pin from Claude Code **2.1.295** to **2.1.296**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.295** in `pin_history` as formerly pinned by **0.19.0**, backed by the 0.19.0 maintainer report; set `claude.pinned_since` to **0.20.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-10-09 UTC](compatibility/galaxy-s26-ultra-0.20.0-20261009.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `b245cf2`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance. Claude Code 2.1.296 exposed no Termux Muscle defects, so this release changes no harness code.

## 0.19.0

- Move the default pin from Claude Code **2.1.294** to **2.1.295**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.294** in `pin_history` as formerly pinned by **0.18.0**, backed by the 0.18.0 maintainer report; set `claude.pinned_since` to **0.19.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-10-08 UTC](compatibility/galaxy-s26-ultra-0.19.0-20261008.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `02143d1`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance. Claude Code 2.1.295 exposed no Termux Muscle defects, so this release changes no harness code.

## 0.18.0

- Move the default pin from Claude Code **2.1.293** to **2.1.294**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.293** in `pin_history` as formerly pinned by **0.17.0**, backed by the 0.17.0 maintainer report; set `claude.pinned_since` to **0.18.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-10-08 UTC](compatibility/galaxy-s26-ultra-0.18.0-20261008.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `928fc47`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance. Claude Code 2.1.294 exposed no Termux Muscle defects, so this release changes no harness code.

## 0.17.0

- Move the default pin from Claude Code **2.1.292** to **2.1.293**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.292** in `pin_history` as formerly pinned by **0.16.0**, backed by the 0.16.0 maintainer report; set `claude.pinned_since` to **0.17.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-10-07 UTC](compatibility/galaxy-s26-ultra-0.17.0-20261007.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `a55bf32`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance. Claude Code 2.1.293 exposed no Termux Muscle defects, so this release changes no harness code.

## 0.16.0

- Move the default pin from Claude Code **2.1.291** to **2.1.292**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.291** in `pin_history` as formerly pinned by **0.15.0**, backed by the 0.15.0 maintainer report; set `claude.pinned_since` to **0.16.0**.
- Add maintainer helpers for pin-move releases (`scripts/release_validate.sh`, `release_prepare.py`, `release_register.py`, `release_public_verify.sh`, `release_live_upgrade.sh`), described in `docs/releasing.md`, with an offline regression test in CI that replays the next pin move. They ship in the source archive for the first time; the installed harness is unchanged.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-10-06 UTC](compatibility/galaxy-s26-ultra-0.16.0-20261006.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `60df571`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance. Claude Code 2.1.292 exposed no Termux Muscle defects, so this release changes no harness code.

## 0.15.0

- Move the default pin from Claude Code **2.1.289** to **2.1.291**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.289** in `pin_history` as formerly pinned by **0.14.0**, backed by the 0.14.0 maintainer report; set `claude.pinned_since` to **0.15.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-10-06 UTC](compatibility/galaxy-s26-ultra-0.15.0-20261006.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `81836f6`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance. Claude Code 2.1.291 exposed no Termux Muscle defects, so this release changes no harness code.

## 0.14.0

- Move the default pin from Claude Code **2.1.288** to **2.1.289**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.288** in `pin_history` as formerly pinned by **0.13.0**, backed by the 0.13.0 maintainer report; set `claude.pinned_since` to **0.14.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-10-04 UTC](compatibility/galaxy-s26-ultra-0.14.0-20261004.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `d33ec4f`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance. Claude Code 2.1.289 exposed no Termux Muscle defects, so this release changes no harness code.

## 0.13.0

- Move the default pin from Claude Code **2.1.287** to **2.1.288**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.287** in `pin_history` as formerly pinned by **0.12.0**, backed by the 0.12.0 maintainer report; set `claude.pinned_since` to **0.13.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-10-02 UTC](compatibility/galaxy-s26-ultra-0.13.0-20261002.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `f62b5c8`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance. Claude Code 2.1.288 exposed no Termux Muscle defects, so this release changes no harness code.

## 0.12.0

- Move the default pin from Claude Code **2.1.286** to **2.1.287**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.286** in `pin_history` as formerly pinned by **0.11.0**, backed by the 0.11.0 maintainer report; set `claude.pinned_since` to **0.12.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-10-02 UTC](compatibility/galaxy-s26-ultra-0.12.0-20261002.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `b292425`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. This is the first acceptance on Android 17 / API 37. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance. Claude Code 2.1.287 exposed no Termux Muscle defects, so this release changes no harness code.

## 0.11.0

- Move the default pin from Claude Code **2.1.285** to **2.1.286**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.285** in `pin_history` as formerly pinned by **0.10.0**, backed by the 0.10.0 maintainer report; set `claude.pinned_since` to **0.11.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-09-30 UTC](compatibility/galaxy-s26-ultra-0.11.0-20260930.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `c7c923a`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance.

## 0.10.0

- Move the default pin from Claude Code **2.1.284** to **2.1.285**, the current upstream release. Record the official ARM64 musl npm tarball, its registry SHA-512 integrity and the extracted executable SHA-256, independently checked against the downloaded archive. The vendor payload is unmodified; musl stays at **1.2.6-r2**.
- Preserve **2.1.284** in `pin_history` as formerly pinned by **0.8.0 to 0.9.0**, backed by the 0.9.0 maintainer report; set `claude.pinned_since` to **0.10.0**.

- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool fixture.

[Galaxy S26 Ultra evidence from 2026-09-29 UTC](compatibility/galaxy-s26-ultra-0.10.0-20260929.md) covers all 15 test programs and fresh maintainer acceptance from clean commit `efcf02e`, with install, isolated startup, authenticated tools, offline update/rollback and removal passing. The live installation was unchanged. Optional runtime host probes and the unavailable cross-UID fixture were skipped in the deterministic suite; real vendor startup and namespace checks passed in acceptance.

## 0.9.0

- Carry the Claude Code pin history. `compatibility.json` gains `claude.pinned_since`, the project release that first pinned the current version, and `pin_history`, one entry per earlier pin naming its exact version, the first and last project releases that pinned it, its acceptance date and the maintainer report of the last of those releases. The 0.8.0 tree records 2.1.270 (0.1.0 to 0.3.2) and 2.1.283 (0.4.0 to 0.7.0).
- `versions --available` labels a formerly pinned release `formerly pinned (first to last)` instead of `unverified`, always lists it alongside the pinned, active and retained releases, and `--json` adds a `formerly_pinned` field per release plus the manifest's `pin_history`. Versions that were never accepted stay `unverified`, and installing anything other than the pin still needs `--allow-unverified`.
- The release gate validates every history entry against its report (version, project release, maintainer provenance, all required lifecycle checks PASS, dates) and refuses a manifest that leaves any `docs/releases/X.Y.Z.md` older than `pinned_since` uncovered, so moving the pin without appending the outgoing version fails closed. Release notes gain a pin history table.

The Claude Code pin stays at **2.1.284** and musl at **1.2.6-r2**, with unchanged digests.

[Galaxy S26 Ultra evidence from 2026-09-29 UTC](compatibility/galaxy-s26-ultra-0.9.0-20260929.md) covers `make check` (all 15 test programs passed in a native Termux shell, including the pin history regressions) and maintainer acceptance from a clean checkout of the tested commit, including one bounded authenticated Opus 5.5 shell-tool workflow, with the live installation unchanged.

## 0.8.0

- Move the default pin from Claude Code **2.1.283** to **2.1.284**, the current upstream release, recording its official npm tarball URL, the registry SHA-512 integrity value and the SHA-256 of the extracted vendor executable. Both digests were confirmed against registry.npmjs.org and by a real acquisition run on a Galaxy S26 Ultra, and the executable digest was reproduced by extracting the cached archive again. The payload is unmodified; musl stays at **1.2.6-r2** with unchanged digests.
- Document **Sonnet 5.5** (`claude-sonnet-5-5`), which Anthropic's model configuration reference documents as requiring Claude Code **2.1.284 or later**. The 2.1.283 pin was below that minimum, so a default installation could not select the model. Refresh the documentation review date to 2026-09-29.
- Verify **Opus 5.5** on the new pin with an exact authenticated Bash-tool workflow. Sonnet 5.5 and Fable 5.1 are documented, not verified.

[Galaxy S26 Ultra evidence from 2026-09-29 UTC](compatibility/galaxy-s26-ultra-0.8.0-20260929.md) covers `make check` (all 15 test programs passed in a native Termux shell) and maintainer acceptance from a clean checkout of the tested commit, including one bounded authenticated Opus 5.5 shell-tool workflow, with the live installation unchanged.

## 0.7.0

- Regroup `termux-muscle --help` by what each command acts on: **Claude Code** (install, run, update, rollback, repair, versions, cleanup, link), **Termux Muscle** itself (self-update, uninstall, help) and **Troubleshooting** (doctor, test, migration), which checks the device, the manager and Claude Code together. The overview adds default paths for `--root` and `--prefix` and a short list of common tasks. Command names and options are unchanged.
- Move details from the old overview's closing paragraph to the command they belong to: self-update exit statuses and progress in `self-update --help`, version selection in `install --help` and `update --help`.
- Add `termux-muscle help COMMAND`, which prints the same text as `COMMAND --help`. Bash completion completes the command name.
- `--version` adds a second line naming the active Claude Code release, such as `Claude Code 2.1.283 (active)`. The first line is unchanged, and a fresh or damaged installation prints only that line.
- Add `versions --available`, which lists Claude Code releases published for the ARM64 musl package, newest first with release dates, labelled pinned or unverified, active or retained, and with upstream tags such as `latest`. It shows the ten newest plus every pinned, active or retained release; `--all` lists all and `--json` prints a `termux-muscle.available.v1` object. It reads one registry document and never downloads archives or changes state. Installing a version other than the pin still needs `--allow-unverified`.

The Claude Code pin stays at **2.1.283** and musl at **1.2.6-r2**, with unchanged digests.

[Galaxy S26 Ultra evidence from 2026-09-27 UTC](compatibility/galaxy-s26-ultra-0.7.0-20260927.md) covers `make check` (all 15 test programs passed) and maintainer acceptance from a clean checkout of the tested commit, including one bounded authenticated Opus 5.5 shell-tool workflow.

## 0.6.0

- Show signs of life during a quiet `self-update` on a terminal. The build shows a spinner with elapsed seconds. During tests, a live status after the dots shows the running program, its position such as `3/15`, and its elapsed seconds, so a slow program is distinguishable from a stall. Each status is erased when its step ends, and wraps follow the terminal width.
- Dots still mean one passed test program. Logs, CI and `--json` transcripts, where the progress output is not a terminal, receive exactly the 0.5.1 dots and totals. Set `TM_SELF_UPDATE_PROGRESS_LIVE=0` to turn the live status off.
- The live status stops at the end of each step, on failure and on HUP, INT and TERM, and also stops by itself if its installer or runner disappears. `tests/test_run.sh` and `tests/test_bootstrap.sh` cover each case.
- The display is drawn by the downloaded installer and test runner, so a 0.5.1 manager shows it on its update to 0.6.0.

The Claude Code pin stays at **2.1.283** and musl at **1.2.6-r2**, with unchanged digests.

[Galaxy S26 Ultra evidence from 2026-09-27 UTC](compatibility/galaxy-s26-ultra-0.6.0-20260927.md) covers `make check` under a simulated quiet self-update, with the live test status observed on a real terminal (all 15 test programs passed, the outer event file untouched), and maintainer acceptance from a clean checkout of the tested commit, including one bounded authenticated Opus 5.5 shell-tool workflow. The build spinner in a published self-update is a post-publication check.

## 0.5.1

- Fix `self-update` and `self-update --json` from 0.5.0, which stopped during tests with `valid source install failed`. The self-update's stage-event and progress variables reached the installer's test programs, and the bootstrap test's nested installer tried to write the caller's event file. The test runner now keeps that state to itself and reports progress alone; a new runner test covers it. `self-update --verbose` was not affected.
- The fix is in the downloaded installer's test runner, so a 0.5.0 manager can update to 0.5.1 with the ordinary quiet `self-update`.

The Claude Code pin stays at **2.1.283** and musl at **1.2.6-r2**, with unchanged digests.

[Galaxy S26 Ultra evidence from 2026-09-27 UTC](compatibility/galaxy-s26-ultra-0.5.1-20260927.md) covers `make check` under a simulated quiet self-update (all 15 test programs passed, the outer event file untouched) and maintainer acceptance from a clean checkout of the tested commit, including one bounded authenticated Opus 5.5 shell-tool workflow. The published quiet self-update is a post-publication check.

## 0.5.0

- Make ordinary `self-update` output concise. It names release verification, local build, tests and installation as each stage starts, prints one dot per passed top-level C or shell test program (wrapping after 60) and ends with passed, skipped and failed program totals. Compiler commands and individual PASS lines go to a private full log, which is kept at the printed path when a stage fails.
- Add `self-update -V/--verbose` to stream the full installer, build and test transcript, and `self-update --json`, which emits one `termux-muscle.self-update.v1` object with the result, exit code, error code and the complete transcript as base64, split into stages when the installer marks them. Exit statuses stay 0/1/2/3.
- Define the command line once in an argparse schema (`scripts/cli_schema.py`, a maintainer tool) that generates `lib/cli_schema.sh`, the source of help text and of the new Bash completion. Install and uninstall manage the completion file.
- **The first `self-update` from 0.4.0 to 0.5.0 still shows the full output.** Quiet mode is requested by the running manager and honored by the downloaded installer, and the 0.4.0 manager does not request it. Later self-updates run by a 0.5.0 or newer manager are concise.
- Clarify the model-check cost in `scripts/maintainer_acceptance.sh`: with a subscription login such as Pro or Max over OAuth the request counts against plan usage and is not billed; with an API key it is billed, capped at $0.50. The report's `total_cost_usd` is Claude Code's estimate at API prices.
- Track upstream Claude Code's ARM64 musl `latest` release every six hours in GitHub Actions, opening one compatibility-testing issue per newer observed version. Preserve closed decisions and maintainer edits; leave compatibility pins and user installations unchanged. Add offline maintainer-tool regressions and manual read-only checks. Its issue checklist runs `scripts/maintainer_acceptance.sh` for device acceptance.

The Claude Code pin stays at **2.1.283** and musl at **1.2.6-r2**, with unchanged digests.

[Galaxy S26 Ultra evidence from 2026-09-27 UTC](compatibility/galaxy-s26-ultra-0.5.0-20260927.md), produced by `scripts/maintainer_acceptance.sh` from a clean checkout of the tested commit, covers private source installation, isolated startup, offline update and rollback, removal with the live installation unchanged, and one bounded authenticated Opus 5.5 shell-tool workflow. Public installer delivery and the quiet self-update output are post-publication checks.

## 0.4.0

- Move the default pin from Claude Code **2.1.270** to **2.1.283**, the current upstream release, recording its official npm tarball URL, the registry SHA-512 SRI integrity value and the SHA-256 of the extracted vendor executable. The payload itself is unmodified; only its identity and digests are recorded here.
- Document **Opus 5.5** (`claude-opus-5-5`, minimum client **2.1.280**) and **Fable 5** (`claude-fable-5`, minimum client 2.1.219) in the compatibility manifest. Opus 5.5 is the reason for the pin move: the 2.1.270 pin is below its minimum client version, so a default installation could not select it. The release gate enforces that every documented model's minimum client version is at or below the pinned version.
- Report a missing `verified_on` in the strict release gate as an absent device-acceptance date rather than as a malformed metadata field. The release is rejected either way; only the reason is now legible.
- Add `scripts/maintainer_acceptance.sh`, which runs the complete maintainer lifecycle (bootstrap, isolated startup, offline update, optional authenticated Bash-tool and exact-model check, offline rollback, uninstall) in a disposable root. It proves the live installation unchanged, writes a device report and previews the release gate. It refuses to run inside a managed Claude Code session and explains why.
- Verify **Opus 5.5** with an exact authenticated Bash-tool workflow on the Galaxy S26 Ultra. The 0.3.2 and earlier Sonnet 5 results, and the 0.1.0 Opus and mixed Fable observations, remain dated evidence for their own releases and are not relabeled.

Musl stays at **1.2.6-r2** with unchanged digests, and the acquisition, startup-acceptance, update, rollback and removal behavior is unchanged.

[Galaxy S26 Ultra evidence from 2026-09-27 UTC](compatibility/galaxy-s26-ultra-0.4.0-20260927.md), produced by the new acceptance script from a clean checkout of the tested commit, covers private source installation, isolated startup, offline update and rollback, removal with the live installation unchanged, and one bounded authenticated Opus 5.5 shell-tool workflow. Acceptance must run from a fresh native Termux shell: the runtime's nested-namespace guard refuses to start a candidate payload from inside a managed Claude Code session. Public installer delivery remains a separate post-publication check.

## 0.3.2

- Reserve `self-update` exit 0 for a completed management update or forced reinstall. Report an equal version with status 2, an older target with status 3, and update failures with status 1; preserve distinct stderr categories and the force override.

Fresh [Galaxy S26 Ultra evidence from 2026-09-24 UTC](compatibility/galaxy-s26-ultra-0.3.2-20260924.md) covers private source installation, offline update/rollback, clean removal, the new status contract and one bounded authenticated Sonnet 5 shell-tool workflow. Public installer delivery remains a separate post-publication check.

## 0.3.1

- Run installer tests against the freshly built 0.3.1 helper even when an older installed manager exports its own helper path into the installer process. This fixes `self-update` from 0.2.0, which stopped safely during the 0.3.0 migration test before changing the manager.
- Preserve all published 0.3.0 assets and history; publish this correction as a separate release.

Fresh [Galaxy S26 Ultra evidence from 2026-09-24 UTC](compatibility/galaxy-s26-ultra-0.3.1-20260924.md) covers private source installation after a retained transient startup-probe failure, offline update/rollback, clean removal and one bounded authenticated Sonnet 5 shell-tool workflow. Public installer delivery remains a separate post-publication check.

## 0.3.0

- Add read-only `migration` advisories for settings loader overrides, legacy plugin/worktree paths, and executable PATH shadowing. Keep private values out of output and leave all user files unchanged.
- Require isolated version, help and non-conversational `--init-only` checks before runtime activation, update or rollback. Doctor uses the same startup checks. Strip inherited account/loader settings, use fresh HOME/config/cwd, disable user customizations, and reject system managed-policy presence rather than executing policy hooks.
- Bound startup time and captured output; retain only sanitized acceptance codes. A failed initialization preserves the active runtime and command links. These checks do not establish authenticated tools, networking, performance or background survival.
- Make `self-update` announce and skip equal or older management versions. `-f` and `--force` permit an intentional compatible reinstall or downgrade; integrity and ownership checks still apply.

This version retains Claude Code **2.1.270** and musl **1.2.6-r2**. [Fresh Galaxy S26 Ultra evidence from 2026-09-24 UTC](compatibility/galaxy-s26-ultra-0.3.0-20260924.md) verifies private source installation, isolated startup, offline update and rollback, removal, and one bounded authenticated Sonnet 5 Bash-tool workflow. It does not reverify ordinary command takeover, indexed manual discovery, public HTTPS delivery, interactive use, background operation or MCP tool calls. The 0.2.0 and 0.1.0 reports remain dated historical evidence.

## 0.2.0

Normal installation now sets up the executable `claude` command after validating and activating the runtime, including the Termux prefix, home-bin entry and a different first executable PATH match. Replaced commands are backed up and restored on uninstall only while their managed replacements remain unchanged and owned.

- Add `--no-link` to preserve Claude command entries; `--no-install` installs only the manager and manual without downloading or redirecting Claude.
- Make the management command available in both `$PREFIX/bin` and `~/.local/bin`, preserving foreign manager commands and reporting the full owned path on conflict.
- Install one regular, owned `termux-muscle(1)` manual with Termux `mandoc`, targeted index updates and ownership-aware refresh/removal. Preserve foreign manuals and installed Termux dependencies.
- Reject management self-update requests below 0.2.0 before invoking an older installer. Directly running an old installer over a newer root remains unsupported; Claude runtime rollback is a separate operation.
- Document the normal `claude auth login` / `claude` workflow and retain direct manager execution for diagnosis or explicit roots.
- Rebuild version-dependent C objects and unit binaries when `VERSION` changes, preventing a mixed-version helper after an incremental build.
- Add the Clang Format 21 contributor hook and CI check, separate from installer prerequisites, and the selected retrofuturistic project illustration with artwork attribution.

This version retains Claude Code **2.1.270** and musl **1.2.6-r2**. Fresh [Galaxy S26 Ultra evidence from 2026-09-15 UTC](compatibility/galaxy-s26-ultra-0.2.0-20260915.md) verifies isolated native source bootstrap, normal command takeover, namespace shell/shebang/ripgrep, indexed manual installation/refresh/removal, runtime update/rollback, failed-update preservation, repair and complete removal. A separate authenticated **Sonnet 5** fixture passed actual Bash-tool, native shell, portable shebang, ripgrep and nested-launcher checks with exact model identity. The tests preserved live-host command entries. Sonnet 5 is the only newly verified model in the 0.2.0 manifest; older Opus and mixed Fable observations remain attributed to **0.1.0 on 2026-09-14**. The companion report keeps native source acceptance separate from public release delivery.

## 0.1.0

Initial Termux Muscle release, targeting Claude Code 2.1.270 and musl 1.2.6-r2 on Android ARM64 with native Termux.

- Install from a checksummed source archive with curl; build the Bash/C manager locally with Clang and make.
- Run the original Anthropic musl executable inside a small PRoot environment using Termux's shell, resolver and certificates.
- Validate candidates before activation; retain a previous release, support offline repair and rollback, and protect running sessions during cleanup.
- Preserve existing launchers, journal explicit replacements, and restore eligible entries on uninstall.
- Build and validate management-tool updates separately from runtime updates.
- Collect local platform and model evidence without uploading it; provide a volunteer issue form and capability matrix.
- Include C unit tests and Bash regression tests for damaged downloads, unsafe inputs, interrupted transactions, locks, leases, command ownership and evidence handling.

The initial compatibility manifest documents Fable 5.1, Opus 5 and Sonnet 5. Exact authenticated results, Samsung Galaxy S26 Ultra / Android 16 / Termux 0.118.3 acceptance, and remaining limitations are recorded in the release's compatibility report and notes. A successful build on another device does not establish workflow compatibility there.

Sonnet 5 and Opus 5 passed exact authenticated checks. Fable 5.1 returned a direct response but automated probes encountered vendor fallback/refusal. Default cross-session messaging was disabled by a vendor UID-mapping check; background/screen-off behavior and actual MCP tool calls remain untested. See the [maintainer report](compatibility/galaxy-s26-ultra-20260914.md) for evidence and limits.
