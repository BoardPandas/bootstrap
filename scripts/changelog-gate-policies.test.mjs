#!/usr/bin/env node
//
// changelog-gate-policies.test.mjs -- the commit gate holds a target repo to the
// changelog contract THAT repo keeps.
//
// The gate judges the repo a command commits to, and repos built from this
// template do not all keep its "one '## [X.Y.Z]' section per commit" contract:
// some write a change file per commit under changelog.d/, some collect entries
// under [Unreleased] with a version that marks no release. Holding them to this
// template's rule blocked compliant commits and left SKIP_CHANGELOG=1 as the
// only way through.
//
// The relaxation is the risky direction, so the strict contract gets tests of
// its own here: a template-style repo must not slip into a looser policy by
// staging its entry under [Unreleased].
//
// Run with: npm test

import { test, describe } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { writeFileSync, rmSync, mkdirSync } from "node:fs";
import { join } from "node:path";

import {
  SCRIPTS,
  GIT,
  commitCmd,
  git,
  makeRepo,
  runGate,
  reminderText,
  ALLOW,
  BLOCK,
} from "./changelog-gate-fixtures.mjs";

const commitAll = (dir) => git(dir, "-c", "core.hooksPath=/dev/null", "commit", "-qam", "setup");

function withRepo(build, body) {
  const dir = build();
  try {
    body(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// A repo that records each commit as a file under changelog.d/ and keeps no
// version in package.json.
function fragmentRepo() {
  const dir = makeRepo({ withPackageJson: false });
  mkdirSync(join(dir, "changelog.d"));
  writeFileSync(join(dir, "changelog.d", "20260101T000000Z-first.md"), "---\nbump: patch\n---\n\n- first\n");
  git(dir, "add", "-A");
  commitAll(dir);
  return dir;
}

// A repo that collects entries under [Unreleased] and bumps a version that
// never gets a heading.
function unreleasedRepo() {
  const dir = makeRepo({ version: "1.1.8" });
  writeFileSync(
    join(dir, "CHANGELOG.md"),
    "# Changelog\n\n## [Unreleased]\n\n### Changed\n- earlier entry\n\n## [2026-06-14]\n- dated, not a release\n",
  );
  commitAll(dir);
  return dir;
}

const bump = (dir, v) => writeFileSync(join(dir, "package.json"), `{\n  "version": "${v}"\n}\n`);

function remind(dir) {
  return spawnSync("bash", [join(SCRIPTS, "pre-commit-changelog-reminder.sh")], {
    cwd: dir,
    input: JSON.stringify({ tool_input: { command: commitCmd() } }),
    encoding: "utf8",
  });
}

describe("a repo that keeps change files under changelog.d/", () => {
  test("blocks a commit that adds none, and says where they go", () =>
    withRepo(fragmentRepo, (dir) => {
      const { code, stderr } = runGate(dir, commitCmd());
      assert.equal(code, BLOCK);
      assert.match(stderr, /no new change file under changelog\.d\//);
      assert.match(stderr, /separate step/);
    }));

  test("editing an existing change file is not a new one", () =>
    withRepo(fragmentRepo, (dir) => {
      writeFileSync(join(dir, "changelog.d", "20260101T000000Z-first.md"), "- rewritten\n");
      git(dir, "add", "-A");
      assert.equal(runGate(dir, commitCmd()).code, BLOCK);
    }));

  test("a README in changelog.d/ is not a change file", () =>
    withRepo(fragmentRepo, (dir) => {
      writeFileSync(join(dir, "changelog.d", "README.md"), "how to write one\n");
      git(dir, "add", "-A");
      assert.equal(runGate(dir, commitCmd()).code, BLOCK);
    }));

  test("allows a staged new change file without CHANGELOG.md or a version", () =>
    withRepo(fragmentRepo, (dir) => {
      writeFileSync(join(dir, "changelog.d", "20260102T000000Z-second.md"), "- second\n");
      git(dir, "add", "-A");
      const { code, stderr } = runGate(dir, commitCmd());
      assert.equal(code, ALLOW, `should allow but blocked:\n${stderr}`);
    }));

  test("allows a new change file written but not yet staged, as for CHANGELOG.md", () =>
    withRepo(fragmentRepo, (dir) => {
      writeFileSync(join(dir, "changelog.d", "20260102T000000Z-second.md"), "- second\n");
      assert.equal(runGate(dir, commitCmd()).code, ALLOW);
    }));

  test("is judged in the target repo when the session repo keeps the template's contract", () => {
    const session = makeRepo();
    const target = fragmentRepo();
    try {
      writeFileSync(join(target, "changelog.d", "20260102T000000Z-second.md"), "- second\n");
      assert.equal(runGate(session, `${GIT} -C ${target} commit -m x`).code, ALLOW);
      assert.equal(runGate(session, commitCmd()).code, BLOCK, "the session repo itself is still held to its own");
    } finally {
      rmSync(session, { recursive: true, force: true });
      rmSync(target, { recursive: true, force: true });
    }
  });

  test("the reminder agrees: speaks without a change file, quiet with one", () =>
    withRepo(fragmentRepo, (dir) => {
      const speak = remind(dir);
      assert.equal(speak.status, 0);
      assert.match(reminderText(speak.stdout), /changelog\.d\//);
      writeFileSync(join(dir, "changelog.d", "20260102T000000Z-second.md"), "- second\n");
      assert.equal(remind(dir).stdout.trim(), "");
    }));
});

describe("a repo that collects entries under [Unreleased]", () => {
  test("allows an [Unreleased] entry plus a bump, with no version heading", () =>
    withRepo(unreleasedRepo, (dir) => {
      writeFileSync(
        join(dir, "CHANGELOG.md"),
        "# Changelog\n\n## [Unreleased]\n\n### Changed\n- new entry\n- earlier entry\n\n## [2026-06-14]\n- dated, not a release\n",
      );
      bump(dir, "1.1.9");
      const { code, stderr } = runGate(dir, commitCmd());
      assert.equal(code, ALLOW, `should allow but blocked:\n${stderr}`);
    }));

  test("blocks an [Unreleased] entry without a bump", () =>
    withRepo(unreleasedRepo, (dir) => {
      writeFileSync(
        join(dir, "CHANGELOG.md"),
        "# Changelog\n\n## [Unreleased]\n\n### Changed\n- new entry\n- earlier entry\n\n## [2026-06-14]\n- dated, not a release\n",
      );
      const { code, stderr } = runGate(dir, commitCmd());
      assert.equal(code, BLOCK);
      assert.match(stderr, /version in package\.json is unchanged/);
    }));

  test("blocks a bump whose changelog edit missed [Unreleased]", () =>
    withRepo(unreleasedRepo, (dir) => {
      writeFileSync(
        join(dir, "CHANGELOG.md"),
        "# Changelog\n\n## [Unreleased]\n\n### Changed\n- earlier entry\n\n## [2026-06-14]\n- dated, edited instead\n",
      );
      bump(dir, "1.1.9");
      const { code, stderr } = runGate(dir, commitCmd());
      assert.equal(code, BLOCK);
      assert.match(stderr, /'## \[Unreleased\]' section of CHANGELOG\.md is unchanged/);
    }));

  test("the reminder agrees: speaks before, quiet once met", () =>
    withRepo(unreleasedRepo, (dir) => {
      assert.match(reminderText(remind(dir).stdout), /\[Unreleased\]/);
      writeFileSync(
        join(dir, "CHANGELOG.md"),
        "# Changelog\n\n## [Unreleased]\n\n### Changed\n- new entry\n- earlier entry\n\n## [2026-06-14]\n- dated, not a release\n",
      );
      bump(dir, "1.1.9");
      assert.equal(remind(dir).stdout.trim(), "");
    }));
});

describe("the template's own contract does not loosen", () => {
  test("staging the entry under [Unreleased] instead of a version heading still blocks", () =>
    withRepo(makeRepo, (dir) => {
      writeFileSync(
        join(dir, "CHANGELOG.md"),
        "# Changelog\n\n## [Unreleased]\n- entry in the wrong place\n\n## [1.0.0] - 2026-01-01\n- initial\n",
      );
      bump(dir, "1.0.1");
      const { code, stderr } = runGate(dir, commitCmd());
      assert.equal(code, BLOCK);
      assert.match(stderr, /no '## \[1\.0\.1\]' section/);
    }));

  test("leftover [Unreleased] entries at HEAD alone do not switch policy", () => {
    const build = () => {
      const dir = makeRepo();
      writeFileSync(
        join(dir, "CHANGELOG.md"),
        "# Changelog\n\n## [Unreleased]\n- left behind\n\n## [1.0.0] - 2026-01-01\n- initial\n",
      );
      commitAll(dir);
      return dir;
    };
    withRepo(build, (dir) => {
      writeFileSync(
        join(dir, "CHANGELOG.md"),
        "# Changelog\n\n## [Unreleased]\n- left behind\n- another\n\n## [1.0.0] - 2026-01-01\n- initial\n",
      );
      bump(dir, "1.0.1");
      assert.equal(runGate(dir, commitCmd()).code, BLOCK, "HEAD's version still has a heading");
    });
  });
});

describe("a repo with no changelog", () => {
  test("has nothing to enforce", () => {
    const build = () => {
      const dir = makeRepo();
      git(dir, "rm", "-q", "CHANGELOG.md");
      commitAll(dir);
      return dir;
    };
    withRepo(build, (dir) => {
      const { code, stderr } = runGate(dir, commitCmd());
      assert.equal(code, ALLOW, `should allow but blocked:\n${stderr}`);
      assert.equal(remind(dir).stdout.trim(), "", "and the reminder has nothing to say");
    });
  });
});
