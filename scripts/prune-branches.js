#!/usr/bin/env node

const { execFileSync } = require("node:child_process");
const path = require("node:path");

const ROOT_DIR = path.join(__dirname, "..");
const PROTECTED_BRANCHES = new Set(["main", "master", "develop"]);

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
 * Parses `git for-each-ref --format="%(refname:short)|%(upstream:track)" refs/heads` output.
 * @param {string} raw
 * @returns {Array<{ name: string, track: string }>}
 */
function parseBranchRefs(raw) {
  return raw
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean)
    .map((line) => {
      const idx = line.indexOf("|");
      if (idx === -1) return { name: line, track: "" };
      return {
        name: line.slice(0, idx).trim(),
        track: line.slice(idx + 1).trim(),
      };
    });
}

/**
 * Selects local branches eligible for cleanup.
 * @param {object} params
 * @param {Array<{ name: string, track: string }>} params.branches
 * @param {string} params.currentBranch
 * @param {Set<string>} [params.mergedBranches]
 * @param {boolean} [params.includeMerged]
 * @returns {{ gone: string[], merged: string[] }}
 */
function selectPrunableBranches({
  branches,
  currentBranch,
  mergedBranches = new Set(),
  includeMerged = false,
}) {
  const gone = [];
  const merged = [];
  const seen = new Set();

  for (const { name, track } of branches) {
    if (!name || PROTECTED_BRANCHES.has(name) || name === currentBranch) {
      continue;
    }
    if (track === "[gone]") {
      gone.push(name);
      seen.add(name);
    }
  }

  if (includeMerged) {
    for (const { name } of branches) {
      if (
        !name ||
        seen.has(name) ||
        PROTECTED_BRANCHES.has(name) ||
        name === currentBranch
      ) {
        continue;
      }
      if (mergedBranches.has(name)) {
        merged.push(name);
      }
    }
  }

  return { gone, merged };
}

function pruneBranches(options = {}) {
  const rootDir = options.rootDir || ROOT_DIR;
  const dryRun = Boolean(options.dryRun);
  const force = Boolean(options.force);
  const includeMerged = Boolean(options.includeMerged);
  const onlyMain = Boolean(options.onlyMain);
  const quiet = Boolean(options.quiet);

  const currentBranch = tryGit(["branch", "--show-current"], rootDir) || "";
  if (onlyMain && currentBranch !== "main") {
    return { deleted: [], skipped: [], dryRun };
  }

  const refsRaw = tryGit(
    [
      "for-each-ref",
      "--format=%(refname:short)|%(upstream:track)",
      "refs/heads",
    ],
    rootDir,
  );
  if (!refsRaw) {
    return { deleted: [], skipped: [], dryRun };
  }

  const branches = parseBranchRefs(refsRaw);
  const mergedBranches = new Set();

  if (includeMerged) {
    const baseBranch = tryGit(["rev-parse", "--verify", "main"], rootDir)
      ? "main"
      : "HEAD";
    const mergedRaw = tryGit(
      ["branch", "--merged", baseBranch, "--format=%(refname:short)"],
      rootDir,
    );
    if (mergedRaw) {
      for (const b of mergedRaw.split(/\r?\n/)) {
        const name = b.trim();
        if (name) mergedBranches.add(name);
      }
    }
  }

  const { gone, merged } = selectPrunableBranches({
    branches,
    currentBranch,
    mergedBranches,
    includeMerged,
  });

  const candidates = [
    ...gone.map((name) => ({ name, reason: "remote gone" })),
    ...merged.map((name) => ({ name, reason: "merged into main" })),
  ];

  const deleted = [];
  const skipped = [];

  for (const { name, reason } of candidates) {
    if (dryRun) {
      if (!quiet) {
        console.log(`[dry-run] Would delete branch "${name}" (${reason})`);
      }
      deleted.push(name);
      continue;
    }

    const deleteFlag = force && reason === "remote gone" ? "-D" : "-d";
    try {
      execFileSync("git", ["branch", deleteFlag, name], {
        cwd: rootDir,
        stdio: ["ignore", "pipe", "pipe"],
      });
      deleted.push(name);
      if (!quiet) {
        console.log(`🧹 Deleted local branch "${name}" (${reason})`);
      }
    } catch {
      skipped.push(name);
      if (!quiet) {
        console.log(
          `⚠️  Kept "${name}" (${reason}, has unmerged commits; run 'git branch -D ${name}' if squash-merged)`,
        );
      }
    }
  }

  return { deleted, skipped, dryRun };
}

function parseCliArgs(argv) {
  return {
    dryRun: argv.includes("--dry-run"),
    force: argv.includes("--force"),
    includeMerged: argv.includes("--merged"),
    onlyMain: argv.includes("--only-main"),
    quiet: argv.includes("--quiet") || argv.includes("-q"),
  };
}

if (require.main === module) {
  const opts = parseCliArgs(process.argv.slice(2));
  pruneBranches(opts);
}

module.exports = {
  PROTECTED_BRANCHES,
  parseBranchRefs,
  selectPrunableBranches,
  pruneBranches,
};
