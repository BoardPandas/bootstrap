#!/usr/bin/env bash
# Sourced by _git-commit-filter.sh, not executed: the changelog contract the
# two commit hooks enforce (check-changelog-staged.sh blocks,
# pre-commit-changelog-reminder.sh advises).
# Split from _git-commit-filter.sh, which decides WHICH commands are commits;
# this file decides whether a commit's repo state meets its changelog contract.
# Every function runs with the cwd already anchored at the target repo's root
# (anchor_to_repo_root).

# Reads the "version" field out of package.json content on stdin.
read_version() {
  sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1
}

# The version this commit is shipping, per the working tree. Empty when the repo
# has no package.json -- the template is cloned into non-Node repos too, and a
# gate that blocks every commit there is a gate people rip out.
current_version() {
  [ -f package.json ] || return 0
  read_version < package.json
}

# ---------------------------------------------------------------------------
# The three checks below test STATE and CONSEQUENCE, never the command's text.
#
# A PreToolUse hook fires BEFORE the command runs, so the tempting shortcut is to
# accept any command that *says* it stages the changelog. That is a gate on
# intent, and intent is satisfiable without doing the thing: `git add CHANGELOG.md`
# stages nothing when the file is unmodified, so the exemption fires for exactly
# the commits it exists to stop. This file carried that bug until 2026-08-21.
# (LL-G kb/claude-code/hook-validates-text-not-state.md)
#
# Diffing against HEAD instead of the index is what removes the need for any text
# exemption: it sees the edit whether or not it has been staged yet. The tradeoff
# is real and belongs in the block message -- the changelog edit must be its own
# step, before the commit call.
# ---------------------------------------------------------------------------

# True when CHANGELOG.md differs from HEAD (staged or merely edited).
changelog_was_edited() {
  ! git diff --quiet HEAD -- CHANGELOG.md 2>/dev/null
}

# True when package.json's version differs from HEAD's.
version_was_bumped() {
  [ -f package.json ] || return 0
  local now before
  now=$(current_version)
  before=$(git show HEAD:package.json 2>/dev/null | read_version)
  [ -n "$now" ] && [ "$now" != "$before" ]
}

# True when CHANGELOG.md actually names the version being shipped. "The file
# changed" is weak; "the file documents this release" is the invariant, and it is
# the one that catches an edit that silently landed in the wrong section.
changelog_names_version() {
  local v
  v=$(current_version)
  [ -n "$v" ] || return 0
  grep -qF "## [$v]" CHANGELOG.md 2>/dev/null
}

# ---------------------------------------------------------------------------
# Which changelog contract the TARGET repo keeps.
#
# The gate judges the repo a command commits to (cd / git -C), and repos built
# from this template do not all keep this template's contract. tcg writes one
# file per commit under changelog.d/ and gets its version at release; LL-G
# collects entries under [Unreleased] and bumps a package.json version that marks
# no release, so that version never gets a heading. Holding both to "one
# '## [X.Y.Z]' section per commit" blocked commits that followed their own rules
# and left SKIP_CHANGELOG=1 as the only way through, which teaches the escape
# hatch instead of the contract.
#
# The policy is read from the target's committed data only. Running the target
# repo's own gate script would execute unreviewed code from whatever repo a
# command happens to point at.
#
#   fragments   changelog.d/ is tracked
#   none        neither CHANGELOG.md nor changelog.d/ is tracked
#   unreleased  HEAD's [Unreleased] section has entries AND HEAD's version has no
#               heading. Both, because this template keeps [Unreleased] empty and
#               heads every version: one stray signal alone must not relax it.
#   versioned   everything else -- this template's own contract
# ---------------------------------------------------------------------------
changelog_policy() {
  if [ -n "$(git ls-files -- changelog.d | head -1)" ]; then
    echo fragments
  elif [ -z "$(git ls-files -- CHANGELOG.md)" ]; then
    echo none
  elif head_unreleased_has_entries && ! head_heads_its_version; then
    echo unreleased
  else
    echo versioned
  fi
}

# The non-blank body of the "## [Unreleased]" section on stdin, up to the next
# "## " heading.
unreleased_body() {
  awk '/^## \[Unreleased\]/ { f = 1; next } f && /^## / { exit } f && NF'
}

head_unreleased_has_entries() {
  [ -n "$(git show HEAD:CHANGELOG.md 2>/dev/null | unreleased_body)" ]
}

# True when HEAD's CHANGELOG.md has a heading for HEAD's package.json version, or
# when there is no version to look for (that is no evidence of the unreleased
# policy, so the strict contract stays).
head_heads_its_version() {
  local v
  v=$(git show HEAD:package.json 2>/dev/null | read_version)
  [ -n "$v" ] || return 0
  git show HEAD:CHANGELOG.md 2>/dev/null | grep -qF "## [$v]"
}

# True when the [Unreleased] section differs from HEAD's. An edit to an older
# dated section changes the file but documents nothing new.
unreleased_was_edited() {
  [ "$(git show HEAD:CHANGELOG.md 2>/dev/null | unreleased_body)" != \
    "$(unreleased_body < CHANGELOG.md 2>/dev/null)" ]
}

# True when a change file is new in this commit: staged as added, or written but
# not yet staged (the same "see the edit before it is staged" stance as
# changelog_was_edited). Editing an existing file does not count -- every commit
# adds its own.
fragment_was_added() {
  { git diff --cached --name-only --diff-filter=A -- changelog.d 2>/dev/null
    git ls-files --others --exclude-standard -- changelog.d 2>/dev/null
  } | grep -E '\.md$' | grep -qvE '(^|/)README\.md$'
}

# True when the target repo's own changelog contract is met. Both commit hooks
# ask this, so the advisory reminder cannot drift from the blocker.
changelog_contract_met() {
  case "$(changelog_policy)" in
    none)       return 0 ;;
    fragments)  fragment_was_added ;;
    unreleased) unreleased_was_edited && version_was_bumped ;;
    *)          changelog_was_edited && version_was_bumped && changelog_names_version ;;
  esac
}
