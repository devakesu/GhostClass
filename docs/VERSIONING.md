# Versioning System

GhostClass uses **Trunk-Based Development with Decoupled Component Versioning**.
Each deployable component maintains its own independent semantic version (`X.Y.Z`) with GhostClass's **rollover-at-9** increment rule for patch and minor numbers.

## Component Versions & Tags

| Component | Source of Truth | Signed Tag Pattern | Release Target |
| :--- | :--- | :--- | :--- |
| **Web** | `package.json` (+ `package-lock.json`, `public/openapi/openapi.yaml`) | `web-vX.Y.Z` | Next.js Docker image (`ghcr.io/<owner>/ghostclass`) |
| **Mobile** | `mobile/pubspec.yaml` (+ `mobile/lib/config/app_config.dart`) | `mobile-vX.Y.Z` | Signed Android APK & Play Store AAB (`--build-number=${{ github.run_number }}`) |
| **Backup** | `backup/VERSION` | `backup-vX.Y.Z` | Backup Runner Docker image (`ghcr.io/<owner>/ghostclass-backup`) |

> **Runtime Mobile Policy (`MIN_APP_VERSION` & `LATEST_APP_VERSION`)**:
> Force-update thresholds and latest advertised mobile versions are managed dynamically in Infisical `/runtime` (`MIN_APP_VERSION`, `LATEST_APP_VERSION`) and served by `/api/security/attestation` without rebuilding Web or Mobile.

## Version Format: `X.Y.Z` (Rollover at 9)

- **X (Major)**: Significant structural changes, breaking API changes, or major milestones. Can exceed `9`.
- **Y (Minor)**: New features (`feat:`). Rollover at `9` (increments `X` and resets `Y` to `0`).
- **Z (Patch)**: Bug fixes (`fix:`, `chore:`, etc.). Rollover at `9` (increments `Y` and resets `Z` to `0`).

### Rollover Examples

| Current Version | Bump Type | New Version | Reason |
| :--- | :--- | :--- | :--- |
| `1.5.5` | Patch | `1.5.6` | Normal increment |
| `1.5.9` | Patch | `1.6.0` | Patch rollover (`Z=9 → Y+1, Z=0`) |
| `1.9.9` | Patch | `2.0.0` | Minor rollover (`Y=9, Z=9 → X+1, Y=0, Z=0`) |
| `10.3.5` | Minor | `10.4.0` | Normal increment |
| `10.9.2` | Minor | `11.0.0` | Minor rollover (`Y=9 → X+1, Y=0`) |

## Automated & Manual Bumping

- **Automatic (`pre-push`)**: `.husky/pre-push` (`scripts/pre-push-bump.js`) compares `origin/main...HEAD`. Only changed components whose version still equals `origin/main` are bumped (using Conventional Commits scoped to that component's paths), signed with `git commit -S`, and pushed automatically.
- **Manual CLI**:

```bash
npm run version:bump -- --component web --type patch
npm run version:bump -- --component mobile --type minor
npm run version:bump -- --component backup --type major
```
