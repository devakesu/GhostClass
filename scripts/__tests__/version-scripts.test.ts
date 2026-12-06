/** @vitest-environment node */
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";

const {
  parseComponentVersionContent,
  readComponentVersion,
  syncComponentVersion,
} = require("../sync-version");
const {
  isComponentPath,
  bumpSemver,
  detectBumpTypeFromCommits,
  bumpComponent,
} = require("../bump-version");
const { parsePushRefs } = require("../pre-push-bump");
const { validateComponentVersions } = require("../check-pr-versions");

const tempDirs: string[] = [];

function createTempRepoFixture(): string {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ghostclass-ver-"));
  tempDirs.push(dir);

  fs.mkdirSync(path.join(dir, "public", "openapi"), { recursive: true });
  fs.mkdirSync(path.join(dir, "mobile", "lib", "config"), { recursive: true });
  fs.mkdirSync(path.join(dir, "backup"), { recursive: true });

  fs.writeFileSync(
    path.join(dir, "package.json"),
    JSON.stringify({ name: "ghostclass", version: "4.7.2" }, null, 2) + "\n",
  );
  fs.writeFileSync(
    path.join(dir, "package-lock.json"),
    JSON.stringify(
      {
        name: "ghostclass",
        version: "4.7.2",
        packages: { "": { name: "ghostclass", version: "4.7.2" } },
      },
      null,
      2,
    ) + "\n",
  );
  fs.writeFileSync(
    path.join(dir, "public", "openapi", "openapi.yaml"),
    "openapi: 3.1.0\ninfo:\n  title: GhostClass API\n  version: 4.7.2\n",
  );
  fs.writeFileSync(
    path.join(dir, "mobile", "pubspec.yaml"),
    "name: ghostclass\nversion: 4.7.2+1\n",
  );
  fs.writeFileSync(
    path.join(dir, "mobile", "lib", "config", "app_config.dart"),
    "static String get appVersion => const String.fromEnvironment('APP_VERSION', defaultValue: '4.7.2');\n",
  );
  fs.writeFileSync(path.join(dir, "backup", "VERSION"), "1.0.0\n");
  fs.writeFileSync(
    path.join(dir, ".env"),
    "MIN_APP_VERSION=4.7.2\nLATEST_APP_VERSION=4.7.2\n",
  );

  return dir;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop();
    if (dir && fs.existsSync(dir)) {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  }
});

