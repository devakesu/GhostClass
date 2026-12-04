#!/usr/bin/env node

const fs = require("node:fs");
const path = require("node:path");
const { execFileSync } = require("node:child_process");
const {
  VALID_COMPONENTS,
  getPrimaryVersionFile,
  parseComponentVersionContent,
  readComponentVersion,
} = require("./sync-version");
const {
  isComponentPath,
  readComponentCommits,
  detectBumpTypeFromCommits,
  bumpComponent,
} = require("./bump-version");

const ROOT_DIR = path.join(__dirname, "..");

function git(args, options = {}) {
  return execFileSync("git", args, {
    cwd: ROOT_DIR,
    encoding: "utf8",
    ...options,
  });
}

function tryGit(args) {
  try {
    return git(args, { stdio: ["ignore", "pipe", "pipe"] }).trim();
  } catch {
    return null;
  }
}

/**
 * Parses `<local_ref> <local_sha> <remote_ref> <remote_sha>` lines from stdin.
 * @param {string} stdinText
 */
function parsePushRefs(stdinText) {
  return stdinText
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean)
    .map((line) => {
      const [localRef, localSha, remoteRef, remoteSha] = line.split(/\s+/);
      return { localRef, localSha, remoteRef, remoteSha };
    })
    .filter(
      ({ localRef, localSha }) =>
        localRef &&
        localSha &&
        !/^0+$/.test(localSha) &&
        !localRef.startsWith("refs/tags/"),
    );
}

/**
 * Reads a component's version from a git ref (e.g. `origin/main`).
 * Returns null if the version file does not exist on that ref yet.
 * @param {string} ref
 * @param {"web"|"mobile"|"backup"} component
 */
function readVersionAtRef(ref, component) {
  const file = getPrimaryVersionFile(component);
  const content = tryGit(["show", `${ref}:${file}`]);
  if (content === null) return null;
  return parseComponentVersionContent(component, content);
}

function getMarkerFilePath() {
  const gitPath = tryGit(["rev-parse", "--git-path", "PRE_PUSH_BUMPED_STATE"]);
  return gitPath ? path.resolve(ROOT_DIR, gitPath) : null;
}

function readBumpedState(markerFile) {
  if (!markerFile || !fs.existsSync(markerFile)) return null;
  try {
    const parsed = JSON.parse(fs.readFileSync(markerFile, "utf8"));
    if (
      parsed &&
      typeof parsed.preBumpSha === "string" &&
      typeof parsed.bumpedSha === "string" &&
      typeof parsed.timestamp === "number" &&
      Date.now() - parsed.timestamp < 30_000
    ) {
      return parsed;
    }
  } catch {
    // Ignore malformed marker
  }
  try {
    fs.unlinkSync(markerFile);
  } catch {
    // Ignore cleanup error
  }
  return null;
}

