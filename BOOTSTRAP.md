# Squad Bootstrap

> **Owner:** the CTO agent. **Read by:** the CTO only, once per project, before the first task. DEV and QA never need this file.
> **Companion of** [SQUAD.md](SQUAD.md), which holds the rules; this file holds the one-time procedure that puts a repository in the state those rules assume. Both are maintained in the `agent-squad` repository and installed into projects at a tagged version (row 0); in a project this file is `.agent-squad/playbook/BOOTSTRAP.md`.
> **Targets GitHub**, one machine, and three Claude Code sessions.

## How to run it
First ask the CEO which language to use with them (SQUAD.md, *Language*); until they answer, use the language they write in. Row 10 records it in `AGENTS.md`, *Language*.

Walk the table top to bottom. For each artifact, run the check; if it fails, do what the matching column says. Never guess a decision the CEO must make: ask, as options with a recommendation. When everything passes, record in `AGENTS.md` anything this run decided (protected `main` or not, shared account or not, mapped labels), then start *Our Project* (SQUAD.md §9).

Two situations are different throughout:
- **Empty repository:** no commits on the remote. Create freely.
- **Repository with history:** read what exists (conventions, CI, docs, labels, branch protection) before creating anything; never overwrite, and reconcile differences with the CEO and in `AGENTS.md`.

## The table

