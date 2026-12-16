# How Termux Muscle works, and why

Checked against version 0.25.0. *Italics* mark a defined term.

## The problem

Since version 2.1.113, Anthropic has shipped Claude Code as a native Linux program that does not start on Android as delivered ([issue #50270](https://github.com/anthropics/claude-code/issues/50270), open since April 2026). On Termux an update could leave a launcher and no working program, so every update was a risk.

## The goal

Updating Claude Code on a phone should be a non-event: a new version arrives within hours, and a bad one never replaces a good one.

## The principles

1. **A working installation is never replaced by an unproven one.** A new version is downloaded beside the current one, checked, and started once in a private test folder. Only then does it become current. The previous version is kept, and `termux-muscle rollback` returns to it.
2. **Trust is checked, not assumed.** Every download must match a *fingerprint*: a SHA-256 or SHA-512 number computed from the file's bytes, which any change alters. Claude Code's fingerprint must appear in a list that Anthropic signs; Termux Muscle checks the signature with Anthropic's public key, built into it. On any mismatch nothing changes. Each `claude` start rechecks the installed files.
3. **Anthropic's code stays Anthropic's.** Termux Muscle adds only what Android lacks: the *musl loader* (the program that starts Linux programs like Claude Code, taken from an Alpine Linux release archive), DNS settings and web certificates. By default it points its copy of Claude Code at that loader, and Claude Code runs as an ordinary Termux program. The *PRoot* option runs the downloaded bytes unchanged, but starts each command about three times slower.
4. **A new Claude Code needs no Termux Muscle release.** `termux-muscle update` follows Anthropic's release channel and installs a version once its signature checks out. A Termux Muscle *release* is for changes to Termux Muscle itself.
5. **Every claim needs evidence.** Each release states exactly what was tested, on which phone, and what was not.

## How it is built

Termux Muscle is Bash scripts plus a C helper program. Its maintainer writes it together with AI coding agents: OpenAI's Codex wrote the first versions, and Claude Code joined later. The maintainer sets the design; every change, whoever wrote it, passes the same gates:

- 15 test programs, run by GitHub on every change, with both the gcc and clang compilers, and run again on the phone before every installation;
- each release archive is built twice and must come out identical, byte for byte;
- before a release, a real phone must pass install, update, rollback, removal and a real Claude Code session; the report is kept in [`compatibility/`](../compatibility/);
- GitHub publishes a release only after its tagged commit passes the tests again;
- a daily check confirms that the pinned downloads still exist and still match.

[The engineering record](engineering.md) traces each design decision to the failure that prompted it.

## What it looks like in use

On the project's reference phone, a small service runs `termux-muscle self-update` and `termux-muscle update` every 3 hours and posts an Android notification when it installs something. The service is that phone's setup, not part of Termux Muscle; any scheduler that runs the two commands does the same. Between 2026-10-14 and 2026-12-15 it installed 41 Claude Code versions by itself, from 2.1.296 to 2.1.348, and refused none. Twice a network failure stopped a check, and both times the installed version kept working.

## When something breaks

`termux-muscle doctor` checks health without contacting Anthropic; 7 PASS is healthy. `versions` lists the kept versions, `rollback` returns to the previous one, and `repair --offline` rebuilds the current one from saved downloads.

More: [architecture](architecture.md), [troubleshooting](troubleshooting.md).
