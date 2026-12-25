# Agent notes

## Releasing Mixper

- Build and publish from this Mac with: `scripts/release.sh <version>` (for example `scripts/release.sh 1.0.0`).
- Prerequisites: clean `master` synced with `origin/master`, Xcode 27.3 + XcodeGen, `gh` authenticated with write access to `KasperLuna/mixper`.
- The script bumps `project.yml` / `CURRENT_PROJECT_VERSION` when `<version>` differs from `MARKETING_VERSION`, regenerates the project, commits `chore: release v<version>`, pushes `master`, runs tests, builds a universal ad-hoc-signed Release app, creates `Mixper-<version>.zip`, writes signed `appcast.json` + `SHA256SUMS`, tags `v<version>`, publishes the GitHub Release, and verifies uploaded assets.
- Preview without publishing: `scripts/release.sh <version> --dry-run --skip-tests`. Other flags: `--skip-tests`, `--force`, `--notes-file <path>`.
- Release key: `~/.config/mixper/release-ed25519.key` (chmod 600, never commit). It must match `AppUpdater.productionPublicKey`; generate a new pair with `scripts/release.sh --init-key` only when rotating keys.
- Keep commits attributed to `KasperLuna <91596795+KasperLuna@users.noreply.github.com>` via repo-local git config; do not change global git config.
- Full release/development details: `docs/DEVELOPMENT.md`. Domain glossary: `CONTEXT.md`.