| # | Artifact | Check | Empty repository | Repository with history |
|---|---|---|---|---|
| 0 | The squad, installed at the chosen tag | `"$p/scripts/squad-install.sh" --check .` passes, where `p` is `.agent-squad/playbook` of the main checkout, except its items for `.agent-squad-checks` and the `AGENTS.md` import, which rows 9b and 10 complete, and, on an empty repository, the worktrees and the default branch, which rows 5 and 13 complete | Run the installer as the `agent-squad` README says (*Quick start*); what it changes reaches `main` as *The installer's files* below says | Same; it never overwrites a project file: resolve with the CEO what it reports instead (for instance a `core.hooksPath` already set) |
| 1 | Three sessions, `CTO:<project-name>`, `DEV:<project-name>`, `QA:<project-name>`, launched from `<repo>/`; optionally each with the `/color` the squad board gives its role: yellow for the CTO, blue for DEV, green for QA | `ListAgents` shows DEV and QA; each confirms it started from the main checkout | Ask the CEO to launch or relaunch the missing ones from `<repo>/`, as the installer's next steps say | Same |
| 2 | `gh` authenticated with `repo` and `workflow` scopes | `gh auth status` lists both scopes | Ask the CEO to run `gh auth refresh -h github.com -s workflow` | Same |
| 3 | Toolchains for the stack | The stack's interpreter, package manager and linters run | Ask the CEO to install what is missing | Same |
| 4 | GitHub account arrangement | Do the agents share one account? (`gh api user` in each session) | Record the answer in `AGENTS.md`; it selects the verdict mechanism (SQUAD.md §2.2) | Same |
| 5 | Base branch `main` on the remote | `gh repo view --json defaultBranchRef,isEmpty` | Open an issue for the bootstrap commit and get the CEO's approval there (SQUAD.md §2.3); the CTO then makes it in the main checkout, the one commit it makes there (SQUAD.md §2.4), since no worktree exists before it (minimal, stack-agnostic, with a first `.agent-squad-checks` holding one stack-agnostic check, `git diff --check $(git hash-object -t tree /dev/null) HEAD`, until row 9b lists the CI's) and pushes it with `SQUAD_MAIN_EXCEPTION=#<issue>`: the gate still runs the checks, and refuses a push without a list | Nothing to do; if the default branch is not `main`, record it in `AGENTS.md` and read `main` as that branch everywhere |
| 6 | Branch protection on `main`, and on the release branches if the project has any (SQUAD.md §2.3) | `gh api repos/{owner}/{repo}/branches/main/protection` (403 = plan does not allow it), and the same for each branch a pattern of `.agent-squad-release-branches` matches | If allowed: require a PR, status checks and conversation resolution, forbid force-push, no bypass, on `main` and on each pattern of `.agent-squad-release-branches`; if not, say so: either way, record it in `AGENTS.md` as `templates/AGENTS.md` words it | Same; remove any bypass (one left for `openspec/`, for instance): the charter has none; record it |
| 6b | Repository merge settings | `gh api repos/{owner}/{repo} --jq '{squash_merge_commit_title,squash_merge_commit_message,allow_merge_commit,allow_rebase_merge}'` shows `PR_TITLE`, `PR_BODY`, `false`, `false` | `gh api -X PATCH repos/{owner}/{repo} -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=PR_BODY -F allow_merge_commit=false -F allow_rebase_merge=false` | Same, after checking with the CEO that squash-only suits the existing history |
| 7 | Labels | `"$p/scripts/squad-setup-labels.sh" --check` exits 0: every label of the table below is there, with its color and description | Delete GitHub's default labels, which `--check` lists as not in the table (`gh label delete`); then `"$p/scripts/squad-setup-labels.sh"` creates the table | Run `--check` first, and keep any label it lists as not in the table that an open issue uses, mapping the rest with the CEO; then the script creates what is missing and corrects what differs, and deletes nothing |
| 8 | First milestone | `gh api repos/{owner}/{repo}/milestones` | Create it, with its plan issue, once the first deliverable of two or more issues is planned (SQUAD.md §3); an issue handed out on its own needs none | Same, unless one fits |
| 9 | `.github/` templates and CI | `ISSUE_TEMPLATE/task.md`, `PULL_REQUEST_TEMPLATE.md` and a CI workflow (lint, format check, type check where the language has one, tests) exist | The installer created the templates; the install PR adds a first CI, which runs each line of `.agent-squad-checks` (*The installer's files*), and the first scaffolding issue adds the stack's setup to it | The installer kept any existing templates: evaluate them with the CEO and reconcile; a repository with no CI gets the first CI in its install PR, as an empty one does |
| 9b | Pre-push gate (SQUAD.md §4.2) | `.agent-squad-checks` lists the commands CI runs, one per line, each in the project's environment; `--check` reports that the gate refuses a failing check; `"$p/scripts/squad-checks.sh"` exits 0 on `main`; from the main checkout, with the worktrees in place, the project's test runner collects nothing under `.agent-squad/` (`npx jest --listTests` or `pytest --collect-only -q`, piped to `grep .agent-squad/`, prints nothing); in a project that uses Git LFS, `--check`'s LFS item passes | Write the stack's checks in `.agent-squad-checks` with the first scaffolding issue, which the first CI then runs too, and exclude `.agent-squad/` in each tool that walks the tree (`templates/AGENTS.md`, *Tools that walk the tree*). If the project adopts Git LFS, put `git lfs pre-push "$@"` in an executable `.git/hooks/pre-push.local`, which the shim runs before the gate: `git lfs install` cannot add its hook where the shim is | Write `.agent-squad-checks` from the existing CI; exclude `.agent-squad/` the same way. A project that used Git LFS before the install already has LFS's hook as `pre-push.local`; one that adopts it later adds it as for an empty repository, then runs `git lfs push --all origin`, since files pushed before the hook was there reached the remote as pointers |
| 10 | `AGENTS.md`, loaded by `CLAUDE.md` | Both exist, and `CLAUDE.md` loads `AGENTS.md`: as a symlink to it, which `git ls-tree HEAD CLAUDE.md` shows as mode `120000`, or as a file that imports `@AGENTS.md` on a line of its own, outside code and comments; `--check` passes either. The import is the way where git writes no symlinks: on Windows, a checkout has `CLAUDE.md` as a link only with git's `core.symlinks=true` and Developer Mode (or administrator rights), and without them git writes a text file that holds `AGENTS.md`, and the charter is not loaded; `AGENTS.md` has the *Squad* section of `templates/AGENTS.md`, word for word, which `diff <(awk '{sub(/\r$/, "")} /^## /{on = ($0 == "## Squad")} on' AGENTS.md) <(awk '/^## /{on = ($0 == "## Squad")} on' .agent-squad/playbook/templates/AGENTS.md)` shows by printing nothing (`--check` tests only the section's import line, and fails until it is there), and the *Compact instructions* section (template below) | Create both (stack, commands, directories, language, conventions, the two sections) | Read the existing instruction files first; reconcile into `AGENTS.md` with the CEO |
| 10b | Session hooks | `jq` is installed (the hook script reads its JSON payload with it); `--check` reports the squad's hooks in `.claude/settings.local.json` and their wrapper `.agent-squad/squad-hook`, the squad's commands in `.claude/commands/`, the squad's mods enabled from the playbook, or skipped with the reason on a Claude Code older than 2.1.333, and the worktrees' copies of the project's instructions left out of every session (`claudeMdExcludes`); simulated hook input (`echo '{"session_id":"x","trigger":"auto"}' \| "$p/scripts/squad-handoff.sh" save`, then the same input to `restore`) prints a snapshot; delete `.agent-squad/handoff/x.md` afterwards | The installer merged them | Same; the installer keeps any other hook of the same event: ask the CEO whether both should run |
| 11 | `.env` conventions | `.env` is git-ignored; `.env.example` lists the variable names with empty values | Create | Check; add what is missing |
| 12 | `openspec/` layout | `vision.md`, `project.md`, `research/` exist | Create; ask the CEO for the vision | Ask the CEO whether OpenSpec applies to this project; if it does, create |
| 12b | What the CEO checks | `AGENTS.md`'s *The CEO's review* says what the CEO checks before a deliverable closes, or nothing beyond QA's review | Ask the CEO; record the answer | Same |
| 13 | Worktrees | `git worktree list` shows `.agent-squad/worktrees/dev` and `.agent-squad/worktrees/qa`, both detached at the remote's default branch (`origin/HEAD`) | The installer creates them once that branch has a commit: on an empty repository, run it again after row 5; its output still ends with the next steps for the person installing, which you are past, until `AGENTS.md` imports the charter | Same |
| 14 | Team ready | `--check` passes, every item; DEV and QA acknowledged the charter and their directories | Ping both with their role, directory and first task | Same |

## The installer's files
What the installer leaves to the CTO (rows 9b and 10) and the tracked files it changed (`.gitignore`, and the GitHub templates when it created them) reach `main` through one PR, like any change; in an empty repository the bootstrap commit of row 5 comes first. `--check` reports what is left as failing until it is done. The installer lists it under *By hand* only once `AGENTS.md` imports the charter; until then, every run ends with the next steps of the README's *Quick start* instead. The main checkout stays on `main`, so write the PR in a worktree, `git worktree add .agent-squad/worktrees/cto-squad -b chore/squad origin/main`, copy there the tracked files the installer changed, and open the PR from it; remove the worktree after the merge. A project with no CI workflow gets its first one in this PR: copy `.agent-squad/playbook/templates/ci.yml` to `.github/workflows/ci.yml`. It runs each line of `.agent-squad-checks` on every PR and on `main`, this PR included, so that the merge gate finds the check runs it needs (SQUAD.md §4.9); the first scaffolding issue adds the stack's setup to it (row 9). Before pulling in the main checkout, clear the installer's changes there, or `git pull --ff-only` refuses to overwrite them: `git checkout -- <file>` for each tracked file it modified, and delete each file it created.

The same holds at every upgrade that changes a tracked file, such as a new `.gitignore` line, or a change to a GitHub template the project keeps, which the installer does not overwrite: *By hand* names each such template, with a command that shows the change, and the release's `CHANGELOG.md` entry may name other steps. At the first install and at every such upgrade, this PR needs no issue of its own (SQUAD.md §3): its content was decided and reviewed upstream, in the release it installs, and its description names that release and each item it records, from `--check` before the setup, and from *By hand* and the `CHANGELOG.md` after it.

## Compact instructions template for `AGENTS.md`
```
## Compact instructions
When compacting this conversation, always preserve: my role and signature; the issue and PR I am
working on, with their status labels, the PR's `headRefOid`, its latest verdict and open threads;
the exact step I am at and what I was about to do next; anything I promised another agent by
message; decisions taken in this session that are not yet on GitHub. After compaction, re-read
`AGENTS.md` and `.agent-squad/playbook/SQUAD.md` before acting. (Charter rule: SQUAD.md §7.)
```

## Labels
Names are the ones SQUAD.md uses (§3); colors are pastel so that the leading emoji stands out. `squad-setup-labels.sh` reads this table, so it is the only list of the squad's labels: it creates each label the repository lacks and corrects each whose color or description differs, and `--check` only lists them (row 7). Each row keeps this shape, the name and the color in backticks, for the script to read it.

| Label | Color | Meaning |
|---|---|---|
| `👷🏼‍♂️ owner:cto` | `D8CCF5` | Owned by the CTO agent |
| `👨🏼‍💻 owner:dev` | `D8CCF5` | Owned by the DEV agent |
| `👩🏼‍🔬 owner:qa` | `D8CCF5` | Owned by the QA agent |
| `✨ feature` | `A2EEEF` | New capability |
| `🐛 bug` | `F9C0C0` | Something is not working |
| `🧹 chore` | `CFD3D7` | Tooling, maintenance, refactoring |
| `📝 docs` | `0075CA` | Documentation |
| `🔬 research` | `D4C5F9` | Spike or investigation with a written outcome |
| `🔴 P1` | `F9C0C0` | Must do next |
| `🟡 P2` | `FDF2B3` | Should do |
| `🔵 P3` | `C5DEF5` | Nice to have |
| `👨🏻‍💼 needs-ceo` | `E99695` | Waiting for a decision from the CEO |
| `📥 needs-triage` | `BFDADC` | Opened from outside the squad; waiting for the CTO's triage |
| `🚧 status:in-progress` | `FBD9A8` | Someone is actively working on it |
| `👀 status:in-review` | `006B75` | A PR is open and waiting for QA |
| `✅ status:approved` | `C3E6CB` | QA approved the last commit; the author may merge |
| `⛔ status:blocked` | `F9C0C0` | Cannot progress; the reason is in the last comment |
