#!/usr/bin/env bash
# PreToolUse hook (matcher: Bash, if: Bash(git commit*)).
# Enforces the changelog-and-version contract in .claude/rules/commit-changelog.md.
#
# Exit 0 = allow. Exit 2 = block.
#
# A blocking hook's STDOUT IS DISCARDED -- the message must go to stderr or the
# user gets a refused command with no reason attached. That is what happened
# here for every block until 2026-07-29; the harness reported literally
# "No stderr output". (LL-G kb/claude-code/hook-empty-path-formats-repo.md)
#
# Three checks, all on STATE rather than on the command's text (see the long
# comment in _git-commit-filter.sh for why that distinction is the whole point):
#   1. CHANGELOG.md differs from HEAD.
#   2. package.json's version differs from HEAD's.
#   3. CHANGELOG.md contains a "## [<version>]" section for that version.
#
# Check 3 is what makes 1 and 2 more than theatre: an edit that landed in the
# wrong place satisfies 1, and a bump with no entry satisfies 2.
#
# Those three are this template's contract. A target repo that keeps a different
# one is held to its own instead (changelog_policy in _git-commit-filter.sh):
#   changelog.d/ tracked     -> a new change file under changelog.d/
#   [Unreleased]-only repo   -> an [Unreleased] edit plus a version bump
#   no changelog tracked     -> nothing to enforce
#
# Escape hatches (exit 0 without requiring anything):
#   - Merge commits (MERGE_HEAD exists) -- the merged branches carry their own entries.
#   - git commit --amend -- the commit being rewritten already carried its entry.
#   - The initial commit -- there is no HEAD to diff against.
#   - SKIP_CHANGELOG=1 prefixed onto the command -- for reverts, hotfixes, trivial
#     commits. Read from the command TEXT: the harness spawns this hook itself, so
#     a variable set on the Bash tool's command line is not in this process's env.
#
# In a repo with no package.json the version checks self-disable and this
# degrades to check 1, because a gate that blocks every commit in a non-Node repo
# is a gate that gets deleted.

. "$(dirname "$0")/_git-commit-filter.sh"

read_hook_input

# The settings.json "if" rule fires conservatively on commands containing opaque
# substitutions, so re-check here before doing anything.
is_git_commit || exit 0

anchor_to_repo_root || exit 0
is_changelog_exempt && exit 0

POLICY=$(changelog_policy)
[ "$POLICY" = none ] && exit 0

# The recovery steps for the contract this repo keeps.
recovery_steps() {
  echo "  1. Review what you are shipping:  git diff --cached --stat"
  case "$POLICY" in
    fragments)
      echo "  2. Add a new change file under changelog.d/, in the form this repo's"
      echo "     changelog rule describes. Its version is assigned at release."
      echo "  3. git add changelog.d/"
      ;;
    unreleased)
      echo "  2. Add an entry under '## [Unreleased]' in CHANGELOG.md, describing the"
      echo "     change from the user's perspective. This repo adds no version heading."
      echo "  3. Bump the version in package.json (at least Patch)."
      echo "  4. git add CHANGELOG.md package.json"
      ;;
    *)
      echo "  2. Add a '## [<version>] - <date>' section to CHANGELOG.md, directly below"
      echo "     '## [Unreleased]', describing the change from the user's perspective."
      echo "  3. Bump the matching version in package.json (at least Patch)."
      echo "  4. git add CHANGELOG.md package.json"
      ;;
  esac
}

# Every failure path prints the same tail, because the recovery is the same and
# the ordering of the checks is an implementation detail to the reader.
fail() {
  {
    printf '%s\n' "$@"
    echo ""
    recovery_steps
    echo ""
    echo "This hook runs BEFORE your command, so folding the edit into the same"
    echo "compound command does not count -- make it a separate step first."
    echo ""
    echo "Exempt: merge commits, --amend, the initial commit. For a genuinely"
    echo "trivial commit, prefix the command itself:"
    echo ""
    echo "     SKIP_CHANGELOG=1 git commit -m \"...\""
    echo ""
    echo "The prefix must ride on the same command being judged -- the hook reads"
    echo "it out of the command text, not out of its own environment, which the"
    echo "harness gives it rather than your shell."
  } >&2
  exit 2
}

case "$POLICY" in
  fragments)
    fragment_was_added ||
      fail "BLOCKED: no new change file under changelog.d/." \
           "This repo records each commit in its own file there, not in CHANGELOG.md."
    exit 0
    ;;
  unreleased)
    unreleased_was_edited ||
      fail "BLOCKED: the '## [Unreleased]' section of CHANGELOG.md is unchanged from HEAD." \
           "This repo collects entries there and gives versions no heading."
    version_was_bumped ||
      fail "BLOCKED: the version in package.json is unchanged from HEAD ($(current_version))." \
           "Every commit bumps at least the Patch segment."
    exit 0
    ;;
esac

changelog_was_edited ||
  fail "BLOCKED: CHANGELOG.md is unchanged from HEAD."

version_was_bumped ||
  fail "BLOCKED: the version in package.json is unchanged from HEAD ($(current_version))." \
       "Every commit bumps at least the Patch segment."

changelog_names_version ||
  fail "BLOCKED: CHANGELOG.md has no '## [$(current_version)]' section." \
       "The changelog changed, but it does not document the version being shipped."

exit 0
