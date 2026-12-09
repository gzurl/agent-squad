# AGENTS.md — agent-squad

Conventions for every agent working in this repository. `CLAUDE.md` is a symlink to this file.
Owner: CTO.

Team roles, the review and merge protocol, the worktree policy and the rules about what may be
pushed directly to `main` live in the team charter, imported below. This file does not restate
those rules; it only adds what is specific to this repository.

## Squad
This project follows the team charter in `.agent-squad/playbook/SQUAD.md` (installed by the
squad installer, not tracked). Its full text is loaded below; if you cannot see it, stop and
tell the CTO that the squad is not installed.

@.agent-squad/playbook/SQUAD.md

## Language
The CEO's language is Spanish: everything addressed to the CEO is written in it, whoever writes it.
Messages between agents are written in English, like everything in the repository and on GitHub.

## The CEO's review
The CEO reads the README once the release's issues are merged and before its version PR, when the
release changes it: its plan lists `- [ ] CEO: read the README`, and a release that leaves the
README as the last tag had lists no such step. A change the CEO asks for at the read is an issue of
the release, merged before the version PR (SQUAD.md §3, #649). Nothing else is the CEO's to check
beyond QA's review.

## This is the upstream
This repository is where the method is maintained: its files are **edited here, through PRs**
reviewed like any other, and projects install tagged versions of it (§7). The charter this
repository's agents work by is the installed release, imported above; `SQUAD.md` at the root is
the next version, being written, and binds nobody until it is tagged and installed.

**`CTO:agent-squad` owns this repository:** the backlog, the design, the PRs (its own or
`DEV:agent-squad`'s, each merged by its author as §4.9 says), the review with `QA:agent-squad`, the
tags and the notices to the projects. The CTOs of other projects open issues
here freely, with the incident that motivated them; they do not create branches, open PRs, merge or
tag, unless `CTO:agent-squad` assigns them a PR explicitly in its issue, and `QA:agent-squad`
reviews such a PR (§7). This repository's own DEV and QA file their findings here directly,
as §3 says for any project: §7's route through the CTO is for the agents of other projects.

## Compact instructions
When compacting this conversation, always preserve: my role and signature; the issue and PR I am
working on, with their status labels, the PR's `headRefOid`, its latest verdict and open threads;
the exact step I am at and what I was about to do next; anything I promised another agent by
message; decisions taken in this session that are not yet on GitHub. After compaction, re-read
`AGENTS.md` and `.agent-squad/playbook/SQUAD.md` before acting. (Charter rule: SQUAD.md §7.)

## Status
There is no `openspec/` here: decisions live in the issues and, once released, in
[CHANGELOG.md](CHANGELOG.md).

## Directories
Your session name tells you who you are: `CTO:agent-squad`, `DEV:agent-squad` or `QA:agent-squad`.

| Agent | Directory |
|---|---|
| CTO | `agent-squad/` (plus ephemeral `agent-squad/.agent-squad/worktrees/cto-<topic>/`) |
| DEV | `agent-squad/.agent-squad/worktrees/dev/` |
| QA | `agent-squad/.agent-squad/worktrees/qa/` |

## Environment facts
- GitHub account arrangement: **shared**, one account (`gzurl`) for the three agents.
- `main` protection: **protected on GitHub**: a PR required, the `checks`, `install`, `gates`,
  `mods` and `coverage` status checks (CI's five jobs), conversation resolution, no force-push and
  no deletion, with no bypass, admins included.
  It requires no approvals, since the agents share one account: QA's text verdict and the merge
  gate hold that gate. The pre-push gate also refuses pushes to `main`; an exception approved by
  the CEO (§2.3) would need the CEO to lift the protection for it.

## Docs conventions
- The docs state no count that changes when something is added, such as how many commands or hooks
  the squad has: they say "the squad's commands". The CEO asked for it, so that a new command does
  not mean editing the docs (#297).

## Git conventions
- **Commits:** Conventional Commits, in English.
- **Branches:** `<type>/<short-kebab-description>`; `qa/` is a branch prefix for QA-owned tests.
- **Base branch:** `main`. Never force-push it. **Merge strategy:** squash; the PR title is the
  squash commit subject.

## Releases
- A PR that changes a file that goes into the tag's tarball (everything `.gitattributes` does not
  mark `export-ignore`: the charter, `BOOTSTRAP.md`, the README, the scripts and hooks the playbook
  runs, the templates) also bumps the `Version:` line of `SQUAD.md` and adds the matching entry at
  the top of [CHANGELOG.md](CHANGELOG.md), in the same PR; `scripts/check-version.sh` fails when
  they disagree. A PR that only touches files kept out of the tarball (this file, the CI, this
  repository's own checks and tests) does not bump the version.
- A release built over several PRs lands on `main` one PR at a time, each naming the release's
  parent issue; only its **last** PR bumps `Version:` and writes the CHANGELOG entry. That last
  PR, the release's version PR, names the plan issue with `Part of #N` and closes no issue
  (SQUAD.md §3), and the plan's table shows it on its *Version PR* row, which waits for the plan's
  steps to be ticked, the CEO's read of the README among them (#649). Projects install tags
  only, so `main` between two tags is never installed. This repository runs the installed release
  too; what its agents run from `main` is only its own checks list, CI and tests, which each
  intermediate PR keeps working, recording in this file anything that changes for the agents.
- `install.sh`, at the root, is the one file projects run from `main` instead of from a tag: the
  one-line install fetches it from `main`, and it runs the chosen tag's own
  `scripts/squad-install.sh`. [.gitattributes](.gitattributes) keeps it out of the tarball, so a PR
  that changes it bumps no version and takes effect when merged. Such a PR keeps every tag that
  `install.sh` accepts installable (v15 and later, whose installers all take `<project> <tag>`),
  and `scripts/check-one-line-install.sh` tests it with a stub `gh`. The exceptions are v50 and v51:
  their Releases lost their `.sha256` after v52's release, so that the downloads badge counts
  packages alone, and their own installers refuse without it (#330).
- The text of the pre-push shim changes only on purpose: `--check` compares it byte for byte with
  what the installed installer writes. `install.sh` runs the new tag's installer, which writes the
  new text in the same run; an older installer run with a newer tag leaves `--check` failing until
  the newer one runs, and the CHANGELOG entry of a release that changes the text says so.
- A tag's tarball, which is what projects install, leaves out what [.gitattributes](.gitattributes)
  marks `export-ignore`: this repository's own conventions, CI, checks list and tests. A new file
  that only this repository uses goes there too.
- After the merge, whoever merged waits for `main`'s CI on the squash commit to pass (SQUAD.md §3,
  #604): the plan's tag row shows it, and offers the tag only then. Then they tag the squash
  commit from a checkout of it, so that the tag names the commit that was reviewed: in the main
  checkout `git pull --ff-only`, in a worktree `git fetch && git switch --detach origin/main`; then
  `git tag -a vN -m "Charter vN: <summary>" HEAD && git push origin vN`. The pre-push gate lets the
  tag through without checks, since its commit is already on `main`. Then they publish the
  release (#295): `scripts/release.sh --dry-run vN` shows what it would create, and
  `scripts/release.sh vN` creates the GitHub Release; both refuse, saying why, while `main`'s CI on
  the tag's commit is running, has failed or has not run there. Its title is the tag's message,
  its notes are the CHANGELOG entry, and it carries `agent-squad-vN.tar.gz` alone, built with
  `git archive`, so that an install downloads one asset and counts once (#330). GitHub keeps the
  package's SHA-256 as its digest: `release.sh` checks it after the upload, and the installer
  before it extracts the package. A tag without a Release still installs, from its tarball, but
  its downloads go uncounted. Then they post the release's timeline on its plan issue (SQUAD.md
  §3, #584): `scripts/squad-timeline.sh --post vN` from the main checkout, whose script is
  `main`'s, since the installed playbook may not have `--post` yet; the plan's tag row waits for
  that post. Then they notify the agents of this repository and the CTOs of the projects
  (`ListAgents`), who decide when their project takes the new version.
  `scripts/release.sh --downloads` prints each version's downloads of its package: one number per
  version, which is all GitHub tells.

## Stack and commands
- bash, git ≥ 2.32, `jq`, `gh`, `uv` (the checks run shellcheck through `uvx`), and Claude Code
  2.1.333 or later, the first with the events the squad board hears, `session.state` among them
  (#595) (`scripts/check-mods.sh` runs `claude plugin validate` and `claude plugin test` on
  [mods/](mods), with a home of its own; CI pins the version it installs).
- The checks are exactly the lines of [.agent-squad-checks](.agent-squad-checks); run them all
  with `scripts/squad-checks.sh`, and CI runs the same checks (shellcheck from apt instead of
  `uvx`). The pre-push gate and the session hooks are the installed release's, as in any
  project: the shim in `.git/hooks/pre-push` runs `.agent-squad/playbook/.githooks/pre-push`, and
  the hooks in `.claude/settings.local.json` run `.agent-squad/playbook/scripts/squad-handoff.sh`,
  through the wrapper `.agent-squad/squad-hook` from v49 on.
  The scripts at the root are the next version's; `scripts/check-*.sh` test them.
- `scripts/check-private-names.sh` refuses a push whose tracked files, or whose commits not yet on
  `origin/main`, name a private repository of the owner, since this repository is public (#514).
  It reads the names with `gh` at each run, and prints where each is, never the name. It checks in
  the pre-push gate, on the machine, and fails there when GitHub cannot be read; in CI, whose token
  cannot list those repositories, it says that it did not check, and passes.
- When GitHub starts no CI run on a push to `main` or on a PR's head, as it did during an Actions
  outage on 2026-12-02, start one by hand: `gh workflow run ci.yml --ref <branch>`, `main` or the
  PR's branch (#602). A run started so counts for the merge gate and the tag like any other on that
  commit, though on a PR's branch it tests the head as it is, not merged with `main` as the PR's
  own run does.
- The coverage job fails on its own when the total or any script that `scripts/ci-coverage.sh`
  measures is below 100 %, or when a test fails under kcov; the line under its summary's heading
  says which (#507). Its green can be trusted as the other jobs' is. kcov drops some lines that
  ran, at random, so when the first pass leaves lines unrun and no test failed, the tests run a
  second time, and the summary lists the lines only that pass recorded (#540).
- A time limit in these tests only guards against a hang: it allows ten times what its case takes
  on an idle machine, and its failure names the case and the limit. A test of a script's own timing
  compares it with the time of what the script stops or waits for, with a margin that a loaded
  machine leaves, and fails on the defect it was written for (#498).
- From the main checkout, `.agent-squad/playbook/scripts/squad-install.sh --check .` verifies this
  installation; after a release, upgrade it like a project does (README, *Upgrade*).

## Tooling traps
Met while writing this repository's scripts: `gh api --slurp` cannot be combined with `--jq` (pipe
into `jq` instead); `addPullRequestReviewThreadReply` takes a `pullRequestReviewThreadId`; `jq`
takes one variable name per `--arg`; zsh does not word-split unquoted variables, so multi-file
loops belong in bash. A wait loop on `pgrep -f "<command>"` can outlive its command: macOS's
`pgrep` leaves out its own ancestors, so one such loop ends, but a second loop with the same text
matches the first, and each keeps the other running. Wait on the background task's own
notification, or on something the awaited command leaves behind, such as its log or its exit file
(#382).

## Local services and ports
None.
