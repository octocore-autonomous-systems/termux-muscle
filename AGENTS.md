# Agent instructions: termux-muscle

These rules apply to every coding agent working in this repository (Claude Code, Codex and others).
[CONTRIBUTING.md](CONTRIBUTING.md) covers branch names, formatting and tests, and
[docs/releasing.md](docs/releasing.md) covers releases.

## Git

- Work on a branch and open a pull request into `main`. Never push to `main`.
- Merge only when both CI jobs (Linux/gcc and Linux/clang) pass and nothing adverse is attached to
  the pull request.
- The verified-tag workflow creates releases. Never run `gh release create` by hand.

## Branch hygiene

- **At the start of work:** run `git fetch --prune`, `gh pr list --state open` and
  `git rev-list --count main..origin/main`. Fast-forward a local `main` that is behind, and finish
  or report any open pull request left over from earlier work.
- **When merging:** use `gh pr merge <N> --merge --delete-branch`, then delete the local branch and
  any linked worktree made for it. GitHub also deletes head branches on merge in this repository.
- **Before deleting a branch by hand:** confirm that its tip is in `main`
  (`git merge-base --is-ancestor <tip> origin/main`). If it is not, keep the branch and report it.
  Never delete a branch that has an open pull request or is checked out in a worktree.
