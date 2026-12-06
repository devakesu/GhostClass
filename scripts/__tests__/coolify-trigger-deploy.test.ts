/** @vitest-environment node */
import { describe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const SCRIPT_PATH = path.resolve(__dirname, "../coolify-trigger-deploy.sh");

function runDeployScript(envOverrides: Record<string, string>) {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "coolify-deploy-test-"));
  const logFile = path.join(tmpDir, "curl-calls.jsonl");
  const mockCurlPath = path.join(tmpDir, "curl");

  fs.writeFileSync(
    mockCurlPath,
    `#!/usr/bin/env node
const fs = require("node:fs");
const args = process.argv.slice(2);
let method = "GET";
let url = "";
let body = null;
for (let i = 0; i < args.length; i++) {
  if (args[i] === "-X") {
    method = args[++i];
  } else if (args[i] === "-d") {
    body = args[++i];
  } else if (args[i] === "-H") {
    i++;
  } else if (!args[i].startsWith("-")) {
    url = args[i];
  }
}
fs.appendFileSync(process.env.MOCK_CURL_LOG, JSON.stringify({ method, url, body }) + "\\n");
process.stdout.write('{"status":"ok"}');
`,
    { mode: 0o755 },
  );

  try {
    const result = spawnSync("bash", [SCRIPT_PATH], {
      encoding: "utf8",
      env: {
        ...process.env,
        PATH: `${tmpDir}:${process.env.PATH ?? ""}`,
        MOCK_CURL_LOG: logFile,
        DEPLOY_COMPONENT: "Web application",
        COOLIFY_BASE_URL: "https://coolify.example.com/",
        COOLIFY_APP_ID: "app-uuid-123",
        COOLIFY_API_TOKEN: "secret-token",
        IMAGE_REPO: "ghcr.io/devakesu/ghostclass",
        GITHUB_ACTIONS: "false",
        ...envOverrides,
      },
    });

    const calls = fs.existsSync(logFile)
      ? fs
          .readFileSync(logFile, "utf8")
          .trim()
          .split("\n")
          .filter(Boolean)
          .map(
            (line) =>
              JSON.parse(line) as {
                method: string;
                url: string;
                body: string | null;
              },
          )
      : [];

    return { result, calls };
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

describe("coolify-trigger-deploy.sh", () => {
  it("normalizes sha256:<hex> digests to sha256-<hex> for Coolify API validation", () => {
    const digestHex =
      "d0570ea222724e5afc2127a71b0507810abf120923521f1e93f2d5f948fa88f6";
    const { result, calls } = runDeployScript({
      TARGET_DIGEST: `sha256:${digestHex}`,
      DEFAULT_TAG: "abcdef1234567890abcdef1234567890abcdef12",
    });

    expect(result.status).toBe(0);
    expect(result.stdout).toContain(
      `ghcr.io/devakesu/ghostclass@sha256:${digestHex}`,
    );
    expect(calls).toHaveLength(2);
    expect(calls[0].method).toBe("PATCH");
    expect(calls[0].url).toBe(
      "https://coolify.example.com/api/v1/applications/app-uuid-123",
    );
    expect(JSON.parse(calls[0].body ?? "{}")).toEqual({
      docker_registry_image_name: "ghcr.io/devakesu/ghostclass",
      docker_registry_image_tag: `sha256-${digestHex}`,
    });
    expect(calls[1].method).toBe("POST");
    expect(calls[1].url).toBe(
      "https://coolify.example.com/api/v1/deploy?uuid=app-uuid-123",
    );
  });

  it("keeps standard tags and commit SHAs unchanged", () => {
    const commitSha = "abcdef1234567890abcdef1234567890abcdef12";
    const { result, calls } = runDeployScript({
      TARGET_DIGEST: "",
      TARGET_TAG: "",
      DEFAULT_TAG: commitSha,
    });

    expect(result.status).toBe(0);
    expect(JSON.parse(calls[0].body ?? "{}")).toEqual({
      docker_registry_image_name: "ghcr.io/devakesu/ghostclass",
      docker_registry_image_tag: commitSha,
    });
  });

  it("skips optional backup deployment when COOLIFY_APP_ID is empty", () => {
    const { result, calls } = runDeployScript({
      DEPLOY_COMPONENT: "Backup service",
      COOLIFY_APP_ID: "",
      COOLIFY_OPTIONAL_APP_ID: "true",
      IMAGE_REPO: "ghcr.io/devakesu/ghostclass-backup",
    });

    expect(result.status).toBe(0);
    expect(calls).toHaveLength(0);
    expect(result.stdout).toContain("Skipping Backup service deployment");
  });

  it("rejects malformed digests before hitting the Coolify API", () => {
    const { result, calls } = runDeployScript({
      TARGET_DIGEST: "sha256:not-a-valid-hex",
    });

    expect(result.status).not.toBe(0);
    expect(calls).toHaveLength(0);
    expect(result.stderr).toContain("Invalid SHA256 digest");
  });
});
