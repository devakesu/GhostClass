/** @vitest-environment node */
import { describe, expect, it } from "vitest";

const {
  parseBranchRefs,
  selectPrunableBranches,
} = require("../prune-branches");

describe("prune-branches", () => {
  it("parses git for-each-ref branch lines", () => {
    const parsed = parseBranchRefs(
      ["main|", "fix/session|[gone]", "feat/ui|[ahead 1]", "4.7.2|"].join("\n"),
    );

    expect(parsed).toEqual([
      { name: "main", track: "" },
      { name: "fix/session", track: "[gone]" },
      { name: "feat/ui", track: "[ahead 1]" },
      { name: "4.7.2", track: "" },
    ]);
  });

  it("selects [gone] branches while protecting main and current branch", () => {
    const branches = [
      { name: "main", track: "[gone]" },
      { name: "master", track: "[gone]" },
      { name: "feat/current", track: "[gone]" },
      { name: "fix/merged-pr", track: "[gone]" },
      { name: "feat/active", track: "[ahead 2]" },
      { name: "4.7.2", track: "" },
    ];

    const result = selectPrunableBranches({
      branches,
      currentBranch: "feat/current",
      mergedBranches: new Set(["4.7.2", "fix/merged-pr", "main"]),
      includeMerged: false,
    });

    expect(result.gone).toEqual(["fix/merged-pr"]);
    expect(result.merged).toEqual([]);
  });

  it("includes merged non-gone branches only when includeMerged is true", () => {
    const branches = [
      { name: "main", track: "" },
      { name: "fix/merged-pr", track: "[gone]" },
      { name: "4.7.2", track: "" },
      { name: "feat/wip", track: "" },
    ];

    const result = selectPrunableBranches({
      branches,
      currentBranch: "main",
      mergedBranches: new Set(["main", "fix/merged-pr", "4.7.2"]),
      includeMerged: true,
    });

    expect(result.gone).toEqual(["fix/merged-pr"]);
    expect(result.merged).toEqual(["4.7.2"]);
  });
});
