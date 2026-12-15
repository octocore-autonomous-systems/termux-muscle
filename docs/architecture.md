# Architecture and boundaries

Termux Muscle manages Claude Code on native Android Termux. It installs the official Linux ARM64 musl executable with Alpine's musl loader and runs it either as an ordinary process (the native backend, the default) or inside one PRoot namespace. Bash sequences lifecycle commands, and a C helper handles parsing, integrity, owned filesystem state and execution. The helper is compiled on the target device. Vendor payloads are fetched separately with the URLs and digests in `compatibility.json`. Each release's acceptance is recorded in a dated device report, linked from the [device compatibility matrix](device-compatibility.md); earlier reports keep the scope they were written with.

## Why installation needs a manager

Termux uses Android's C library and reports Android to Node/npm. A Linux optional-dependency package is not selected simply because the CPU is ARM64. The incident behind this project had a successful npm postinstall and a wrapper that could not find a platform binary. Repeating postinstall did not provide a missing Android artifact.

Pinning an old JavaScript client restored startup but prevented use of required newer-client features. Protecting the old global package with filesystem permissions also failed: npm could rename and replace the package tree. This project therefore controls its own storage and explicitly selects the upstream musl payload.

## Acquisition and launch

The downloader accepts the official ARM64 musl package, validates archive integrity and ELF requirements, and extracts only selected members into an owned candidate. Selected members must be regular files at their expected archive paths; duplicate or unsafe selected entries are rejected. Unselected archive entries are skipped, including Alpine's libc symlink. Decoded archive data remains bounded even for skipped entries. The Alpine loader has separately pinned archive and loader digests. Cached archives are verified again before reuse. No downloaded npm lifecycle script runs.

The loader comes from Alpine Linux, in the root filesystem archive of one numbered Alpine release for aarch64 (`https://dl-cdn.alpinelinux.org/alpine/vX.Y/releases/aarch64/alpine-minirootfs-X.Y.Z-aarch64.tar.gz`). Alpine publishes such an archive once and keeps it, so the address in a published release stays valid. Only `lib/ld-musl-aarch64.so.1` is taken from the archive; the rest of that file system is skipped and never installed. Releases up to 0.23.0 named the musl package file in Alpine's rolling repository instead. Alpine replaces that file, and removes the old one, whenever it rebuilds musl, and from that day a release that named it could not be installed on a new device. The release gate therefore refuses a package address in a new release. The downloader still accepts one in a receipt, because releases installed by those earlier versions record it and are repaired and rolled back from their receipts and cached archives.

### Which release is installed

`install` and `update` follow Anthropic's release channel unless a version is named: `latest` by default, `stable` on request. The channel file only names a version and authenticates nothing. For any version other than the project pin, the manager downloads that release's `manifest.json` and its detached signature from Anthropic's release bucket, and `gpgv` verifies the signature against Anthropic's release signing key. That key and its fingerprint are compiled into the helper (`src/release_key.h`), so no key is fetched at install time. The manifest lists the SHA-256 of every platform executable, and the executable extracted from the npm package must equal its `linux-arm64-musl` entry.

The verdict comes from `gpgv`'s machine-readable status, read strictly: exactly one good signature, made by the built-in key, over a binary document, with a successful exit. The same key also signs inline documents such as Anthropic's package indexes, so the helper first requires the signature file to be a bare signature packet; a signed document offered in its place is refused whatever the installed `gpgv` would make of it. A good signature from any other key, a damaged signature, a manifest for a different version and an executable with a different digest all leave the current release selected. The receipt of an accepted release records `compatibility_status: signed`, the manifest's SHA-256 and the key fingerprint, and `repair` rebuilds it from that receipt. The project pin needs no signature at install time, because its digests ship in the verified source release. `--allow-unverified` skips the signature for one explicit request and labels the receipt `unverified`.

A channel moves an installation forward only. When it names a release older than the active one, nothing changes; an older release has to be named exactly. If Anthropic replaces its signing key, signed installs fail closed until a Termux Muscle release carries the new key; the pin and `--allow-unverified` remain available meanwhile.

Source archives stay in the cache for the project pin and for every retained release, so those rebuild offline. `update` and `cleanup` remove archives that nothing retained refers to.

### Launch: two backends

