# Contributing to GhostClass

Thank you for your interest in contributing to GhostClass! This guide will help
you understand our development workflow and contribution process.

## Table of Contents

- [Getting Started](#getting-started)
- [Development Workflow](#development-workflow)
- [Versioning System](#versioning-system)
- [Pull Request Process](#pull-request-process)
- [Code Quality & Testing](#code-quality--testing)
- [Build Performance Tips](#build-performance-tips)
- [Commit Messages](#commit-messages)
- [For Maintainers Only](#for-maintainers-only)

## Getting Started

### Prerequisites

- **Docker Desktop** (with WSL2 backend enabled on Windows, or Docker Desktop / Engine on macOS and Linux)
- **VS Code or Antigravity IDE** with the **Dev Containers** extension (or any devcontainer-compatible IDE)
- *(Optional - Windows)* **WSL2** (Ubuntu/Debian) for optimal host integration and SSH relay

### Dev Container Workflow (Recommended)

GhostClass provides an automated Dev Container (`.devcontainer/devcontainer.json` & `.devcontainer/Dockerfile`):

1. **Launch**: Open the repository root in VS Code or Antigravity IDE and select **"Reopen in Container"** (or run `bash .devcontainer/setup-dev-hub.sh` from your terminal).
2. **Auto-Initialization**: Dependencies (`npm ci`, `flutter pub get`), permissions, cache mounts, and the ADB forward bridge daemon are set up automatically via `init_workspace.sh`.
3. **Mobile Debugging**: To debug the Flutter app on a host Android emulator or physical device, run the host bridge on your host machine:
   - **Windows Host**: `.\.devcontainer\Start.ps1`
   - **macOS / Linux Host**: `bash .devcontainer/start.sh`

Complete step-by-step dev container environment setup:
**[Getting Started / Dev Container Setup](../README.md#-getting-started)**.

## Development Workflow

### Available Commands

#### Web Application

```bash
npm run dev              # Development server (HTTP)
npm run dev:https        # Development server (HTTPS, requires certificates)
npm run build            # Production build
npm run lint             # Run ESLint
npm run test             # Run unit tests
npm run test:e2e         # Run end-to-end tests
npm run test:coverage    # Generate coverage report
```

#### Mobile Application

```bash
cd mobile
flutter pub get          # Install dependencies
flutter run              # Run on device/emulator
flutter test             # Run Flutter tests
flutter build apk        # Build Android APK
```

### Making Changes

1. Create a feature branch from `main`
2. Make your changes
3. Write or update tests
4. Run tests and linter:

   ```bash
   npm run test
   npm run lint
   ```

5. Commit with clear messages (see [Commit Messages](#commit-messages))
6. Push and create a Pull Request

**Important**: Component versions are bumped automatically on `git push`! See
[Versioning System](#versioning-system) below.

## Versioning System

GhostClass uses **Trunk-Based Development with Decoupled Component Versioning** (`web`, `mobile`, and `backup`). When you push a feature/fix branch, `.husky/pre-push` compares `origin/main...HEAD`, bumps only the components whose files changed (using the rollover-at-9 rules in [VERSIONING.md](VERSIONING.md) and Conventional Commits), creates a signed commit, and pushes the updated branch.

You can also bump a component manually before pushing:

```bash
npm run version:bump -- --component web --type minor
npm run version:bump -- --component mobile --type patch
```

## Pull Request Process

### Creating a PR

1. Create a short-lived branch from `main` (`feat/*`, `fix/*`, `chore/*`, `hotfix/*`)
2. Push your branch to GitHub (`git push` auto-sets upstream, pushes to GitHub & GitLab, and `.husky/pre-push` creates a signed component bump commit if needed)
3. Open a Pull Request against `main`
4. Fill in the PR template:
   - Description of changes
   - Related issue numbers
   - Testing notes
5. If `main` advances with another PR for the same component, run `git pull origin main` locally (keeping `main`'s bumped version) and `git push` so `.husky/pre-push` bumps to the next version before merging.
6. Request review from maintainers

### PR Checklist

- [ ] Tests pass locally (`npm run test` / `flutter test`)
- [ ] Linter passes (`npm run lint` / `flutter analyze`)
- [ ] Commits are GPG/SSH signed (`git commit -S`)
- [ ] Documentation updated (if needed)
- [ ] Commit messages follow Conventional Commits (see below)

### Review & Merge

1. Automated checks run on your PR (`Build Guard` including `check-pr-versions.js`, path-gated `Tests` / `Mobile Tests` / `CodeQL`)
2. Maintainers review your code
3. Address feedback or requested changes
4. Once approved, maintainer merges (`Create a merge commit` to preserve signed commits); GitHub auto-deletes the remote branch and `.husky/post-merge` / `.husky/post-checkout` cleans up your local branch on next `git checkout main` / `git pull`
5. `release.yml` builds & releases only changed components on `main` (or when a signed `web-v*` / `mobile-v*` / `backup-v*` tag is pushed)

## Code Quality & Testing

### Linting

```bash
npm run lint
```

### Testing

```bash
# Unit tests
npm run test                 # Run once
npm run test:watch           # Watch mode
npm run test:ui              # Interactive UI
npm run test:coverage        # Coverage report

# E2E tests
npm run test:e2e             # Headless mode
npm run test:e2e:ui          # Interactive UI
npm run test:e2e:headed      # See browser
```

### Code Style Guidelines

- Use TypeScript strictly
- Follow existing code patterns
- Write meaningful names
- Add comments for complex logic
- Keep functions small and focused
- Test edge cases and error conditions

## Build Performance Tips

Our Docker builds are optimized with layer caching and conditional ARM64 builds.

### Local Build Testing

```bash
# Build Docker image locally
docker build -t ghostclass:test .

# With build args
docker build \
  --build-arg APP_COMMIT_SHA=$(git rev-parse HEAD) \
  -t ghostclass:test .
```

### CI/CD Build Times

| Build Type   | Platforms     | Time       | Use Case            |
| ------------ | ------------- | ---------- | ------------------- |
| Cached build | AMD64         | ~3-5 min   | Incremental changes |
| Cold build   | AMD64         | ~6-8 min   | Fresh build         |
| Multi-arch   | AMD64 + ARM64 | ~10-15 min | Production releases |

### Performance Features

- **Layer caching**: GitHub Actions cache with `mode=max`
- **Conditional ARM64**: Only built for tag pushes or manual trigger
- **Multi-stage builds**: Optimized layer reuse
- **Dependency caching**: npm dependencies cached separately

To test with ARM64 locally:

```bash
docker buildx build \
  --platform linux/amd64,linux/arm64 \
  -t ghostclass:test .
```

## Commit Messages

Follow Conventional Commits format. `.husky/pre-push` infers each changed component's version bump directly from commit prefixes/footers (see [VERSIONING.md](VERSIONING.md)):

```text
<type>(<scope>): <subject>
```

### Types & Bump Mapping

- `feat`: New feature → **Minor** bump (`4.7.4` → `4.8.0`)
- `fix`: Bug fix → **Patch** bump (`4.7.4` → `4.7.5`)
- `perf` / `refactor` / `chore` / `style` / `test` / `docs` / `ci`: → **Patch** bump (only when component files changed; `.github/`, `docs/`, `scripts/` alone do not bump)
- `type!:` or `BREAKING CHANGE:` footer → **Major** bump (`4.7.4` → `5.0.0`)
- `[skip release]` or `[manual-release]` in commit/PR → Skips auto-release on merge to `main` (for batching PRs into a manual signed tag)

### Examples

```bash
feat(auth): add passkey login support           # minor bump (web)
fix(mobile): handle null response on sync       # patch bump (mobile)
feat(api)!: require signed attestation headers  # major bump (web)
docs: update contributing guide                 # no version bump
```

For multi-line breaking or skip-release commits:

```text
feat(dashboard): add attendance calendar view

Implements a monthly calendar view showing attendance history.
Includes color-coded present/absent indicators and hover tooltips.

Closes #123
```

```text
chore(mobile): prepare offline storage migration

[skip release]
```

## Getting Help

- **Bug Reports**: Use [bug report template](.github/ISSUE_TEMPLATE)
- **Feature Requests**: Use [feature request template](.github/ISSUE_TEMPLATE)
- **Questions**: Open a
  [Discussion](https://github.com/devakesu/GhostClass/discussions)
- **Setup Issues**: Check [SECURITY.md](../SECURITY.md) and `.example.env`

---

## For Maintainers Only

> **⚠️ This section is for repository maintainers with write access only.**\
> External contributors can skip this section entirely.

### Maintainer Tools

#### Infisical Secret Orchestration

- Centralized management via Infisical Dashboard acts as the single source of
  truth, organized into `/build-time`, `/runtime`, and `/ci` folders.
- While GitHub Actions (`/build-time` and `/ci`) use Native Integrations,
  Coolify production runtime environments inject `/runtime` secrets dynamically
  into memory at boot time using the Infisical CLI wrapper.
- Eliminates manual script execution and plaintext storage on disk.
- External contributors don't need access to Infisical to submit code.

### Version Management

- **Web (`web-vX.Y.Z`)**: Version stored in `package.json` (`package-lock.json`, `public/openapi/openapi.yaml`), injected as `APP_VERSION` at Docker build time.
- **Mobile (`mobile-vX.Y.Z`)**: Version stored in `mobile/pubspec.yaml` (`X.Y.Z`), with Play Store `versionCode` supplied by CI (`--build-number=${{ github.run_number }}`).
- **Backup (`backup-vX.Y.Z`)**: Version stored in `backup/VERSION`.
- **Mobile Update Policy**: `MIN_APP_VERSION` and `LATEST_APP_VERSION` are managed dynamically in Infisical `/runtime` and read by `/api/security/attestation`.
- **Signed Component Tags**: Push `git tag -s web-vX.Y.Z` (or `mobile-v*` / `backup-v*`) to cut a tag-verified release, or include `[skip release]` in a merge commit to batch PRs before tagging.

---

## License

By contributing, you agree that your contributions will be licensed under the
project's GPLv3 license.

---

Thank you for contributing to GhostClass! 🚀
