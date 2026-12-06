# Versioning System

GhostClass uses **Trunk-Based Development with Decoupled Component Versioning**.
Each deployable component maintains its own independent semantic version (`X.Y.Z`) with GhostClass's **rollover-at-9** increment rule for patch and minor numbers.

## Component Versions & Tags

| Component | Source of Truth | Signed Tag Pattern | Release Target |
| :--- | :--- | :--- | :--- |
| **Web** | `package.json` (+ `package-lock.json`, `public/openapi/openapi.yaml`) | `web-vX.Y.Z` | Next.js Docker image (`ghcr.io/<owner>/ghostclass`), injected via `APP_VERSION` |
| **Mobile** | `mobile/pubspec.yaml` (+ `mobile/lib/config/app_config.dart`) | `mobile-vX.Y.Z` | Signed Android APK & Play Store AAB (`--build-number=${{ github.run_number }}`) |
| **Backup** | `backup/VERSION` | `backup-vX.Y.Z` | Backup Runner Docker image (`ghcr.io/<owner>/ghostclass-backup`) |

> **Runtime Mobile Policy (`MIN_APP_VERSION` & `LATEST_APP_VERSION`)**:
> Force-update thresholds and latest advertised mobile versions are managed dynamically in Infisical `/runtime` (`MIN_APP_VERSION`, `LATEST_APP_VERSION`) and served by `/api/security/attestation` without rebuilding Web or Mobile. `APP_NAME` (`"GhostClass"`) and Web's `APP_VERSION` are centralized in code/build config rather than Infisical.

## Component Path Triggers

`scripts/pre-push-bump.js`, `scripts/check-pr-versions.js`, and `.github/workflows/release.yml` share the same component path filters:

| Component | Paths that trigger a bump & release | Paths that do **not** bump |
| :--- | :--- | :--- |
| **Web** | `src/**`, `public/**`, `package.json`, `package-lock.json`, `next.config.ts`, `Dockerfile`, `.dockerignore`, `tsconfig.json`, `postcss.config.mjs`, `components.json`, `next-env.d.ts` | `.github/**`, `scripts/**`, `docs/**`, `.husky/**`, `.devcontainer/**`, `e2e/**`, `mocks/**`, `workers/**`, `supabase/**`, root `*.md` |
| **Mobile** | `mobile/**` | Anything outside `mobile/` |
| **Backup** | `backup/**` | Anything outside `backup/` |

*(Note: `workers/**` and `supabase/**` changes trigger infrastructure deployment in `deploy.yml` without bumping Web/Mobile/Backup versions.)*

## Version Format: `X.Y.Z` (Rollover at 9)

- **X (Major)**: Breaking changes (`type!:` in commit subject or `BREAKING CHANGE:` in body). Can exceed `9`.
- **Y (Minor)**: New features (`feat:` / `feat(scope):`). Rollover at `9` (increments `X` and resets `Y` to `0`).
- **Z (Patch)**: Bug fixes, chores, refactors, perf (`fix:`, `chore:`, `refactor:`, `perf:`, etc.). Rollover at `9` (increments `Y` and resets `Z` to `0`).

### Rollover Examples

| Current Version | Bump Type | New Version | Reason |
| :--- | :--- | :--- | :--- |
| `1.5.5` | Patch | `1.5.6` | Normal increment |
| `1.5.9` | Patch | `1.6.0` | Patch rollover (`Z=9 → Y+1, Z=0`) |
| `1.9.9` | Patch | `2.0.0` | Minor rollover (`Y=9, Z=9 → X+1, Y=0, Z=0`) |
| `10.3.5` | Minor | `10.4.0` | Normal increment |
| `10.9.2` | Minor | `11.0.0` | Minor rollover (`Y=9 → X+1, Y=0`) |

## Automated & Manual Bumping

- **Pre-commit (`.husky/pre-commit`)**: Runs path-filtered `lint-staged --concurrent false` (Prettier, ESLint, `tsc6`, `dart format`, `flutter analyze`) only on matching staged files. Never bumps versions.
- **Pre-push (`.husky/pre-push` → `scripts/pre-push-bump.js`)**: Compares `origin/main...HEAD`. Only changed components whose version still equals `origin/main` are bumped (from component-scoped Conventional Commits), signed with `git commit -S`, and pushed to both GitHub and GitLab automatically.
- **PR Guard (`build-guard.yml` → `scripts/check-pr-versions.js`)**: Verifies changed components are bumped past `origin/main` and do not collide with existing `<component>-v*` tags (exempts `dependabot[bot]` and `[skip release]` / `[manual-release]`).
- **Manual CLI**:

```bash
npm run version:bump -- --component web --type patch
npm run version:bump -- --component mobile --type minor
npm run version:bump -- --component backup --type major
```

## Release Triggers & Batching

- **Auto-release on `main` merge (`release.yml`)**: Path-filters `before..after` and builds/releases only changed components whose `<component>-v<version>` tag does not already exist.
- **Batching PRs (`[skip release]` / `[manual-release]`)**: Include `[skip release]` or `[manual-release]` in a commit message or PR title/body to skip auto-release on merge; `release.yml` scans the full push commit range (`before..after`).
- **Manual Signed Component Tags**: Cut a signed tag on `main` (`git tag -s web-v4.8.0 -m "Web v4.8.0" && git push origin web-v4.8.0`); `release.yml` verifies the tag signature with `git verify-tag` before accessing secrets or building.

## Local Branch Cleanup

- `fetch.prune=true` and `push.autoSetupRemote=true` are enabled in Git config (and `.devcontainer/init_workspace.sh`).
- `.husky/post-merge` and `.husky/post-checkout` run `scripts/prune-branches.js --only-main` to automatically delete local `[gone]` branches after PR merges and `git pull` on `main`.
- Manual sweep: `npm run branches:prune -- --merged --dry-run` (remove `--dry-run` to delete).