Anthropic's executable is built for Linux with musl. It asks the kernel for its loader at `/lib/ld-musl-aarch64.so.1` and reads nameservers from `/etc/resolv.conf`. Android has neither path, and an application can create neither. A release answers that in one of two ways, recorded in its receipt as `backend`; `install` and `update` take `--backend native|proot`, the project default is `backend` in `compatibility.json`, and `termux-muscle versions` shows which each release uses.

| | Native (default) | PRoot |
| --- | --- | --- |
| How the paths are supplied | Once, at installation: the release is prepared to find its own loader and resolver file | On every system call: PRoot traces the process tree and answers for the missing paths |
| Downloaded bytes | Executable: its ELF interpreter path is set to the release's loader; code and data are untouched. Loader: three constants replaced. Both verified against their pinned or signed digests first | Unchanged |
| Processes Claude Code starts | Ordinary Termux processes, as fast as in any Termux shell | Traced; on the reference device process creation is about 3 times slower and file-heavy commands 3 to 5 times slower |
| `/bin/sh`, used for hooks | Android's shell | Termux Bash, mapped |
| `#!/usr/bin/env` and `#!/bin/sh` scripts | Run by termux-exec, as in any Termux shell | Mapped paths |
| `/tmp` | Not writable, as in any Termux shell; `TMPDIR` is | A private directory, mapped |
| Running inside another traced process | Works | Refused |

#### Native

Preparation happens after both downloads are verified byte for byte, and before the candidate's startup checks:

1. **The executable's loader path.** `patchelf --set-interpreter` points the installed executable at `lib/ld-musl-aarch64.so.1` inside its own release directory, and the helper then reads the path back from the file and compares it. The new path is longer than the old one, so patchelf adds one 64 KiB page at the front of the file to hold it and the program headers, and updates the file's own tables for the contents that moved: the program headers, the section headers and the section index of eight symbol entries. Measured on Claude Code 2.1.296, with that one-page shift taken into account, 121 bytes differ, all of them in those tables. Anthropic's code and data are the same bytes, loaded at the same addresses.
2. **The loader's configuration.** Three constants in the release's private copy of the Alpine loader are replaced by others of the same length, each required to occur exactly once: `/etc/resolv.conf` becomes `/proc/self/fd/99`, and `LD_PRELOAD` and `LD_LIBRARY_PATH` become `TM_PRELOAD` and `TM_LIBRARY_PATH`. The result must match `musl.native_loader_sha256` in `compatibility.json`, so the configured loader is pinned exactly like the original.
3. **The resolver object.** `lib/tm-resolver.so` is ours (`src/native/tm-resolver.c`, about twenty lines). When a Claude Code process starts, it opens the resolver file named in `TM_RESOLV_CONF` on descriptor 99, close-on-exec. It defines nothing another module calls and replaces nothing. musl then finds its nameservers through `/proc/self/fd/99`.

The two renamed variables are why the rest of the environment can be left alone. A Termux shell sets `LD_PRELOAD` to termux-exec, an Android library that musl cannot load; a musl program that read it would refuse to start. The private loader does not read it, so it stays in the environment for the Android programs Claude Code runs, where termux-exec does what it does in any Termux shell: it makes `#!/usr/bin/env` and `#!/bin/sh` scripts work. The launcher sets `TM_PRELOAD` to the resolver object, clears `TM_LIBRARY_PATH`, and, when the caller has no `LD_PRELOAD` at all (a service, for instance), supplies Termux's own termux-exec so tools behave as they do in a shell.

The receipt records the SHA-256 of each installed file (`native.binary_sha256`, `native.loader_sha256`, `native.resolver_sha256`) beside the digests of the verified originals, and every launch checks the installed files against it. `repair` re-extracts from the verified cache and prepares the release again. A loader that does not configure to its pinned digest, a patchelf that is missing or fails, and an installation path containing a space or colon (the loader could not name the resolver object) each stop the installation with the active release untouched; `--backend proot` remains available.

Differences from the PRoot backend that a user can meet:

- Hooks run through `/bin/sh`, which is Android's shell and not Bash. A hook that needs Bash should start with `bash -c` or call a script.
- A program Claude Code starts directly, without a shell, cannot be a script whose first line names `/usr/bin/env` or `/bin/sh`: the kernel reads that line and Android has no such path. This mainly concerns MCP servers configured as a bare script path. Name the interpreter as the command (`node`, `python3`), or give the script a Termux shebang (`termux-fix-shebang`).
- `/tmp` is not writable. `TMPDIR` is honoured, and Claude Code's own scratch files follow `CLAUDE_CODE_TMPDIR`, which the launcher points at `TMPDIR` when unset.
- The resolver file is opened when each Claude Code process starts. Editing it in place takes effect at once; replacing the file takes effect for processes started afterwards.

