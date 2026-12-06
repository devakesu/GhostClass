#!/usr/bin/env node

const { execFileSync } = require("node:child_process");
const path = require("node:path");
const {
  VALID_COMPONENTS,
  getPrimaryVersionFile,
  parseComponentVersionContent,
  readComponentVersion,
} = require("./sync-version");
const { isComponentPath } = require("./bump-version");

const ROOT_DIR = path.join(__dirname, "..");
const SKIP_MARKER_REGEX =
  /\[(skip release|manual-release|skip version check)\]/i;

function tryGit(args, rootDir = ROOT_DIR) {
  try {
    return execFileSync("git", args, {
      cwd: rootDir,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    }).trim();
  } catch {
    return null;
  }
}

/**
 * Validates that every changed component has a bumped version not colliding with
 * the base branch or an existing release tag.
 * @param {object} params
 * @param {string[]} params.changedFiles
 * @param {Record<string, { baseVersion: string | null, headVersion: string, tagExists: boolean }>} params.components
 * @param {boolean} [params.skipRelease]
 * @param {string} [params.baseRef]
 * @returns {{ ok: boolean, errors: string[], checked: string[] }}
 */
function validateComponentVersions({
  changedFiles,
  components,
  skipRelease = false,
  baseRef = "main",
}) {
  if (skipRelease) {
    return { ok: true, errors: [], checked: [] };
  }

  const errors = [];
  const checked = [];

  for (const component of VALID_COMPONENTS) {
    const changed = changedFiles.some((file) =>
      isComponentPath(component, file),
    );
    if (!changed) continue;

    const info = components[component];
    if (!info || !info.baseVersion) {
      continue;
    }

    checked.push(`${component}@${info.headVersion}`);

    if (info.headVersion === info.baseVersion) {
      errors.push(
        `${component} files changed, but version is still ${info.headVersion} (matches ${baseRef}). ` +
          `Pull ${baseRef} locally and run 'git push' so .husky/pre-push bumps it, or include [skip release] to batch.`,
      );
      continue;
    }

    if (info.tagExists) {
      errors.push(
        `${component} version ${info.headVersion} already has release tag ${component}-v${info.headVersion}. ` +
          `Bump ${component} past ${info.headVersion} before merging.`,
      );
    }
  }

  return { ok: errors.length === 0, errors, checked };
}

function main() {
  const actor = process.env.PR_ACTOR || process.env.GITHUB_ACTOR || "";
  if (actor === "dependabot[bot]") {
    console.log("ℹ️  Skipping component version guard for dependabot[bot].");
    process.exit(0);
  }

  const baseBranch = process.env.GITHUB_BASE_REF || "main";
  const remoteBase = tryGit(["rev-parse", "--verify", `origin/${baseBranch}`])
    ? `origin/${baseBranch}`
    : baseBranch;

  if (!tryGit(["rev-parse", "--verify", remoteBase])) {
    console.log(
      `ℹ️  Base ref ${remoteBase} not found; skipping component version guard.`,
    );
    process.exit(0);
  }

  const prText = `${process.env.PR_TITLE || ""}\n${process.env.PR_BODY || ""}`;
  const commitMessages =
    tryGit(["log", `${remoteBase}..HEAD`, "--format=%B"]) || "";
  const skipRelease =
    SKIP_MARKER_REGEX.test(prText) || SKIP_MARKER_REGEX.test(commitMessages);

  if (skipRelease) {
    console.log(
      "ℹ️  Skipping component version guard ([skip release] / [manual-release] marker found).",
    );
    process.exit(0);
  }

  const diffRaw = tryGit(["diff", "--name-only", `${remoteBase}...HEAD`]) || "";
  const changedFiles = diffRaw
    .split(/\r?\n/)
    .map((f) => f.trim())
    .filter(Boolean);

  const components = {};
  for (const component of VALID_COMPONENTS) {
    const file = getPrimaryVersionFile(component);
    const baseContent = tryGit(["show", `${remoteBase}:${file}`]);
    const baseVersion = baseContent
      ? parseComponentVersionContent(component, baseContent)
      : null;
    const headVersion = readComponentVersion(component, ROOT_DIR);
    const tagExists = Boolean(
      tryGit([
        "rev-parse",
        "-q",
        "--verify",
        `refs/tags/${component}-v${headVersion}`,
      ]),
    );
    components[component] = { baseVersion, headVersion, tagExists };
  }

  const result = validateComponentVersions({
    changedFiles,
    components,
    skipRelease: false,
    baseRef: remoteBase,
  });

  if (!result.ok) {
    for (const err of result.errors) {
      console.error(`::error::${err}`);
    }
    process.exit(1);
  }

  if (result.checked.length > 0) {
    console.log(`✓ Component versions verified: ${result.checked.join(", ")}`);
  } else {
    console.log("ℹ️  No release-tracked component files changed in this PR.");
  }
}

if (require.main === module) {
  main();
}

module.exports = {
  SKIP_MARKER_REGEX,
  validateComponentVersions,
};
