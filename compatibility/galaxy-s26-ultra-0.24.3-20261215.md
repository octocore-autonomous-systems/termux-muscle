# Termux Muscle 0.24.3 on Samsung Galaxy S26 Ultra

On 2026-12-15 UTC, clean commit `11184d7` passed isolated acceptance on
SM-S948U, Android 17 (API 37), ARM64, Termux 0.118.3 from GitHub.
The [machine report](galaxy-s26-ultra-0.24.3-20261215.json) records the
kernel, page size, packages, exact commit and check results.

All 15 C and shell programs passed. The offline suite skipped opt-in real
PRoot/vendor probes and lacked a readable executable Bash owned by another
UID. Device acceptance exercised real startup separately.

The disposable no-link installation used Claude Code 2.1.347 and musl 1.2.6-r3.
Native startup, help, initialization, namespace shell, offline update,
rollback and removal passed. The alternate PRoot backend passed startup
from the verified cache. The live installation fingerprint stayed unchanged.

The native authenticated Bash fixture requested and observed `claude-opus-5-5`.
It completed in 4973 ms with one matching successful tool result, matching
attestation and an untraced tool process. This result applies only to the
tested account and configuration. Model access depends on entitlement,
provider and organization policy.

Interactive, background and screen-off scenarios require manual tests and
were skipped. This run did not test public delivery, command takeover or an
authenticated request through PRoot.