#### PRoot

The runtime keeps the executable and loader bytes unchanged. PRoot maps only the needed paths:

| Process-visible path | Source |
| --- | --- |
| `/lib/ld-musl-aarch64.so.1` | Candidate's verified musl loader |
| `/lib/libc.musl-aarch64.so.1` | The same loader/library |
| `/etc/resolv.conf` | Live Termux resolver file selected for this launch |
| `/bin/sh` | Termux bash |
| `/usr/bin/env` | Termux env utility |
| `/tmp` | Private runtime temporary directory |
| Runtime namespace marker | The selected installation and release identity |

The launcher clears `LD_PRELOAD` and `LD_LIBRARY_PATH` for the whole process tree, because the unmodified loader would read them.

Nested execution recognizes a context bound inside the existing namespace and keeps that session's release pinned. A foreign tracer or conflicting installation context produces a diagnostic. Candidate validation of a PRoot release belongs in a fresh native Termux shell when an existing session is pinned to a different release.

PRoot does not provide root-level isolation, and its tracing has a measured cost. Choose it when the downloaded bytes must run unchanged, or when a workflow depends on its mapped `/bin/sh`, `/usr/bin/env` or `/tmp`.

#### Both

The launcher selects Termux certificates and external ripgrep and disables Claude's unmanaged self-updater. It preserves the caller's arguments, working directory and account configuration. It does not force a public DNS service or overlay all of `/bin`.

Neither backend claims universal Android compatibility or equivalence to a supported desktop installation. Ordinary sessions and bounded test probes have different process-lifetime requirements; terminating a health probe must not imply killing legitimate background work in ordinary use.

## Isolated startup gate

Before promotion, the same bounded checker used by doctor runs version, help and `--init-only`
with private HOME/config/cwd and a clean allowlisted environment. It disables customizations,
hooks, MCP and tools and passes no prompt. System managed-policy presence blocks this automatic
probe rather than executing mandatory hooks. Candidate failure leaves current selection and
command ownership unchanged. Normal launches continue to preserve user configuration; the
separate [migration scan](migration.md) is advisory and never rewrites it.

## Installation and update transactions

An installation has a private identity and an atomic state record. New candidates are prepared at permanent release paths. Promotion changes the state record after checks pass, keeping the prior working release available. Shared leases protect releases in use; an exclusive maintenance lock prevents concurrent mutations and is released by the operating system after process death.

Cleanup removes only owned, inactive releases and preserves current, previous and leased releases. Recovery checks interrupted work instead of treating the mere presence of a lock file as proof that an updater is running. Hash mismatches fail closed; an arbitrary directory is never treated as an installation to delete.

Management-tool updates are separate from runtime updates. The curl bootstrap fetches a versioned source archive and checksum manifest over HTTPS, verifies the exact named asset, then validates its predictable paths and regular-file/directory types before extraction into private temporary storage. It builds with make and runs offline C/Bash tests before invoking the bootstrap entry point. Reproducible ordering, timestamps and permissions make identical source produce identical source-release bytes; binaries built by different toolchains need not be identical.

Installed Bash entries invoke a stable C dispatcher. It selects and leases a versioned tool directory before starting Bash, so a concurrent self-update cannot remove the code a command is using. Tool publication and removal have recovery journals; current, previous and leased tool versions are retained. Self-update builds and tests the downloaded source before taking the publication lock. Changed entry points and unsupported metadata schemas are preserved with an error instead of being overwritten.

The self-update command checks the published management version before downloading its installer. An equal version exits 2 (`already_current`) and an older target exits 3 (`target_older`), each with a notice and no installer download, unless `-f` or `--force` is requested. Successful installation exits 0; update failures exit 1. The compatibility guard still rejects forced in-place changes below 0.2.0: 0.1.x tooling cannot read regular-manual ownership records. This is a guard in the current manager, not a universal minimum-reader enforcement mechanism. Directly executing a retained old installer bypasses it and is unsupported; an old bootstrap can partially publish old tooling before discovering an incompatible record. Recovery uses the newer verified installer, or the current manager's uninstall before intentionally installing an older manager. Claude runtime rollback is separate and remains available when a previous runtime exists.

