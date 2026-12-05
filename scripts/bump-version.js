#!/usr/bin/env node

const { execFileSync } = require("node:child_process");
const path = require("node:path");
const {
  VALID_COMPONENTS,
  SEMVER_REGEX,
  readComponentVersion,
  syncComponentVersion,
} = require("./sync-version");

const ROOT_DIR = path.join(__dirname, "..");

const COMPONENT_PATH_FILTERS = {
  web: {
    prefixes: ["src/", "public/"],
    exact: new Set([
      "package.json",
      "package-lock.json",
      "next.config.ts",
      "Dockerfile",
      ".dockerignore",
      "tsconfig.json",
      "postcss.config.mjs",
      "components.json",
      "next-env.d.ts",
    ]),
  },
  mobile: {
    prefixes: ["mobile/"],
    exact: new Set(),
  },
  backup: {
    prefixes: ["backup/"],
    exact: new Set(),
  },
};

const COMPONENT_GIT_PATHSPECS = {
  web: [
    "src",
    "public",
    "package.json",
    "package-lock.json",
    "next.config.ts",
    "Dockerfile",
    ".dockerignore",
    "tsconfig.json",
    "postcss.config.mjs",
    "components.json",
    "next-env.d.ts",
  ],
  mobile: ["mobile"],
  backup: ["backup"],
};

/**
 * Returns true if a repository-relative POSIX path belongs to the given component.
 * @param {"web"|"mobile"|"backup"} component
 * @param {string} filePath
 * @returns {boolean}
 */
function isComponentPath(component, filePath) {
  const normalized = filePath.replace(/\\/g, "/");
  const filter = COMPONENT_PATH_FILTERS[component];
  if (!filter) return false;
  if (filter.exact.has(normalized)) return true;
  return filter.prefixes.some((prefix) => normalized.startsWith(prefix));
}

/**
 * Increments a X.Y.Z version using GhostClass's rollover-at-9 rule (docs/VERSIONING.md).
 * @param {string} version
 * @param {"patch"|"minor"|"major"|string} [type="patch"]
 * @returns {string}
 */
function bumpSemver(version, type = "patch") {
  const match = /^(\d+)\.(\d+)\.(\d+)$/.exec(String(version).trim());
  if (!match) {
    throw new Error(`Invalid version "${version}". Expected X.Y.Z.`);
  }
  let [major, minor, patch] = match.slice(1).map(Number);

  if (type === "major") {
    major += 1;
    minor = 0;
    patch = 0;
  } else if (type === "minor") {
    if (minor >= 9) {
      major += 1;
      minor = 0;
    } else {
      minor += 1;
    }
    patch = 0;
  } else if (type === "patch") {
    if (patch >= 9) {
      patch = 0;
      if (minor >= 9) {
        major += 1;
        minor = 0;
      } else {
        minor += 1;
      }
    } else {
      patch += 1;
    }
  } else if (SEMVER_REGEX.test(type)) {
    return type;
  } else {
    throw new Error(
      `Invalid bump type "${type}". Expected patch, minor, major, or X.Y.Z.`,
    );
  }

  return `${major}.${minor}.${patch}`;
}

/**
 * Determines the highest SemVer bump level from Conventional Commit messages.
 * @param {Array<{ subject: string, body?: string }>} commits
 * @returns {"major"|"minor"|"patch"}
 */
function detectBumpTypeFromCommits(commits) {
  let level = "patch";

  for (const commit of commits) {
    const subject = (commit.subject || "").trim();
    const body = commit.body || "";

    if (
      /^[a-z]+(?:\([^)]+\))?!:/i.test(subject) ||
      /^BREAKING[ -]CHANGE:/im.test(body)
    ) {
      return "major";
    }

    if (/^feat(?:\([^)]+\))?:/i.test(subject)) {
      level = "minor";
    }
  }

  return level;
}

/**
 * Reads commit subjects/bodies in a git revision range scoped to a component's paths.
 * @param {"web"|"mobile"|"backup"} component
 * @param {string} range
 * @param {string} [rootDir]
 * @returns {Array<{ subject: string, body: string }>}
 */
