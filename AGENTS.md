# tempolang — Agent Guidance

## Landing Changes: Push Directly to `main` (No Pull Requests)

- **Push directly to `main`** (`git push origin main`). **Do NOT open pull requests** on `tempoxyz/tempolang`.
- The merge queue is retired (Dec 2, 2026 ruling by Georgios Konstantopoulos).
- Before pushing to `main`:
  1. Rebase onto the latest `origin/main` (`git fetch origin main && git rebase origin/main`).
  2. If you changed compiler sources (`src-tl/tl0c/`, `seed/FILES`, etc.), rebuild the fixed-point seed with `sh scripts/bootstrap.sh --update` and commit `seed/tlc` and `seed/SHA256`.
  3. Run the relevant local gate checks (`sh scripts/meter.sh --check`, `sh scripts/scorecard.sh --check`, and affected `scripts/test.sh` groups). Both `--check`s first run `sh scripts/markers.sh`, which fails on any merge conflict marker in a tracked file; after any sync or rebase, rerun it on the exact tree you push, and never push with unresolved conflicts.
  4. Use Conventional Commits titles (`type(scope): summary` or `type: summary`).
  5. Push directly to `origin/main`; if non-fast-forward, rebase onto `origin/main` and push again.