The C helper links installed json-c, libarchive and OpenSSL libraries. Local compilation adapts our helper to the target compiler, Bionic and Termux prefix. It does not compile Claude Code, supply a missing vendor ABI, or prove compatibility with a different Android kernel. Clang and the build tools add installation footprint; the installer does not remove a user's compiler or shared libraries afterward. Python is not required for installation, execution, builds or `make check`; only the maintainer checks that CI also runs use Python 3.

Checksums detect mismatched or damaged downloads against the published metadata. Because that metadata is fetched from the same release source, it is not an independent signature or protection against a compromised maintainer account.

## User data and command ownership

Claude Code retains control of its authentication and application data. The manager does not rewrite credentials, Claude settings, projects or shell startup files. Ordinary use is `claude` and `claude auth login`; the manager's `run` command remains available for explicit roots, opt-out installations and diagnosis.

Normal installation first validates and activates the runtime, then registers `$PREFIX/bin/claude`, `$HOME/.local/bin/claude` and the first existing executable `claude` found elsewhere on PATH. A replaced regular file's bytes and mode, or a symlink's literal target, are recorded before replacement. This covers a custom executable that shadows the prefix command. It does not rewrite parent-shell aliases/functions or invalidate that shell's command cache. The installer verifies executable PATH selection and reports affected entries.

Each entry has its own recoverable transaction. Several command entries are not a single atomic filesystem operation: a later conflict can leave earlier entries managed. A reported partial failure therefore requires inspection and retry or owned uninstall, not deletion of restoration records. Subsequent runtime updates do not silently reclaim commands another program has changed.

`--no-link` installs a runtime without changing Claude command entries. Bootstrap `--no-install` installs only the management tool and manual; it never redirects Claude to an installation without a runtime. The manager gets one convenience entry, `$PREFIX/bin/termux-muscle`, which Termux always has on PATH; `$HOME/.local/bin/termux-muscle` is used only when an unrelated command holds the prefix entry. Both preserve unrelated commands named `termux-muscle`, and the full owned manager path remains available when a convenience entry conflicts. Releases before 0.22.0 registered both entries; bootstrap now restores an owned `$HOME/.local/bin` entry through its journal once the prefix entry is owned, and leaves an unjournaled one alone.

Uninstall restores an original command only while its managed replacement remains unchanged and owned. It preserves later foreign changes and retains their original backups and recovery explanation. Cleanup and uninstall never use command ownership as authority over Claude account data or Termux packages.

A running client, a healthy installation and a working account are separate states. Network/authentication failures do not justify deleting a runtime, replacing a token or claiming that installation failed. Paid model probes are explicit and report the exact model observed.

## One installed manual

The installer obtains Termux's `mandoc` package, which supplies `man`, and installs one manual page at `$PREFIX/share/man/man1/termux-muscle.1`. This is a copied regular file with an ownership snapshot, rather than a symlink into a versioned tool directory. The regular file is discoverable by Termux's manual index. Publication, refresh and removal use targeted index operations for this page.

Self-update refreshes a manual only while its contents and permissions match its recorded owned state. An unrelated pre-existing manual or a later foreign replacement is preserved, and the versioned manual can still be read by its full pathname. The same ownership rules govern removal and eligible restoration. The installer does not rewrite MANPATH or shell startup files, and uninstall leaves `mandoc` and other shared Termux dependencies installed.

## Scope of support

The compatibility matrix is evidence for named configurations and checks. ARM64 is required by this backend. Android release, kernel, page size, Termux build and vendor restrictions can all affect behavior. Hardware identity provides context; it is not a substitute for these software details.

MCP transports, hooks, terminal behavior, cross-session messaging, Android background-process limits and authenticated tool execution require their own evidence. A successful `--version` proves only that startup path. We add support claims when reproducible tests establish them and keep FAIL and SKIP visible.

`versions` inspects retained runtime releases and `rollback` selects the previous validated one. `versions --available` lists the Claude Code releases that can be installed (`--all` for every one), and `install` or `update --claude-version X.Y.Z|latest|stable|pinned` selects one. Keeping a chosen release regardless of the `cleanup --keep` retention count is not implemented.