function readComponentCommits(component, range, rootDir = ROOT_DIR) {
  const pathspecs = COMPONENT_GIT_PATHSPECS[component];
  const raw = execFileSync(
    "git",
    ["log", range, "--no-merges", "--format=%s%x1f%b%x1e", "--", ...pathspecs],
    { cwd: rootDir, encoding: "utf8" },
  );

  return raw
    .split("\x1e")
    .map((entry) => entry.trim())
    .filter(Boolean)
    .map((entry) => {
      const [subject = "", body = ""] = entry.split("\x1f");
      return { subject: subject.trim(), body: body.trim() };
    });
}

/**
 * Bumps a single component's version and updates its files.
 * @param {"web"|"mobile"|"backup"} component
 * @param {string} [type="patch"]
 * @param {{ rootDir?: string, dryRun?: boolean, quiet?: boolean }} [options]
 */
function bumpComponent(component, type = "patch", options = {}) {
  const rootDir = options.rootDir || ROOT_DIR;
  const dryRun = Boolean(options.dryRun);
  const quiet = Boolean(options.quiet);

  const currentVersion = readComponentVersion(component, rootDir);
  const nextVersion = bumpSemver(currentVersion, type);

  if (dryRun) {
    if (!quiet) {
      console.log(
        `[dry-run] ${component}: ${currentVersion} -> ${nextVersion} (${type})`,
      );
    }
    return {
      component,
      from: currentVersion,
      to: nextVersion,
      bumpType: type,
      updatedFiles: [],
    };
  }

  const syncResult = syncComponentVersion(component, nextVersion, {
    rootDir,
    quiet,
  });

  return {
    component,
    from: currentVersion,
    to: nextVersion,
    bumpType: type,
    updatedFiles: syncResult.updatedFiles,
  };
}

function parseCliArgs(argv) {
  let component = null;
  let type = "patch";
  let fromCommits = null;
  let dryRun = false;
  let quiet = false;

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--dry-run") {
      dryRun = true;
    } else if (arg === "--quiet" || arg === "-q") {
      quiet = true;
    } else if (arg === "--component" || arg === "-c") {
      component = argv[i + 1];
      i += 1;
    } else if (arg.startsWith("--component=")) {
      component = arg.slice("--component=".length);
    } else if (arg === "--type" || arg === "-t") {
      type = argv[i + 1];
      i += 1;
    } else if (arg.startsWith("--type=")) {
      type = arg.slice("--type=".length);
    } else if (arg === "--from-commits") {
      fromCommits = argv[i + 1];
      i += 1;
    } else if (arg.startsWith("--from-commits=")) {
      fromCommits = arg.slice("--from-commits=".length);
    } else if (!arg.startsWith("-")) {
      if (!component && VALID_COMPONENTS.includes(arg)) {
        component = arg;
      } else {
        type = arg;
      }
    }
  }

  return { component, type, fromCommits, dryRun, quiet };
}

if (require.main === module) {
  const { component, type, fromCommits, dryRun, quiet } = parseCliArgs(
    process.argv.slice(2),
  );
  if (!component || !VALID_COMPONENTS.includes(component)) {
    console.error(
      "Usage: node scripts/bump-version.js --component <web|mobile|backup> [--type patch|minor|major|X.Y.Z] [--from-commits origin/main..HEAD] [--dry-run]",
    );
    process.exit(1);
  }
  try {
    const resolvedType = fromCommits
      ? detectBumpTypeFromCommits(readComponentCommits(component, fromCommits))
      : type;
    const result = bumpComponent(component, resolvedType, { dryRun, quiet });
    if (!quiet && !dryRun) {
      console.log(
        `🚀 Bumped ${result.component}: ${result.from} -> ${result.to} (${result.bumpType})`,
      );
    }
  } catch (err) {
    console.error(`❌ ${err.message}`);
    process.exit(1);
  }
}

module.exports = {
  COMPONENT_PATH_FILTERS,
  COMPONENT_GIT_PATHSPECS,
  isComponentPath,
  bumpSemver,
  detectBumpTypeFromCommits,
  readComponentCommits,
  bumpComponent,
};
