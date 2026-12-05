#!/usr/bin/env node

const fs = require("node:fs");
const path = require("node:path");

const ROOT_DIR = path.join(__dirname, "..");
const SEMVER_REGEX = /^\d+\.\d+\.\d+$/;
const VALID_COMPONENTS = ["web", "mobile", "backup"];

/**
 * Parses a version string from file contents for a given component.
 * Mobile pubspec may still contain a legacy `+build` suffix, which is stripped.
 * @param {"web"|"mobile"|"backup"} component
 * @param {string} content
 * @returns {string | null}
 */
function parseComponentVersionContent(component, content) {
  if (component === "web") {
    const json = JSON.parse(content);
    return typeof json.version === "string" &&
      SEMVER_REGEX.test(json.version.trim())
      ? json.version.trim()
      : null;
  }
  if (component === "mobile") {
    const match = /^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?/m.exec(content);
    return match ? match[1] : null;
  }
  if (component === "backup") {
    const trimmed = content.trim();
    return SEMVER_REGEX.test(trimmed) ? trimmed : null;
  }
  throw new Error(`Unknown component: ${component}`);
}

/**
 * Returns the primary version-tracking file (relative to repo root) for a component.
 * @param {"web"|"mobile"|"backup"} component
 * @returns {string}
 */
function getPrimaryVersionFile(component) {
  switch (component) {
    case "web":
      return "package.json";
    case "mobile":
      return "mobile/pubspec.yaml";
    case "backup":
      return "backup/VERSION";
    default:
      throw new Error(`Unknown component: ${component}`);
  }
}

/**
 * Reads the current X.Y.Z version for a component from disk.
 * @param {"web"|"mobile"|"backup"} component
 * @param {string} [rootDir]
 * @returns {string}
 */
function readComponentVersion(component, rootDir = ROOT_DIR) {
  const relPath = getPrimaryVersionFile(component);
  const fullPath = path.join(rootDir, relPath);
  if (!fs.existsSync(fullPath)) {
    throw new Error(`Version file not found for ${component}: ${relPath}`);
  }
  const content = fs.readFileSync(fullPath, "utf8");
  const version = parseComponentVersionContent(component, content);
  if (!version) {
    throw new Error(`Could not parse semver version from ${relPath}`);
  }
  return version;
}

function updateFile(filePath, modifier, updatedFiles) {
  if (!fs.existsSync(filePath)) return;
  const original = fs.readFileSync(filePath, "utf8");
  const modified = modifier(original);
  if (original !== modified) {
    fs.writeFileSync(filePath, modified);
    updatedFiles.push(filePath);
  }
}

/**
 * Synchronizes all version-bearing files belonging to a single component.
 * Never touches .env files, MIN_APP_VERSION, or other components.
 * @param {"web"|"mobile"|"backup"} component
 * @param {string} targetVersion
 * @param {{ rootDir?: string, quiet?: boolean }} [options]
 * @returns {{ component: string, version: string, updatedFiles: string[] }}
 */
function syncComponentVersion(component, targetVersion, options = {}) {
  const rootDir = options.rootDir || ROOT_DIR;
  const quiet = Boolean(options.quiet);

  if (!VALID_COMPONENTS.includes(component)) {
    throw new Error(
      `Invalid component "${component}". Expected one of: ${VALID_COMPONENTS.join(", ")}.`,
    );
  }
  if (!SEMVER_REGEX.test(targetVersion)) {
    throw new Error(
      `Invalid version format "${targetVersion}". Expected X.Y.Z semver string.`,
    );
  }

  const updatedFiles = [];

  if (component === "web") {
    updateFile(
      path.join(rootDir, "package.json"),
      (content) => {
        const json = JSON.parse(content);
        json.version = targetVersion;
        return JSON.stringify(json, null, 2) + "\n";
      },
      updatedFiles,
    );

    updateFile(
      path.join(rootDir, "package-lock.json"),
      (content) => {
        const json = JSON.parse(content);
        json.version = targetVersion;
        if (json.packages && json.packages[""]) {
          json.packages[""].version = targetVersion;
        }
        return JSON.stringify(json, null, 2) + "\n";
      },
      updatedFiles,
    );

    updateFile(
      path.join(rootDir, "public", "openapi", "openapi.yaml"),
      (content) =>
        content.replace(
          /^ {2}version:\s*\d+\.\d+\.\d+/m,
          `  version: ${targetVersion}`,
        ),
      updatedFiles,
    );
  } else if (component === "mobile") {
    updateFile(
      path.join(rootDir, "mobile", "pubspec.yaml"),
      (content) =>
        content.replace(
          /^version:\s*\d+\.\d+\.\d+(?:\+\d+)?/m,
          `version: ${targetVersion}`,
        ),
      updatedFiles,
    );

    updateFile(
      path.join(rootDir, "mobile", "lib", "config", "app_config.dart"),
      (content) =>
        content.replace(
          /('APP_VERSION',\s*defaultValue:\s*')\d+\.\d+\.\d+(')/g,
          `$1${targetVersion}$2`,
        ),
      updatedFiles,
    );
  } else if (component === "backup") {
    const versionFile = path.join(rootDir, "backup", "VERSION");
    const nextContent = `${targetVersion}\n`;
    const prevContent = fs.existsSync(versionFile)
      ? fs.readFileSync(versionFile, "utf8")
      : null;
    if (prevContent !== nextContent) {
      fs.writeFileSync(versionFile, nextContent);
      updatedFiles.push(versionFile);
    }
  }

  if (!quiet) {
    console.log(
      `✓ Synced ${component} to v${targetVersion} (${updatedFiles.length} file(s) updated)`,
    );
  }

  return { component, version: targetVersion, updatedFiles };
}

function parseCliArgs(argv) {
  let component = null;
  let version = null;
  let quiet = false;

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--quiet" || arg === "-q") {
      quiet = true;
    } else if (arg === "--component" || arg === "-c") {
      component = argv[i + 1];
      i += 1;
    } else if (arg.startsWith("--component=")) {
      component = arg.slice("--component=".length);
    } else if (!arg.startsWith("-")) {
      if (!component && VALID_COMPONENTS.includes(arg)) {
        component = arg;
      } else if (!version) {
        version = arg;
      }
    }
  }

  return { component, version, quiet };
}

if (require.main === module) {
  const { component, version, quiet } = parseCliArgs(process.argv.slice(2));
  if (!component || !version) {
    console.error(
      "Usage: node scripts/sync-version.js --component <web|mobile|backup> <X.Y.Z>",
    );
    process.exit(1);
  }
  try {
    syncComponentVersion(component, version, { quiet });
  } catch (err) {
    console.error(`❌ ${err.message}`);
    process.exit(1);
  }
}

module.exports = {
  VALID_COMPONENTS,
  SEMVER_REGEX,
  getPrimaryVersionFile,
  parseComponentVersionContent,
  readComponentVersion,
  syncComponentVersion,
};