describe("versioning scripts", () => {
  it("implements rollover-at-9 rules from docs/VERSIONING.md", () => {
    expect(bumpSemver("1.5.5", "patch")).toBe("1.5.6");
    expect(bumpSemver("1.5.9", "patch")).toBe("1.6.0");
    expect(bumpSemver("1.9.9", "patch")).toBe("2.0.0");
    expect(bumpSemver("10.3.5", "minor")).toBe("10.4.0");
    expect(bumpSemver("10.9.2", "minor")).toBe("11.0.0");
    expect(bumpSemver("4.7.2", "major")).toBe("5.0.0");
    expect(bumpSemver("4.7.2", "6.1.0")).toBe("6.1.0");
  });

  it("detects bump level from Conventional Commits", () => {
    expect(
      detectBumpTypeFromCommits([
        { subject: "fix(ui): align button" },
        { subject: "chore: tidy scripts" },
      ]),
    ).toBe("patch");

    expect(
      detectBumpTypeFromCommits([
        { subject: "fix(ui): align button" },
        { subject: "feat(dashboard): add export" },
      ]),
    ).toBe("minor");

    expect(
      detectBumpTypeFromCommits([
        { subject: "feat(api)!: change auth response" },
      ]),
    ).toBe("major");

    expect(
      detectBumpTypeFromCommits([
        {
          subject: "feat(api): update endpoint",
          body: "BREAKING CHANGE: drops v1",
        },
      ]),
    ).toBe("major");
  });

  it("isolates paths by component", () => {
    expect(isComponentPath("web", "src/app/page.tsx")).toBe(true);
    expect(isComponentPath("web", "Dockerfile")).toBe(true);
    expect(isComponentPath("web", "mobile/lib/main.dart")).toBe(false);

    expect(isComponentPath("mobile", "mobile/lib/main.dart")).toBe(true);
    expect(isComponentPath("mobile", "src/app/page.tsx")).toBe(false);

    expect(isComponentPath("backup", "backup/backup-db.sh")).toBe(true);
    expect(isComponentPath("backup", "README.md")).toBe(false);
  });

  it("strips legacy +build suffix when parsing/syncing mobile pubspec.yaml", () => {
    expect(
      parseComponentVersionContent(
        "mobile",
        "name: ghostclass\nversion: 4.7.2+9\n",
      ),
    ).toBe("4.7.2");

    const dir = createTempRepoFixture();
    const res = bumpComponent("mobile", "patch", { rootDir: dir, quiet: true });

    expect(res.from).toBe("4.7.2");
    expect(res.to).toBe("4.7.3");
    expect(
      fs.readFileSync(path.join(dir, "mobile", "pubspec.yaml"), "utf8"),
    ).toContain("version: 4.7.3\n");
    expect(
      fs.readFileSync(
        path.join(dir, "mobile", "lib", "config", "app_config.dart"),
        "utf8",
      ),
    ).toContain("defaultValue: '4.7.3'");
    // Web and backup remain untouched
    expect(readComponentVersion("web", dir)).toBe("4.7.2");
    expect(readComponentVersion("backup", dir)).toBe("1.0.0");
    expect(fs.readFileSync(path.join(dir, ".env"), "utf8")).toContain(
      "MIN_APP_VERSION=4.7.2",
    );
  });

  it("syncs web component independently without touching mobile or .env", () => {
    const dir = createTempRepoFixture();
    syncComponentVersion("web", "4.8.0", { rootDir: dir, quiet: true });

    expect(readComponentVersion("web", dir)).toBe("4.8.0");
    expect(
      JSON.parse(fs.readFileSync(path.join(dir, "package-lock.json"), "utf8"))
        .packages[""].version,
    ).toBe("4.8.0");
    expect(
      fs.readFileSync(
        path.join(dir, "public", "openapi", "openapi.yaml"),
        "utf8",
      ),
    ).toContain("  version: 4.8.0");
    expect(readComponentVersion("mobile", dir)).toBe("4.7.2");
    expect(readComponentVersion("backup", dir)).toBe("1.0.0");
  });

  it("parses pre-push stdin refs and ignores tag pushes and deletions", () => {
    const refs = parsePushRefs(
      [
        "refs/heads/feat/test abc123 refs/heads/feat/test 000000",
        "refs/tags/web-v4.7.3 def456 refs/tags/web-v4.7.3 000000",
        "(delete) 0000000000000000000000000000000000000000 refs/heads/old abc123",
      ].join("\n"),
    );

    expect(refs).toEqual([
      {
        localRef: "refs/heads/feat/test",
        localSha: "abc123",
        remoteRef: "refs/heads/feat/test",
        remoteSha: "000000",
      },
    ]);
  });

  it("blocks PRs when a changed component matches base version or existing tag", () => {
    const baseState = {
      web: { baseVersion: "4.7.4", headVersion: "4.7.4", tagExists: false },
      mobile: { baseVersion: "4.7.2", headVersion: "4.7.2", tagExists: false },
      backup: { baseVersion: "1.0.0", headVersion: "1.0.0", tagExists: false },
    };

    const unbumped = validateComponentVersions({
      changedFiles: ["src/app/page.tsx"],
      components: baseState,
      baseRef: "origin/main",
    });
    expect(unbumped.ok).toBe(false);
    expect(unbumped.errors[0]).toContain("version is still 4.7.4");

    const tagCollision = validateComponentVersions({
      changedFiles: ["src/app/page.tsx"],
      components: {
        ...baseState,
        web: { baseVersion: "4.7.4", headVersion: "4.7.5", tagExists: true },
      },
      baseRef: "origin/main",
    });
    expect(tagCollision.ok).toBe(false);
    expect(tagCollision.errors[0]).toContain("web-v4.7.5");

    const clean = validateComponentVersions({
      changedFiles: ["src/app/page.tsx"],
      components: {
        ...baseState,
        web: { baseVersion: "4.7.4", headVersion: "4.7.5", tagExists: false },
      },
      baseRef: "origin/main",
    });
    expect(clean.ok).toBe(true);
    expect(clean.checked).toEqual(["web@4.7.5"]);

    const docsOnly = validateComponentVersions({
      changedFiles: ["docs/VERSIONING.md"],
      components: baseState,
      baseRef: "origin/main",
    });
    expect(docsOnly.ok).toBe(true);

    const skipped = validateComponentVersions({
      changedFiles: ["src/app/page.tsx"],
      components: baseState,
      skipRelease: true,
      baseRef: "origin/main",
    });
    expect(skipped.ok).toBe(true);
  });
});
