#!/usr/bin/env bash
# Pre-commit hook: remind Claude to update CHANGELOG.md and bump version BEFORE committing
# Fires before check-changelog-staged.sh so Claude gets the instructions first
# Always exits 0 (advisory) -- check-changelog-staged.sh handles enforcement
#
# The reminder reaches Claude only as JSON additionalContext, via
# _hook-context.sh. Plain PreToolUse stdout goes to the debug log, so the
# echo-and-exit form this used to be never once reached the model: the first
# Claude heard of the contract was the blocker's refusal.

. "$(dirname "$0")/_git-commit-filter.sh"
. "$(dirname "$0")/_hook-context.sh"

read_hook_input

# The settings.json "if" rule fires conservatively on commands containing opaque
# substitutions, so re-check here before doing anything.
is_git_commit || exit 0

# Same exemptions and same state checks as check-changelog-staged.sh, from the
# same helper -- the two must agree, or the reminder fires for commits the
# blocker then lets through (and, worse, stays silent for ones it blocks).
anchor_to_repo_root || exit 0
is_changelog_exempt && exit 0
changelog_contract_met && exit 0

# A repo that keeps its own changelog contract gets that contract's steps; the
# blocker names the specific miss.
case "$(changelog_policy)" in
  fragments)
    emit_context PreToolUse "=== CHANGE FILE REQUIRED ===

This repo records each commit as a new file under changelog.d/ (see its
.claude/rules/commit-changelog.md); the version is assigned at release. Add one,
git add changelog.d/, then retry -- as its own step, before the commit call."
    exit 0
    ;;
  unreleased)
    emit_context PreToolUse "=== CHANGELOG & VERSION UPDATE REQUIRED ===

This repo collects entries under '## [Unreleased]' in CHANGELOG.md and gives
versions no heading. Add an entry there from the user's perspective, bump the
version in package.json (at least Patch), git add CHANGELOG.md package.json,
then retry -- as its own step, before the commit call."
    exit 0
    ;;
esac

MSG=$(cat <<EOF
=== CHANGELOG & VERSION UPDATE REQUIRED ===

You are about to commit, but the changelog contract is not satisfied yet. The
next hook will block this command. Before committing:

1. Review what you are shipping: git diff --cached --stat
2. Add a new section to CHANGELOG.md, directly below '## [Unreleased]', in
   Keep a Changelog form:

     ## [<new version>] - $(date +%Y-%m-%d)

     ### Added / Changed / Deprecated / Removed / Fixed / Security
     - Entries written from the user's perspective, not implementation details.

   Then add its compare link at the bottom (see .claude/rules/commit-changelog.md).

3. Bump version in package.json to that same version (Major.Minor.Patch,
   every commit bumps at least Patch):
   - Patch: bug fixes, security patches, perf improvements, docs, refactors, config, chores
   - Minor: new features or enhancements
   - Major: never bump autonomously -- ask user first
4. Stage both: git add CHANGELOG.md package.json
5. Then retry the commit.

The version in CHANGELOG.md and the version in package.json must match.
Make these edits as their own step -- a PreToolUse hook cannot see files that
the very command it is checking has not written yet.

For a genuinely trivial commit, prefix the command itself:
   SKIP_CHANGELOG=1 git commit -m "..."

===
EOF
)

emit_context PreToolUse "$MSG"
exit 0
