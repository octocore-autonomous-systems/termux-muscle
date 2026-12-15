# How Termux Muscle works

Checked against version 0.24.3. *Italics* mark a defined term.

**1. Why.** Claude Code is built for ordinary Linux. Android lacks two things it needs to start: its *loader* (the program that starts it) and a DNS server list (which turns web names into addresses). Termux Muscle supplies both.

**2. What it installs.** Claude Code, one program file. The *musl loader*, the loader Anthropic's Linux build expects. The manager, `termux-muscle`: Bash scripts plus a C helper program, built on the phone. `claude` then runs through the manager.

**3. Where each comes from.** Claude Code: Anthropic's package on npm, a public software registry. The loader: one file from a release archive of Alpine Linux (a small Linux system), which Alpine keeps for good. The manager: this project's GitHub releases.

**4. How each is checked.** A *fingerprint* (SHA-256 or SHA-512) is a number computed from a file's bytes; any change alters it. Nothing is used unless its fingerprint matches: Claude Code against Anthropic's signed list or the pin, the loader against the pin, the manager's source against the list published beside it. The manager must also build and pass its tests on the phone. On a mismatch, nothing changes. Each `claude` start rechecks the installed files.

**5. Pinned, signed, device-tested.** *Pinned*: each Termux Muscle release carries the fingerprints of one Claude Code (now 2.1.347) and one loader. *Signed*: Anthropic signs each version's fingerprint list; Termux Muscle checks the signature with Anthropic's public key, built into it. *Device-tested*: before release, the pinned version passed install, update, rollback, removal and a real model request on this phone. Newer versions that `update` installs are signed, not device-tested.

**6. Native or PRoot.** *Native*, the default: at install, Claude Code is pointed at its own copy of the loader; Anthropic's code is unchanged. It runs like any Termux program. *PRoot* leaves the downloads untouched and intercepts each request a program makes to Android instead; commands start about three times slower.

**7. Typing `claude`.** The manager marks the current version in use, so cleanup cannot remove it, and rechecks it. It points Claude Code at Termux's DNS list and web certificates, turns off Claude Code's own updater, and starts it.

**8. The phone's update job.** Your phone's setup, not part of Termux Muscle. Every 3 hours the service `tm-auto-update` runs `termux-muscle self-update`, then `termux-muscle update`. It makes no model request. It notifies you of an install, a refused version, or a step that failed three checks in a row.

**9. Update versus release.** `update` reads Anthropic's *latest channel*, a web file naming the newest version. That version becomes current only after its signature and fingerprints check out and it starts cleanly in an empty test folder. So a new Claude Code needs no Termux Muscle release. A *release* changes Termux Muscle itself (a fix, a feature, a new Anthropic key). It is published only after automatic tests and a device test pass.

**10. When something breaks.** `termux-muscle doctor` checks health without contacting Anthropic; 7 PASS is healthy. `versions` lists the kept versions. `rollback` returns to the previous one. `repair --offline` rebuilds the current one from saved downloads.

More: [architecture](architecture.md), [troubleshooting](troubleshooting.md).