function main() {
  if (process.env.SKIP_VERSION_BUMP === "1") {
    process.exit(0);
  }

  const remoteName = process.argv[2] || "origin";
  const remoteUrl = process.argv[3] || remoteName;
  const stdinText = fs.readFileSync(0, "utf8");
  const branchPushes = parsePushRefs(stdinText);

  if (branchPushes.length === 0) {
    process.exit(0);
  }

  const headSha = tryGit(["rev-parse", "HEAD"]);
  const markerFile = getMarkerFilePath();
  const bumpedState = readBumpedState(markerFile);
  if (
    bumpedState &&
    headSha === bumpedState.bumpedSha &&
    branchPushes.some((p) => p.localSha === bumpedState.preBumpSha)
  ) {
    console.log(
      `ℹ️  Skipping superseded pre-bump push to ${remoteUrl} (already pushed ${bumpedState.bumpedSha.slice(0, 8)}).`,
    );
    process.exit(1);
  }

  const currentBranch = tryGit(["rev-parse", "--abbrev-ref", "HEAD"]);
  if (!currentBranch || currentBranch === "HEAD" || currentBranch === "main") {
    process.exit(0);
  }

  // Refresh origin/main best-effort so comparisons reflect latest trunk
  try {
    git(["fetch", remoteName, "main", "--quiet"], {
      stdio: ["ignore", "ignore", "ignore"],
    });
  } catch {
    // Offline or non-standard remote; fall back to local tracking ref if available
  }

  const baseRef = tryGit(["rev-parse", "--verify", `${remoteName}/main`])
    ? `${remoteName}/main`
    : tryGit(["rev-parse", "--verify", "origin/main"])
      ? "origin/main"
      : null;

  if (!baseRef) {
    console.log(
      `ℹ️  pre-push: ${remoteName}/main not found locally; skipping automatic version bump.`,
    );
    process.exit(0);
  }

  // Ensure working tree does not have uncommitted changes in tracked version files
  const dirtyStatus = tryGit([
    "status",
    "--porcelain",
    "--",
    "package.json",
    "package-lock.json",
    "public/openapi/openapi.yaml",
    "mobile/pubspec.yaml",
    "mobile/lib/config/app_config.dart",
    "backup/VERSION",
  ]);
  if (dirtyStatus) {
    console.error(
      "❌ pre-push: Uncommitted changes detected in version files. Commit or stash them before pushing:",
    );
    console.error(dirtyStatus);
    process.exit(1);
  }

  const changedFilesRaw = tryGit(["diff", "--name-only", `${baseRef}...HEAD`]);
  if (!changedFilesRaw) {
    process.exit(0);
  }

  const changedFiles = changedFilesRaw
    .split(/\r?\n/)
    .map((f) => f.trim())
    .filter(Boolean);

  const bumps = [];
  const allUpdatedFiles = new Set();

  for (const component of VALID_COMPONENTS) {
    const componentChanged = changedFiles.some((file) =>
      isComponentPath(component, file),
    );
    if (!componentChanged) continue;

    const baseVersion = readVersionAtRef(baseRef, component);
    if (!baseVersion) {
      // Version file did not exist on base branch yet (initial adoption)
      continue;
    }

    const headVersion = readComponentVersion(component, ROOT_DIR);
    if (headVersion !== baseVersion) {
      // Already bumped on this branch relative to origin/main
      continue;
    }

    const commits = readComponentCommits(
      component,
      `${baseRef}..HEAD`,
      ROOT_DIR,
    );
    const bumpType = detectBumpTypeFromCommits(commits);
    const result = bumpComponent(component, bumpType, {
      rootDir: ROOT_DIR,
      quiet: true,
    });

    bumps.push(result);
    for (const file of result.updatedFiles) {
      allUpdatedFiles.add(file);
    }
  }

  if (bumps.length === 0 || allUpdatedFiles.size === 0) {
    process.exit(0);
  }

  const summary = bumps.map((b) => `${b.component} ${b.to}`).join(", ");
  const commitMsg = `chore(version): ${summary}`;

  try {
    git(["add", "--", ...allUpdatedFiles], { stdio: "inherit" });
    git(["commit", "-S", "-m", commitMsg], { stdio: "inherit" });
  } catch (err) {
    console.error(
      `❌ pre-push: Failed to create signed version bump commit (${err.message}).`,
    );
    console.error(
      "   Ensure your SSH/GPG signing key is configured (git commit -S).",
    );
    process.exit(1);
  }

  console.log(`✓ Created signed commit: "${commitMsg}"`);

  const newHeadSha = tryGit(["rev-parse", "HEAD"]);
  if (markerFile && newHeadSha && branchPushes[0]?.localSha) {
    try {
      fs.writeFileSync(
        markerFile,
        JSON.stringify({
          preBumpSha: branchPushes[0].localSha,
          bumpedSha: newHeadSha,
          timestamp: Date.now(),
        }),
      );
    } catch {
      // Non-fatal
    }
  }

  // Automatically push the updated HEAD so a manual 2nd `git push` is not required.
  const hasUpstream = Boolean(
    tryGit(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"]),
  );
  const refSpecs = branchPushes.map(
    ({ localRef, remoteRef }) => `${localRef}:${remoteRef}`,
  );
  const pushArgs = [
    "push",
    ...(hasUpstream ? [] : ["-u"]),
    remoteName,
    ...refSpecs,
  ];

  console.log(`🚀 Automatically pushing bumped branch to ${remoteName}...`);
  try {
    execFileSync("git", pushArgs, {
      cwd: ROOT_DIR,
      stdio: "inherit",
      env: { ...process.env, SKIP_VERSION_BUMP: "1" },
    });
  } catch {
    console.error(
      `❌ pre-push: Bump commit "${commitMsg}" was created locally, but the automatic push failed. Fix the error above and re-run 'git push'.`,
    );
    process.exit(1);
  }

  // Exit non-zero so the outer git push aborts cleanly instead of pushing the stale pre-bump SHA.
  console.log(`\n✅ Branch bumped and pushed (${summary})!`);
  console.log(
    `ℹ️  Git will display "failed to push some refs" below solely because the superseded pre-bump push was cancelled — your signed bump commit is already on ${remoteName}.`,
  );
  process.exit(1);
}

if (require.main === module) {
  main();
}

module.exports = { parsePushRefs };
