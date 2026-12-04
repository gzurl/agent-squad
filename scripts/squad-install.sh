#!/usr/bin/env bash
# Install, upgrade or check the squad in a project (agent-squad #23): the tag's playbook in
# <project>/.agent-squad/playbook/, the session hooks in .claude/settings.local.json, with the
# exclusion of the worktrees' copies of the project's instructions, the
# squad's commands in .claude/commands/, a pre-push shim that runs the playbook's pre-push
# gate, the GitHub templates the project lacks, and the DEV and QA worktrees. It never overwrites or
# deletes a file the project owns, prints one line per action taken or skipped, and ends with what
# is left to do by hand.
#
# Usage: squad-install.sh [--source <dir>] <project main checkout> <tag>
#        squad-install.sh --check <project main checkout>
#   --source <dir>  install the tree in <dir> (an extracted tarball, for tests) instead of
#                   downloading the tag from GitHub
#   --check         change nothing: print one status line per item of the installation, including
#                   whether the pre-push gate really refuses a failing check
# Exit: 0 installed; 1 installed except the steps marked NOT, which need a decision; 2 bad usage, a
#       missing prerequisite, or a download or extraction that failed: nothing outside
#       .agent-squad/ was touched and the installed playbook is unchanged.
#       With --check: 0 every item passes; 1 at least one failed; 2 bad usage.
set -u
# jq on Windows ends each line with CRLF, and the shell keeps the CR in what it reads, as in an id
# sent to GitHub, which then refuses it (agent-squad #405): every jq of this script drops it here.
# Whether jq is installed is therefore asked of `type -P`, which ignores this function.
jq() { command jq "$@" | tr -d '\r'; return "${PIPESTATUS[0]}"; }

upstream="gzurl/agent-squad"
shim_marker="agent-squad pre-push shim"

# `say <step> <message>` prints one action taken or skipped; `die <message>` stops before any step.
say() { printf 'install: %-10s %s\n' "$1" "$2"; }
# `listed <word>...` joins its arguments with commas, for a step's one-line summary.
listed() { local IFS=,; printf '%s' "$*" | sed 's/,/, /g'; }
die() { echo "squad-install: $1" >&2; exit 2; }
# `sha256_of <file>` prints the file's SHA-256, with whichever of sha256sum and shasum the machine has.
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi 2>/dev/null | cut -d' ' -f1
}

# Output whose reader has gone, as when it is piped into head, must not stop the installer halfway:
# killed by SIGPIPE after the playbook and before install.log, an upgrade was once left half done
# with its exit status hidden by the pipe (agent-squad #96). Ignored, the signal becomes a failed
# write: a line is lost, not the steps after it. What the installer runs inherits the same.
trap '' PIPE

# Run from a hook, git's own variables would point every git command below at another repository.
# shellcheck disable=SC2046 # the names are split on purpose, one variable each
unset $(git rev-parse --local-env-vars 2>/dev/null)

# Arguments: the tag names a path in the download URL, so it is validated before use.
usage="usage: $0 [--source <dir>] <project main checkout> <tag> | --check <project main checkout>"
mode=install
source_dir=""
if [ "${1:-}" = "--check" ]; then
  mode=check
  shift
  [ $# -eq 1 ] || die "$usage"
else
  if [ "${1:-}" = "--source" ]; then
    [ $# -ge 2 ] || die "--source needs a directory"
    source_dir="$2"
    shift 2
  fi
  [ $# -eq 2 ] || die "$usage"
  tag="$2"
  case "$tag" in
    ''|*[!A-Za-z0-9._-]*) die "'$tag' is not a tag name" ;;
  esac
fi
for tool in git jq tar awk; do
  type -P "$tool" >/dev/null 2>&1 || die "$tool is required"
done
if [ "$mode" = install ] && [ -z "$source_dir" ]; then
  type -P gh >/dev/null 2>&1 || die "gh is required to download the tag"
  command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1 \
    || die "sha256sum or shasum is required to check the tag's package"
fi

# Each call to the remote, gh's and git's, goes through squad-timeout.sh beside this script, which
# stops it after SQUAD_GH_TIMEOUT seconds of wall-clock time (120 when unset, or not a whole number
# above 0), saying so (agent-squad #435); install.sh fetches it beside the installer it runs. An
# installer with none beside it, as one copied alone, makes those calls unbounded, as before.
net_seconds="${SQUAD_GH_TIMEOUT:-120}"
[[ "$net_seconds" =~ ^[1-9][0-9]*$ ]] || net_seconds=120
bounded() {
  if [ -x "$(dirname "$0")/squad-timeout.sh" ]; then
    "$(dirname "$0")/squad-timeout.sh" "$net_seconds" "$@"
  else
    command "$@"
  fi
}
gh() { bounded gh "$@"; }

# The project is named by its main checkout (D7 of agent-squad #23), the one directory every
# worktree shares.
project="$(CDPATH='' cd -- "$1" 2>/dev/null && pwd -P)" || die "$1 is not a directory"
common_dir="$(git -C "$project" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
  || die "$project is not a git checkout (or git is older than 2.31)"
main_checkout="$(CDPATH='' cd -- "$(dirname "$common_dir")" && pwd -P)"
top_level="$(git -C "$project" rev-parse --show-toplevel 2>/dev/null)"
top_level="$(CDPATH='' cd -- "$top_level" 2>/dev/null && pwd -P)"
if [ "$project" != "$main_checkout" ] || [ "$top_level" != "$main_checkout" ]; then
  die "$project is not the project's main checkout; pass $main_checkout"
fi

squad="$project/.agent-squad"
playbook="$squad/playbook"
manifest_file="$squad/playbook.manifest"
log="$squad/install.log"
settings="$project/.claude/settings.local.json"
# The squad's commands (agent-squad #100, #101): every commands/squad-*.md of the playbook, which
# Claude Code finds in the project's .claude/commands/, and the one .gitignore rule that covers
# them all.
commands_rule=".claude/commands/squad-*.md"
# What stays out of the project's git: the squad's directory, Claude Code's local settings and the
# commands, all written by the installer.
ignored_paths=(.agent-squad .claude/settings.local.json "$commands_rule")
needs_decision=0

# `manifest <dir>` lists every file of a tree with its kind and content hash, so that two trees
# compare equal only when they are the same byte for byte, executable bits and symlinks included.
manifest() {
  (cd "$1" && find . \( -type f -o -type l \) | LC_ALL=C sort | while IFS= read -r path; do
    if [ -L "$path" ]; then
      echo "link $(readlink "$path") $path"
    elif [ -x "$path" ]; then
      echo "exec $(git hash-object --no-filters "$path") $path"
    else
      echo "file $(git hash-object --no-filters "$path") $path"
    fi
  done)
}

# `own_rules <check-ignore arguments...>` runs git check-ignore with the project's own .gitignore
# files alone (agent-squad #296). This machine's excludes, core.excludesFile and .git/info/exclude,
# are set aside: one that ignores a directory such as .claude/ hides every rule below it, the
# project's included. git reads .git/info/exclude from the git directory, so the check runs with an
# empty one of its own, made here by hand and removed at the end. Without a temporary directory,
# only core.excludesFile is set aside.
own_rules_dir="${TMPDIR:-/tmp}"
if ! own_rules_dir="$(mktemp -d "${own_rules_dir%/}/squad-own-rules.XXXXXX" 2>/dev/null)" \
    || ! mkdir "$own_rules_dir/objects" "$own_rules_dir/refs" 2>/dev/null \
    || ! echo 'ref: refs/heads/main' 2>/dev/null > "$own_rules_dir/HEAD"; then
  rm -rf "$own_rules_dir"
  own_rules_dir=""
fi
trap 'rm -rf "$own_rules_dir"' EXIT
own_rules() {
  local own_git=()
  [ -z "$own_rules_dir" ] || own_git=(--git-dir="$own_rules_dir" --work-tree="$project")
  git -C "$project" -c core.excludesFile=/dev/null ${own_git[@]+"${own_git[@]}"} check-ignore --no-index "$@" 2>/dev/null
}
# `ignored_by_project <path>` passes when the path is ignored in fact (a negation such as
# !.agent-squad/ counts) and by a rule of the project's own root .gitignore.
ignored_by_project() {
  own_rules -q "$1" && [ "$(own_rules -v "$1" | cut -d: -f1)" = .gitignore ]
}
# `uses_lfs` passes when the project routes files through Git LFS: a .gitattributes of its own, at
# the root or tracked anywhere below it, has filter=lfs outside a comment.
uses_lfs() {
  local files
  files="$({ [ -f "$project/.gitattributes" ] && echo .gitattributes
    git -C "$project" ls-files -- ':(glob)**/.gitattributes'; } | sort -u)"
  [ -n "$files" ] || return 1
  (cd "$project" && printf '%s\n' "$files" | while IFS= read -r file; do cat -- "$file" 2>/dev/null; done) \
    | grep -v '^[[:space:]]*#' | grep -qE '(^|[[:space:]])filter=lfs([[:space:]]|$)'
}
# `squad_commands` lists the playbook's commands by file name, in order. It reads the playbook when
# called, since an install replaces it first.
squad_commands() {
  local file
  for file in "$playbook"/commands/squad-*.md; do
    [ -f "$file" ] && basename "$file"
  done
}
# `tracked_by_project <path>` passes when git tracks the path in the project: the file is the
# project's, whoever wrote it first.
tracked_by_project() { git -C "$project" ls-files --error-unmatch -- "$1" >/dev/null 2>&1; }
# `hooks_path_settings` prints where core.hooksPath is set, for the main checkout and each squad
# worktree that exists (a worktree can set it in its own config.worktree): git never runs the
# common hooks directory, and so the shim, from there.
# `known_default_branch` prints the remote's default branch as git records it for origin
# (refs/remotes/origin/HEAD): the one the pre-push gate protects and the worktrees start from. It
# fails when git does not know it; it never asks the remote.
known_default_branch() {
  local ref
  ref="$(git -C "$project" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)" || return 1
  echo "${ref#origin/}"
}
hooks_path_settings() {
  local dir value
  for dir in "$project" "$squad/worktrees/dev" "$squad/worktrees/qa"; do
    [ -d "$dir" ] || continue
    value="$(git -C "$dir" config --get core.hooksPath 2>/dev/null)" || continue
    if [ "$dir" = "$project" ]; then
      echo "'$value' in the main checkout"
    else
      echo "'$value' in ${dir#"$project"/}"
    fi
  done
}
# `lists_a_command <file>` passes when the file has a line that squad-checks.sh runs, by the same
# rule: neither blank nor a comment, indentation and a CRLF line ending aside. Without one, the
# pre-push gate refuses every push.
lists_a_command() {
  awk '{ sub(/\r$/, ""); sub(/^[[:space:]]+/, "") } $0 != "" && !/^#/ { found = 1 } END { exit !found }' "$1" 2>/dev/null
}
# `dependabot_config` prints the path of the project's Dependabot configuration, under the first of
# the two names GitHub reads that exists, and fails when it has neither (agent-squad #617).
dependabot_config() {
  local name
  for name in .github/dependabot.yml .github/dependabot.yaml; do
    [ -e "$project/$name" ] && { echo "$name"; return 0; }
  done
  return 1
}
# `own_copy <template>` prints the path of the project's own copy of a GitHub template, and fails
# when it has none: for Dependabot's configuration, under either name, so that a project that spells
# it .yaml gets no second one.
own_copy() {
  if [ "$1" = .github/dependabot.yml ]; then
    dependabot_config
  else
    [ -e "$project/$1" ] && echo "$1"
  fi
}
# `imports <file> <path>` passes when the file imports @<path> where Claude Code evaluates an
# import: a whole line at the margin (trailing blanks allowed), outside fenced code blocks and HTML
# comments. Indented, inline or commented out, it imports nothing. The line is compared byte for
# byte: in a UTF-8 locale, macOS's awk compares strings by collation, which ignores invisible
# characters, such as a zero-width space after the path (QA's finding on PR #551).
imports() {
  LC_ALL=C awk -v import="@$2" '
    /^[[:space:]]*(```|~~~)/ { fenced = !fenced; next }
    fenced { next }
    commented { if (/-->/) commented = 0; next }
    /<!--/ && !/-->/ { commented = 1; next }
    { line = $0; sub(/[[:space:]]+$/, "", line); if (line == import) found = 1 }
    END { exit !found }' "$1" 2>/dev/null
}
# `imports_charter <file>` passes when the file imports the charter.
imports_charter() { imports "$1" .agent-squad/playbook/SQUAD.md; }
# `loads_agents_md` passes when the project's CLAUDE.md loads AGENTS.md into every session: as a
# symlink to it, or, where git writes no symlinks (Windows without Developer Mode, where it writes a
# text file that holds AGENTS.md and loads nothing), as a file of its own that imports @AGENTS.md
# (agent-squad #546).
loads_agents_md() {
  case "$(readlink "$project/CLAUDE.md" 2>/dev/null)" in
    AGENTS.md|./AGENTS.md) return 0 ;;
  esac
  [ ! -L "$project/CLAUDE.md" ] && imports "$project/CLAUDE.md" AGENTS.md
}

# The squad's session hooks as the installer writes them (D5 and D10 of agent-squad #23, #164 for
# resume, #302 for the turn's end, which starts the check of the latest release when one is due,
# and #336 for /clear, a session start that runs startup's command, as startup and resume check
# the latest release every time). Each runs the hooks' wrapper in .agent-squad/ with its event, the wrapper named by its
# absolute path (agent-squad #319): Claude Code's $CLAUDE_PROJECT_DIR is the directory a session
# started in, which for a session started or resumed from a subdirectory is not the main checkout,
# and a command built on it then found no wrapper and failed, telling the session nothing. The
# settings file is this machine's, which git ignores; --check verifies that the path is this
# checkout's, and an install rewrites it once the checkout has moved. Claude Code shows a hook's
# command in brackets on every line about it, a blocked /compact included, so the command is the
# shortest that keeps the guard, the path and the event: the guard lives in the wrapper (#269).
# `sh_quoted <text>` is the text in single quotes, for sh.
sh_quoted() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
hook="$(sh_quoted "$squad/squad-hook")"
save_command="$hook save" restore_command="$hook restore" startup_command="$hook startup" resume_command="$hook resume"
turn_command="$hook turn"
# The wrapper runs the playbook's squad-handoff.sh, and reports a missing playbook to the session
# instead of failing it: a save does nothing, and the other events tell the session. A session
# whose $CLAUDE_PROJECT_DIR is not the wrapper's own checkout is told so first, at its start, its
# resume and each compaction, then the event runs as for any session (agent-squad #319). Every install
# writes it into .agent-squad/, and --check requires it byte for byte, as it does the shim. A hook
# entry is the squad's when its command runs the wrapper, or squad-handoff.sh as releases before
# v49 wrote it, so that an install replaces both.
hook_wrapper="$(cat <<'WRAPPER'
#!/bin/sh
# agent-squad's session hooks run this wrapper, which squad-install.sh writes on every install.
# It runs the playbook's squad-handoff.sh with the hook's event. A session whose project directory
# is not this checkout, as one started or resumed from a subdirectory, is told so first: its memory
# is not the squad's. When the playbook is missing, a save does nothing, and the other events tell
# the session that the charter is not installed. Every event exits 0, so the session reads it.
here="$(cd "$(dirname "$0")/.." && pwd -P)"
if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ "$(cd "$CLAUDE_PROJECT_DIR" 2>/dev/null && pwd -P)" != "$here" ]; then
  case "${1:-}" in
    startup|resume|restore) echo "Squad: this session belongs to $CLAUDE_PROJECT_DIR, not to $here: it was started or resumed from there, so its memory directory is not the squad's (SQUAD.md §2.1). Exit it, start a new session from $here without --resume, and tell the CTO." ;;
  esac
fi
f="$here/.agent-squad/playbook/scripts/squad-handoff.sh"
if [ -x "$f" ]; then exec "$f" "$@"; fi
[ "${1:-}" = save ] || echo "Squad: the charter is not installed ($f is missing). Stop and tell the CTO before doing anything else."
exit 0
WRAPPER
)"
# shellcheck disable=SC2016 # a jq definition
hook_ours='def ours: (.command // "") | (contains("squad-handoff.sh") or contains("/.agent-squad/squad-hook"));'

# Each worktree under .agent-squad/worktrees/ holds the project's tracked files, its instructions
# among them: a session launched from the main checkout loads the main checkout's at its start, and
# would load the worktree's copy again once it reads, edits or writes a file there (agent-squad
# #416). claudeMdExcludes, in .claude/settings.local.json, leaves those copies out: the CLAUDE.md
# files and the rules at a worktree's root. A subdirectory's own CLAUDE.md still loads, and the main
# checkout's rules still apply to a worktree's files. Claude Code matches each pattern against a
# file's absolute path, so the patterns hold wherever the checkout is. An entry is the squad's when
# it starts with the worktrees' directory, so that an install replaces an earlier release's.
excludes_prefix="**/.agent-squad/worktrees/"
instructions_excludes="$(jq -cn --arg prefix "$excludes_prefix" \
  '["CLAUDE.md", ".claude/CLAUDE.md", ".claude/rules/**"] | map($prefix + "*/" + .)')"
# shellcheck disable=SC2016 # a jq definition
excludes_ours='def ours: type == "string" and startswith($prefix);'

# The pre-push shim (D8 of agent-squad #23), written into the common git directory so that every
# worktree runs it. --check requires it byte for byte, comments included, as this installer writes
# it. install.sh runs the chosen tag's own installer, which writes that tag's text in the same run;
# an older installer run with a newer tag writes its own, and --check fails until the newer runs.
# Its text says git lfs pre-push (agent-squad #543): Sourcetree, in a project that uses LFS, runs
# git lfs install, which refuses a hook that is not its own, unless a line of hooks/pre-push
# contains "lfs pre-push".
hooks_dir="$common_dir/hooks"
shim="$(cat <<'SHIM'
#!/usr/bin/env bash
# agent-squad pre-push shim, written by squad-install.sh, which rewrites it on every install.
# Runs the project's own pre-push (pre-push.local), if any, then the squad's gate from the main
# checkout's .agent-squad/playbook/. When the gate cannot be found, the push is refused.
set -u
hooks_dir="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || exit 1
refs="$(cat)"

# The project's own hook first, with the arguments and the input git gave this one. A project that
# uses Git LFS runs git lfs pre-push "$@" from it. Sourcetree looks for that text in this file, and
# without it runs git lfs install, which refuses a hook that is not LFS's own.
if [ -x "$hooks_dir/pre-push.local" ]; then
  "$hooks_dir/pre-push.local" "$@" <<<"$refs" || exit
fi

# Then the gate, from the main checkout whichever worktree pushes; never a silent pass without it.
common_dir="$(git rev-parse --path-format=absolute --git-common-dir)" || exit 1
gate="$(dirname "$common_dir")/.agent-squad/playbook/.githooks/pre-push"
if [ ! -x "$gate" ]; then
  echo "pre-push: the squad's gate $gate is missing, so the push is refused. Reinstall the squad with squad-install.sh, or push with --no-verify and say so in the PR" >&2
  exit 1
fi
exec "$gate" "$@" <<<"$refs"
SHIM
)"

# The keepalive on a push's ssh connection (agent-squad #438): git push opens its connection to the
# remote before the pre-push gate runs the checks, and GitHub closes one that has been idle for
# some minutes, so a push whose checks took that long died of SIGPIPE, though they passed. It is set
# as core.sshCommand in the project's own .git/config, unless core.sshCommand is set already, by
# the project or by the machine, which is then left as it is, or GIT_SSH names a program of this
# machine's own, which core.sshCommand would override (QA's finding on PR #452).
ssh_keepalive="ssh -o ServerAliveInterval=30"

# --check: one status line per item of the installation (agent-squad #36); it changes nothing in the
# project.
# `verdict <item> <why>` prints the item as ok when <why> is empty, as FAILED with <why> otherwise.
failed_items=0
verdict() {
  if [ -z "$2" ]; then
    printf 'check: ok      %s\n' "$1"
  else
    printf 'check: FAILED  %s: %s\n' "$1" "$2"
    failed_items=$((failed_items + 1))
  fi
}
# `join` turns lines into one comma-separated line.
join() { awk 'NR > 1 { printf ", " } { printf "%s", $0 }'; }
# `real_path <dir>` resolves symlinks, so that two spellings of one directory compare equal.
real_path() { (CDPATH='' cd -- "$1" 2>/dev/null && pwd -P); }

# `gate_refusal` proves that the playbook's pre-push gate runs, not only that it exists: in a
# throw-away repository whose hooks are the playbook's, a failing check must refuse the push and a
# passing one must let it through. It prints why when that is not so, and nothing otherwise.
gate_refusal() {
  local lab="" code
  if [ ! -x "$playbook/.githooks/pre-push" ]; then
    echo "the playbook has no executable .githooks/pre-push to test"
    return
  fi
  # The sandbox's hooks are the project's playbook: it goes away even when the run is interrupted.
  # Its name is fixed before the directory exists, under TMPDIR, so that an interrupt at any moment
  # finds in the trap exactly the sandbox or nothing: not TMPDIR itself, and never a directory made
  # but not yet named, as mktemp's is until it prints its path (agent-squad #71). mkdir either makes
  # the directory or fails, so the name is this run's alone, and a failure leaves nothing to remove.
  # It is closed to others from the start by the umask, not by mkdir -m: GNU mkdir -m sets the mode
  # after making the directory, which fails on NTFS under Git Bash and left the directory behind
  # (agent-squad #277).
  lab="${TMPDIR:-/tmp}"
  lab="${lab%/}/squad-check.$$.$RANDOM$RANDOM"
  # The sandbox runs as a job with a process group of its own, which everything it starts inherits,
  # a process forked just as the interrupt arrives included: such a straggler escapes the signal and
  # would write into the sandbox after it was removed (agent-squad #71). `clear_sandbox <job>` stops
  # the whole group, waits until none of it is left, and only then removes the directory. The trap
  # reads the job from $!, which is set from the moment the job exists.
  # shellcheck disable=SC2317,SC2329 # invoked by the trap below
  clear_sandbox() {
    local polls=0
    if [ -n "$1" ]; then
      kill -KILL -- "-$1" 2>/dev/null
      wait "$1" 2>/dev/null
      while kill -0 -- "-$1" 2>/dev/null && [ "$polls" -lt 500 ]; do
        sleep 0.01  # coverage: excluded, it runs only when the killed group outlives SIGKILL for an instant
        polls=$((polls + 1))  # coverage: excluded, it runs only when the killed group outlives SIGKILL for an instant
      done
    fi
    rm -rf "$lab"
  }
  trap 'clear_sandbox "${!:-}"; exit 130' INT TERM HUP
  if ! (umask 077 && mkdir "$lab") 2>/dev/null; then
    trap - INT TERM HUP
    echo "cannot create a temporary directory"
    return
  fi
  set -m
  (
    # The machine's own git configuration (signing, protocols, templates, hooks) stays out.
    export HOME="$lab" XDG_CONFIG_HOME="$lab" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    work="$lab/work"
    git init -q --bare -b main "$lab/remote.git" && git init -q -b main "$work" || exit 3
    git -C "$work" config core.hooksPath "$playbook/.githooks"
    git -C "$work" config user.name "Squad check" && git -C "$work" config user.email check@example.com
    git -C "$work" remote add origin "$lab/remote.git"
    # `push_with <check>` commits a list with that one check and pushes it, to a branch, since the
    #  gate refuses a push to main; a commit that fails is the sandbox's failure, not a verdict on
    #  the gate.
    push_with() {
      printf '%s\n' "$1" > "$work/.agent-squad-checks"
      { git -C "$work" add -A && git -C "$work" commit -qm "$1"; } >/dev/null 2>&1 || exit 3
      git -C "$work" push -q origin HEAD:refs/heads/squad-check >/dev/null 2>&1
    }
    push_with false && exit 4
    push_with true || exit 5
    exit 0
  ) &
  set +m
  wait "$!"
  code=$?
  rm -rf "$lab"
  trap - INT TERM HUP
  case "$code" in
    0) ;;
    3) echo "cannot build a throw-away repository to test the gate in" ;;
    4) echo "the playbook's gate let a push through with a failing check" ;;
    *) echo "the playbook's gate refused a push whose check passes" ;;
  esac
}

# The squad's mods (agent-squad #172, #206, #215): the Claude Code plugins in the playbook's mods/,
# enabled for this project alone in .claude/settings.local.json, with nothing fetched. The installer
# writes, in .agent-squad/, a marketplace of the project's own, named after the project, whose
# plugins are the playbook's own directories: a plugin's source cannot leave its marketplace's
# directory, and a name that two projects shared would make one of them load the other's code.
# Claude Code reads it at each session start. The name stays the same from one release to the
# next, since a mod's store goes by it: releases before v39 put the version in it, which gave every
# release a store of its own. Mods came with Claude Code 2.1.287; the squad board hears
# session.state, which came with 2.1.333, and is refused whole by an older one (agent-squad #595).
mods_release="$playbook/mods/.claude-plugin/marketplace.json"
mods_marketplace="$squad/.claude-plugin/marketplace.json"
mods_minimum=2.1.333
# `mods_skip_reason` prints why the mods cannot be enabled here, or nothing when they can.
mods_skip_reason() {
  local version
  if [ ! -f "$mods_release" ]; then
    echo "this release has no mods"
    return
  fi
  version="$(DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 claude --version </dev/null 2>/dev/null \
    | grep -oE '^[0-9]+\.[0-9]+\.[0-9]+' | head -n 1)"
  if [ -z "$version" ]; then
    echo "Claude Code (claude) is not installed, or its version cannot be read"
  elif [ "$(printf '%s\n' "$mods_minimum" "$version" | sort -V | head -n 1)" != "$mods_minimum" ]; then
    echo "Claude Code $version is older than $mods_minimum, which the squad's mods need"
  fi
}
# `mods_name` prints the project's marketplace name: agent-squad-<directory>-<hash>, where the hash,
# of the main checkout's physical path, tells apart two checkouts of one name.
mods_name() {
  local base hash
  base="$(basename "$project" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
  hash="$(printf '%s' "$project" | git hash-object --stdin | cut -c1-6)"
  echo "agent-squad-${base:-project}-$hash"
}
# `ours` (a jq definition) lists the squad's own marketplaces in a settings file, which an install
# replaces, and nothing else: a name that starts with agent-squad-, declared as a directory that is
# a .agent-squad/ folder, as the installer has declared every one since v37, here or where a
# checkout was before it moved. A name alone would also take a project's own marketplace, such as
# agent-squad-ui-facade (PR #216). The plugins of those marketplaces are the squad's too.
# shellcheck disable=SC2016 # the $ names are jq's
mods_ours='def ours: [(.extraKnownMarketplaces // {}) | to_entries[]
  | select((.key | startswith("agent-squad-")) and .value.source.source? == "directory"
      and ((.value.source.path? // "") | tostring | endswith("/.agent-squad")))
  | .key];'
# `mods_marketplace_json` prints the project's marketplace: the release's, under the project's
# name, each plugin's source moved under playbook/mods/.
mods_marketplace_json() {
  jq --arg name "$(mods_name)" \
    '.name = $name | .plugins |= map(.source |= "./playbook/mods/" + ltrimstr("./"))' "$mods_release"
}
# `mods_defaults` prints, as a JSON array, the plugins the release enables by default
# (mods/default-plugins, one name per line, # for a comment).
mods_defaults() {
  grep -vE '^[[:space:]]*(#|$)' "$playbook/mods/default-plugins" 2>/dev/null \
    | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | jq -R . | jq -sc .
}
# `mods_settings <enable>` reads settings on stdin and prints them with the squad's marketplaces and
# their plugins removed (`ours`, and this project's name), then, when <enable> is true, this
# release's added: its marketplace at .agent-squad/, and each default plugin enabled, unless the
# person turned it off under the same name or an earlier one. An object left empty goes.
# shellcheck disable=SC2016 # the $ names are jq's
mods_settings() {
  jq --argjson enable "$1" --arg name "$(mods_name)" --arg path "$squad" --argjson defaults "$(mods_defaults)" \
    "$mods_ours"'
    def squad_market($names): split("@") | length == 2 and (.[1] | IN($names[]));
    (ours + [$name]) as $squad
    | (.enabledPlugins // {}) as $before
    | .extraKnownMarketplaces = ((.extraKnownMarketplaces // {}) | with_entries(select(.key | IN($squad[]) | not)))
    | .enabledPlugins = ($before | with_entries(select(.key | squad_market($squad) | not)))
    | if $enable then
        .extraKnownMarketplaces[$name] = {source: {source: "directory", path: $path}}
        | reduce $defaults[] as $plugin (.; .enabledPlugins["\($plugin)@\($name)"] =
            ([$before | to_entries[] | select((.key | startswith($plugin + "@")) and (.key | squad_market($squad)))
              | .value] | all))
      else . end
    | if .extraKnownMarketplaces == {} then del(.extraKnownMarketplaces) else . end
    | if .enabledPlugins == {} then del(.enabledPlugins) else . end'
}

check_installation() {
  local why version last agent worktree changed expected actual path branch local_hook reason item off

  # 9 first, as the heading of the report: which version is installed, and since when. The last
  #   line of install.log must record that version's tag: an install cut short after the playbook
  #   and before the log leaves one that does not (agent-squad #96).
  version="$(grep -o '^> \*\*Version:\*\* [0-9]*' "$playbook/SQUAD.md" 2>/dev/null | grep -o '[0-9]*$')"
  last="$(tail -1 "$log" 2>/dev/null)"
  if [ -z "$version" ]; then
    verdict "installed version" "no Version line in .agent-squad/playbook/SQUAD.md"
  elif [ -z "$last" ]; then
    verdict "installed version $version" "install.log records no install; install v$version again, which records it"
  elif [ "${last##* }" != "v$version" ]; then
    verdict "installed version $version" "install.log's last line records ${last##* }, not v$version: an install or upgrade may have been cut short; install v$version again, which records it"
  else
    verdict "installed version $version (install.log: $last)" ""
  fi

  # 1. The playbook is the tree that was installed, byte for byte.
  why=""
  if [ ! -d "$playbook" ]; then
    why="there is no .agent-squad/playbook/"
  elif [ ! -f "$manifest_file" ]; then
    why="no checksums were recorded when it was installed; install again"
  else
    changed="$(diff "$manifest_file" <(manifest "$playbook") | awk '/^[<>]/ { sub(/^\.\//, "", $NF); print $NF }' | sort -u | join)"
    [ -z "$changed" ] || why="changed since it was installed: $changed"
  fi
  verdict "playbook/ is complete and unmodified" "$why"

  # 2. The squad's hooks, exactly as the installer writes them.
  why=""
  expected="$(jq -cn --arg save "$save_command" --arg restore "$restore_command" \
    --arg startup "$startup_command" --arg resume "$resume_command" --arg turn "$turn_command" \
    '[["PreCompact", "manual", $save], ["PreCompact", "auto", $save],
      ["SessionStart", "compact", $restore], ["SessionStart", "startup", $startup],
      ["SessionStart", "clear", $startup], ["SessionStart", "resume", $resume], ["Stop", "", $turn]] | sort')"
  if ! actual="$(jq -c "$hook_ours"'[(.hooks // {}) | to_entries[] | .key as $event | .value[] | .matcher as $matcher
      | .hooks[] | select(ours) | [$event, $matcher, .command]] | sort' "$settings" 2>/dev/null)"; then
    why="cannot read .claude/settings.local.json"
  elif [ -e "$squad/squad-hook" ] && [ ! -f "$squad/squad-hook" ]; then
    # Named before the hooks, since no install writes them over it (agent-squad #356).
    why="their wrapper .agent-squad/squad-hook is not a file; remove it, then install again"
  elif elsewhere="$(jq -r --arg wrapper "$hook " '[.[][2] | select(startswith($wrapper) | not)] | first // empty' <<<"$actual")" \
      && [ -n "$elsewhere" ]; then
    why="the hooks run ${elsewhere% *}, not this checkout's wrapper $hook: the checkout moved, or another release wrote them; install again"
  elif [ "$actual" != "$expected" ]; then
    why="$(jq -rn --argjson want "$expected" --argjson have "$actual" \
      '"missing: \([($want - $have)[] | .[1]] | join(", ") | if . == "" then "none" else . end); unexpected: \([($have - $want)[] | .[1]] | join(", ") | if . == "" then "none" else . end)"')"
  elif [ ! -f "$squad/squad-hook" ]; then
    why="their wrapper .agent-squad/squad-hook is missing; install again"
  elif [ "$(cat "$squad/squad-hook")" != "$hook_wrapper" ] || [ ! -x "$squad/squad-hook" ]; then
    why="their wrapper .agent-squad/squad-hook is not the one this installer writes; install again"
  fi
  verdict "the squad's hooks are in .claude/settings.local.json and point at the playbook" "$why"

  # 11. Every squad command is the playbook's, byte for byte, and none is the project's.
  why="$(squad_commands | while IFS= read -r name; do
    path=".claude/commands/$name"
    if tracked_by_project "$path"; then
      echo "$path is tracked by git, so the project owns it: if it is a command of the project's own, rename it; if it is the squad's command committed by mistake, untrack it with git rm --cached"
    elif [ ! -f "$project/$path" ]; then
      echo "$path is missing"
    elif ! cmp -s "$playbook/commands/$name" "$project/$path"; then
      echo "$path is not the playbook's"
    fi
  done | awk 'NR > 1 { printf "; " } { printf "%s", $0 }')"
  [ -z "$why" ] || why="$why; then install again"
  [ -n "$(squad_commands)" ] || why="the playbook has no commands/squad-*.md"
  verdict "the squad's commands in .claude/commands/ are the playbook's" "$why"

  # 3. The squad's paths are ignored, by a rule of the project's own .gitignore: its directory, the
  #    local settings, and each command the playbook has.
  if [ -L "$project/.gitignore" ]; then
    why=".gitignore is a symbolic link, which git 2.32 and later do not read; replace it with a file of its own"
  else
    why="$({ printf '%s\n' .agent-squad .claude/settings.local.json; squad_commands | sed 's|^|.claude/commands/|'; } \
      | while IFS= read -r path; do
        ignored_by_project "$path" || echo "$path is not ignored by .gitignore"
      done | join)"
  fi
  verdict ".gitignore ignores .agent-squad/, .claude/settings.local.json and $commands_rule" "$why"

  # 4. The shim is the installer's, where git runs it.
  why=""
  hooks_paths="$(hooks_path_settings | join)"
  if [ -n "$hooks_paths" ]; then
    why="core.hooksPath is set ($hooks_paths), so git never runs $hooks_dir/pre-push there"
  elif [ ! -f "$hooks_dir/pre-push" ]; then
    why="there is no $hooks_dir/pre-push"
  elif ! grep -q "$shim_marker" "$hooks_dir/pre-push"; then
    why="$hooks_dir/pre-push is not the squad's shim"
  elif [ "$(cat "$hooks_dir/pre-push")" != "$shim" ] || [ ! -x "$hooks_dir/pre-push" ]; then
    why="the shim is not the one this installer writes; install again"
  fi
  verdict "the pre-push shim is installed and core.hooksPath is unset" "$why"

  # 12. A project that uses Git LFS runs LFS's pre-push from hooks/pre-push.local, which the shim
  #     runs before the squad's gate: git lfs install cannot put its hook where the shim is
  #     (agent-squad #121). The item is shown only for such a project.
  if uses_lfs; then
    why=""
    local_hook="$hooks_dir/pre-push.local"
    if [ ! -f "$local_hook" ] || [ ! -x "$local_hook" ]; then
      why="the project uses Git LFS (.gitattributes has filter=lfs), and there is no executable $local_hook; write one that runs git lfs pre-push \"\$@\", which the shim runs before the squad's gate"
    elif ! grep -q 'git lfs pre-push' "$local_hook"; then
      why="the project uses Git LFS (.gitattributes has filter=lfs), and $local_hook does not run git lfs pre-push; add git lfs pre-push \"\$@\" to it"
    fi
    verdict "Git LFS's pre-push runs from hooks/pre-push.local" "$why"
  fi

  # 5. The pre-push gate runs.
  verdict "the gate refuses a failing check and lets a passing one through" "$(gate_refusal)"

  # 6. The project's list of checks is part of the project.
  why=""
  if [ ! -f "$project/.agent-squad-checks" ]; then
    why="there is no .agent-squad-checks"
  elif ! git -C "$project" ls-files --error-unmatch .agent-squad-checks >/dev/null 2>&1; then
    why=".agent-squad-checks is not tracked"
  elif ! lists_a_command "$project/.agent-squad-checks"; then
    why=".agent-squad-checks lists no command, so the gate refuses every push"
  fi
  verdict ".agent-squad-checks exists and is tracked" "$why"

  # 7. The DEV and QA worktrees belong to this repository.
  why="$(for agent in dev qa; do
    worktree="$squad/worktrees/$agent"
    if [ ! -d "$worktree" ]; then
      echo "$agent is missing"
    elif [ "$(real_path "$(git -C "$worktree" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)")" \
        != "$(real_path "$common_dir")" ] \
      || [ "$(real_path "$(git -C "$worktree" rev-parse --show-toplevel 2>/dev/null)")" != "$(real_path "$worktree")" ]; then
      echo "$agent is not a worktree of this repository"
    fi
  done | join)"
  verdict ".agent-squad/worktrees/dev and qa are worktrees of this repository" "$why"

  # 8. Every session loads the charter.
  why="$({
    loads_agents_md \
      || echo "CLAUDE.md is neither a symlink to AGENTS.md nor a file that imports @AGENTS.md on a line of its own, outside code and comments"
    imports_charter "$project/AGENTS.md" \
      || echo "AGENTS.md does not import @.agent-squad/playbook/SQUAD.md on a line of its own, outside code and comments"
  } | join)"
  verdict "CLAUDE.md loads AGENTS.md, which imports the charter" "$why"

  # 10. The pre-push gate protects the remote's default branch, which it reads from origin/HEAD;
  #     without it, the gate falls back to main, whatever the remote's default is (agent-squad #72).
  why=""
  branch="$(known_default_branch)" \
    || why="origin/HEAD is not set, so the gate protects main; run the installer again, which records it (in an empty repository, once the default branch has a commit)"
  verdict "git knows the remote's default branch${branch:+ ($branch)}, the one the gate protects" "$why"

  # 13. The squad's mods (agent-squad #206): enabled for this project from the playbook, through the
  #     project's own marketplace in .agent-squad/, with nothing of another release left; or none at
  #     all where Claude Code is older than the mods need. A default the person turned off is no
  #     failure.
  why=""
  reason="$(mods_skip_reason)"
  if [ -n "$reason" ]; then
    item="the squad's mods are skipped, since $reason"
    why="$(jq -r "$mods_ours"' ours as $ours
      | [$ours[], (.enabledPlugins // {} | keys[] | select((split("@")[1] // "") | IN($ours[])))] | unique | join(", ")' \
      "$settings" 2>/dev/null)"
    [ -z "$why" ] || why=".claude/settings.local.json still names $why; install again, which removes it"
  else
    item="the squad's mods are enabled from the playbook"
    off="$(jq -r --arg name "$(mods_name)" '.enabledPlugins // {} | to_entries[]
      | select(.value == false and (.key | endswith("@" + $name))) | .key | split("@")[0]' "$settings" 2>/dev/null | join)"
    [ -z "$off" ] || item="$item ($off turned off)"
    if ! cmp -s <(mods_marketplace_json | jq -S .) <(jq -S . "$mods_marketplace" 2>/dev/null); then
      why=".agent-squad/.claude-plugin/marketplace.json is missing or not this release's; install again"
    elif ! actual="$(jq -S . "$settings" 2>/dev/null)" || ! expected="$(mods_settings true <"$settings" | jq -S .)"; then
      why="cannot read .claude/settings.local.json"
    elif [ "$actual" != "$expected" ]; then
      why="$(jq -rn --argjson want "$expected" --argjson have "$actual" '
        def pairs: [(.extraKnownMarketplaces // {} | to_entries[]), (.enabledPlugins // {} | to_entries[])];
        ($want | pairs) as $w | ($have | pairs) as $h
        | "missing: \([($w - $h)[] | .key] | join(", ") | if . == "" then "none" else . end); unexpected: \([($h - $w)[] | .key] | join(", ") | if . == "" then "none" else . end); install again"')"
    fi
  fi
  verdict "$item" "$why"

  # 14. The worktrees' copies of the project's instructions are left out of every session
  #     (agent-squad #416): the squad's entries of claudeMdExcludes are this release's.
  why=""
  if ! actual="$(jq -c --arg prefix "$excludes_prefix" "$excludes_ours"'
      .claudeMdExcludes // [] | if type == "array" then map(select(ours)) | sort else error("not a list") end' \
      "$settings" 2>/dev/null)"; then
    why="cannot read claudeMdExcludes in .claude/settings.local.json"
  elif [ "$actual" != "$(jq -c sort <<<"$instructions_excludes")" ]; then
    why="$(jq -rn --argjson want "$instructions_excludes" --argjson have "$actual" \
      '"missing: \(($want - $have) | join(", ") | if . == "" then "none" else . end); unexpected: \(($have - $want) | join(", ") | if . == "" then "none" else . end); install again"')"
  fi
  verdict "the worktrees' copies of the project's instructions are left out of every session" "$why"

  # 15. A push keeps its ssh connection while its checks run (agent-squad #438): core.sshCommand is
  #     the squad's keepalive, or one the project or the machine set, or GIT_SSH names the machine's
  #     own program.
  why=""
  [ -n "$(git -C "$project" config --get core.sshCommand 2>/dev/null)" ] || [ -n "${GIT_SSH:-}" ] \
    || why="core.sshCommand is not set, so a push whose checks take minutes can lose its connection; install again, which sets it"
  verdict "core.sshCommand keeps a push's ssh connection alive, or the project's own ssh is used" "$why"

  # 16. Dependabot's configuration is part of the project (agent-squad #617), under either name
  #     GitHub reads.
  why=""
  if ! dependabot="$(dependabot_config)"; then
    why="there is no .github/dependabot.yml; install again, which creates it from the squad's template"
  elif ! git -C "$project" ls-files --error-unmatch "$dependabot" >/dev/null 2>&1; then
    why="$dependabot is not tracked; commit it through a PR"
  fi
  verdict "Dependabot's configuration exists and is tracked" "$why"

  [ "$failed_items" -eq 0 ]
}

if [ "$mode" = check ]; then
  check_installation
  exit
fi

# 1. Playbook (D2 and D9 of agent-squad #23): the new tree is built beside the current one and
#    swapped in only once it is complete, so a failed download or extraction leaves the installed
#    playbook as it was.
mkdir -p "$squad" || die "cannot create $squad"
staging="$(mktemp -d "$squad/playbook.new.XXXXXX")" || die "cannot create a directory in $squad"
tarball="" release_dir=""
# shellcheck disable=SC2317,SC2329 # invoked by the trap below
cleanup() {
  rm -rf "$staging" "$own_rules_dir"
  [ -z "$tarball" ] || rm -f "$tarball"
  [ -z "$release_dir" ] || rm -rf "$release_dir"
}
trap cleanup EXIT

if [ -n "$source_dir" ]; then
  [ -d "$source_dir" ] || die "$source_dir is not a directory; the installed playbook is unchanged"
  cp -pR "$source_dir/." "$staging/" \
    || die "cannot copy $source_dir; the installed playbook is unchanged"
else
  # The tag's Release, when it has one (agent-squad #295): its package, so that GitHub counts the
  # download, checked before anything is extracted against the SHA-256 GitHub computes for it, the
  # asset's digest (agent-squad #330). Only the package is downloaded, so each install counts once.
  # A package with no digest, as an asset uploaded before GitHub kept one, is checked against its
  # .sha256 asset, which v50 and v51 carry. A tag with no Release, as every tag before v50 is, a
  # Release with no package, or a package that cannot be downloaded, takes the tag's tarball.
  tarball="$(mktemp "$squad/tarball.XXXXXX")" || die "cannot create a file in $squad"
  release_dir="$(mktemp -d "$squad/release.XXXXXX")" || die "cannot create a directory in $squad"
  asset="agent-squad-$tag.tar.gz"
  # The package's digest, "sha256:<hex>"; "none" when the asset has none; nothing without it.
  found="$(gh api "repos/$upstream/releases/tags/$tag" \
    --jq "[.assets[] | select(.name == \"$asset\") | .digest // \"none\"] | first // \"\"" 2>/dev/null)" || found=""
  patterns=()
  case "$found" in
    sha256:*) patterns=(--pattern "$asset") ;;
    none) patterns=(--pattern "$asset" --pattern "$asset.sha256") ;;
  esac
  if [ "${#patterns[@]}" -gt 0 ] \
      && gh release download "$tag" --repo "$upstream" "${patterns[@]}" --dir "$release_dir" >/dev/null 2>&1 \
      && [ -f "$release_dir/$asset" ]; then
    if [ "$found" = none ]; then
      sum="$(cut -d' ' -f1 "$release_dir/$asset.sha256" 2>/dev/null)"
      [ -n "$sum" ] || die "the Release of $tag has no digest for $asset, and no $asset.sha256 to check it against; the installed playbook is unchanged"
      against="its $asset.sha256"
    else
      sum="${found#sha256:}" against="GitHub's digest"
    fi
    [ "$(sha256_of "$release_dir/$asset")" = "$sum" ] \
      || die "$asset, from the Release of $tag, does not match its SHA-256; the installed playbook is unchanged"
    mv "$release_dir/$asset" "$tarball" || die "cannot move $asset into $squad"
    say download "$asset, from the Release of $tag, its SHA-256 checked against $against"
  else
    gh api "repos/$upstream/tarball/$tag" > "$tarball" \
      || die "cannot download $tag from $upstream; the installed playbook is unchanged"
    say download "the tarball of $tag, since no Release package of it could be downloaded"
  fi
  tar -xzf "$tarball" -C "$staging" --strip-components=1 \
    || die "cannot extract the tarball of $tag; the installed playbook is unchanged"
fi
# What the hooks, the pre-push gate and the By hand list rely on, squad-latest.sh's bound on gh among
# them. A tree from before the installer (v14 and older) has no scripts/squad-install.sh, and would
# install without working.
for required in SQUAD.md .githooks/pre-push scripts/squad-checks.sh scripts/squad-handoff.sh scripts/squad-latest.sh \
  scripts/squad-timeout.sh scripts/squad-install.sh templates/AGENTS.md commands/squad-save-state.md commands/squad-pause.md \
  commands/squad-autopilot.md commands/squad-resume.md commands/squad-update.md commands/squad-upgrade.md \
  commands/squad-pause-all.md commands/squad-autopilot-all.md commands/squad-resume-all.md \
  commands/squad-usage.md commands/squad-usage-all.md commands/squad-watch.md commands/squad-uninstall.md \
  commands/squad-timeline.md; do
  [ -f "$staging/$required" ] \
    || die "the tree of $tag has no $required, so this installer cannot install it (a tag older than this installer?); the installed playbook is unchanged"
done

previous="none"
[ -s "$log" ] && previous="$(awk 'END { print $NF }' "$log")"
# The GitHub templates that the project keeps as its own (section 5) and that this release changes,
# the playbook's copy compared before the new one replaces it: the By hand list names each, for the
# CTO to bring the change in by hand (agent-squad #512).
github_templates=(.github/ISSUE_TEMPLATE/task.md .github/PULL_REQUEST_TEMPLATE.md .github/dependabot.yml)
changed_templates=()
for template in "${github_templates[@]}"; do
  if own_copy "$template" >/dev/null && [ -f "$playbook/$template" ] && [ -f "$staging/$template" ] \
    && ! cmp -s "$playbook/$template" "$staging/$template"; then
    changed_templates+=("$template")
  fi
done
installed_manifest="$(manifest "$staging")"
if [ -d "$playbook" ] && [ "$installed_manifest" = "$(manifest "$playbook")" ]; then
  say playbook "$tag is already installed, unchanged"
else
  retired="$squad/playbook.old.$$"
  if [ -e "$playbook" ]; then
    mv "$playbook" "$retired" || die "cannot move the installed playbook aside; it is unchanged"
  fi
  if ! mv "$staging" "$playbook"; then
    [ ! -e "$retired" ] || mv "$retired" "$playbook"
    die "cannot move the new playbook in place; the installed one is unchanged"
  fi
  rm -rf "$retired"
  say playbook "installed $tag in .agent-squad/playbook/ (previously $previous)"
fi
# The checksums of what was installed, which --check compares the playbook against.
if [ "$(cat "$manifest_file" 2>/dev/null)" = "$installed_manifest" ]; then
  say manifest "the playbook's checksums are already recorded"
else
  printf '%s\n' "$installed_manifest" > "$manifest_file"
  say manifest "recorded the playbook's checksums in .agent-squad/playbook.manifest"
fi
printf '%s %s -> %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$previous" "$tag" >> "$log"
say log "appended '$previous -> $tag' to .agent-squad/install.log"

# 2. .gitignore: the squad's directory, Claude Code's local settings and the commands stay out of
#    git. A line is added unless the project's own .gitignore already ignores the path, whatever
#    this machine's own excludes say (own_rules, agent-squad #296). A rule in a
#    nested .gitignore outranks the root one, so when such a rule (a negation) decides, appending
#    cannot help: the step appends nothing, says so, and needs a decision. A .gitignore that is a
#    symbolic link gets nothing either: git 2.32 and later do not read one, and its target may be
#    outside the project, and shared (agent-squad #186). The commands take one rule, checked as its own literal
#    name: a .gitignore with only the line v24 added for /squad-save-state gets the rule once, and
#    keeps that line (agent-squad #101).
gitignore="$project/.gitignore"
# What the step added and what the project already ignored, said in one line after the loop; a line
# that needs a decision is said at once (agent-squad #262).
added=() kept=()
for path in "${ignored_paths[@]}"; do
  line="$path"
  [ "$path" = .agent-squad ] && line=".agent-squad/"
  if ignored_by_project "$path"; then
    kept+=("$line")
    continue
  fi
  if [ -L "$gitignore" ]; then
    say .gitignore "NOT IGNORED: $line, because .gitignore is a symbolic link, which git 2.32 and later do not read and the installer does not write through; replace it with a file of its own, then run again"
    needs_decision=1
    continue
  fi
  # The project's own rule that decides today, as source:line:pattern, if any.
  winner="$(own_rules -v "$path" | cut -f1)"
  case "${winner%%:*}" in
    */.gitignore)
      say .gitignore "NOT IGNORED: $line would lose to $winner, a nested .gitignore; decide with the CEO how to reconcile them"
      needs_decision=1
      continue
      ;;
  esac
  # The line goes on a line of its own, after a newline if the file does not end with one, in one
  # command: bash takes a redirection that fails on a { } group for a success.
  text="$line"
  if [ -s "$gitignore" ] && [ -n "$(tail -c 1 "$gitignore")" ]; then text=$'\n'"$line"; fi
  if ! printf '%s\n' "$text" 2>/dev/null >> "$gitignore"; then
    say .gitignore "NOT IGNORED: $line, because .gitignore cannot be written; fix it and run again"
    needs_decision=1
    continue
  fi
  added+=("$line")
  if ! ignored_by_project "$path"; then
    say .gitignore "NOT IGNORED: $line was added, and still git does not ignore it; decide with the CEO"
    needs_decision=1
  fi
done
if [ "${#added[@]}" -gt 0 ] && [ "${#kept[@]}" -gt 0 ]; then
  say .gitignore "added $(listed "${added[@]}"); already ignored: $(listed "${kept[@]}")"
elif [ "${#added[@]}" -gt 0 ]; then
  say .gitignore "added $(listed "${added[@]}")"
elif [ "${#kept[@]}" -gt 0 ]; then
  say .gitignore "already ignored: $(listed "${kept[@]}")"
fi

# 3. Session hooks (D5 and D10 of agent-squad #23, #164), merged into .claude/settings.local.json:
#    every other key and hook is kept, and only the squad's entries are replaced. Their wrapper is
#    written into .agent-squad/ first (agent-squad #269).
if [ ! -f "$squad/squad-hook" ]; then
  wrapper="wrote"
elif [ "$(cat "$squad/squad-hook")" != "$hook_wrapper" ] || [ ! -x "$squad/squad-hook" ]; then
  wrapper="rewrote"
else
  wrapper=""
fi
# A path there that is not a file, such as a directory, is left as it is and fails the step: mv
# would move the new wrapper into it and report success, and every hook would then fail
# (agent-squad #356).
wrapper_why=""
if [ -n "$wrapper" ] && [ -e "$squad/squad-hook" ] && [ ! -f "$squad/squad-hook" ]; then
  wrapper="failed" wrapper_why=", which is not a file: remove it, then run again"
elif [ -n "$wrapper" ]; then
  { printf '%s\n' "$hook_wrapper" > "$squad/squad-hook.$$" && chmod +x "$squad/squad-hook.$$" \
    && mv "$squad/squad-hook.$$" "$squad/squad-hook"; } 2>/dev/null || { rm -f "$squad/squad-hook.$$"; wrapper="failed"; }
fi
# `one_object` passes when its input is exactly one JSON object: jq alone accepts an empty input,
# and several values, without a word.
one_object() { jq -e -s 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1; }
current="{}"
[ -f "$settings" ] && current="$(cat "$settings")"
# A blank file holds no settings yet.
[ -n "${current//[[:space:]]/}" ] || current="{}"
# shellcheck disable=SC2016 # $save, $restore, $startup, $resume and $turn are jq variables
if printf '%s' "$current" | one_object \
  && merged="$(printf '%s' "$current" | jq --arg save "$save_command" --arg restore "$restore_command" \
  --arg startup "$startup_command" --arg resume "$resume_command" --arg turn "$turn_command" "$hook_ours"'
  def entry($matcher; $command): {matcher: $matcher, hooks: [{type: "command", command: $command}]};
  .hooks = (.hooks // {})
  | .hooks |= with_entries(.value |= map(
      if any(.hooks[]?; ours) then (.hooks |= map(select(ours | not))) | select(.hooks | length > 0)
      else . end))
  | .hooks.PreCompact = (.hooks.PreCompact // []) + [entry("manual"; $save), entry("auto"; $save)]
  | .hooks.SessionStart = (.hooks.SessionStart // [])
      + [entry("compact"; $restore), entry("startup"; $startup), entry("clear"; $startup), entry("resume"; $resume)]
  | .hooks.Stop = (.hooks.Stop // []) + [entry(""; $turn)]')" \
  && printf '%s' "$merged" | one_object; then
  if [ "$wrapper" = failed ]; then
    say hooks "NOT INSTALLED: cannot write the hooks' wrapper .agent-squad/squad-hook$wrapper_why; the hooks were left as they are"
    needs_decision=1
  elif [ -f "$settings" ] && [ "$merged" = "$current" ]; then
    say hooks "the squad's hooks are already in .claude/settings.local.json${wrapper:+; $wrapper their wrapper .agent-squad/squad-hook}"
  else
    mkdir -p "$project/.claude" && printf '%s\n' "$merged" > "$settings"
    say hooks "wrote the squad's hooks into .claude/settings.local.json, other settings kept${wrapper:+, and $wrapper their wrapper .agent-squad/squad-hook}"
  fi
else
  say hooks "NOT INSTALLED: .claude/settings.local.json is not one JSON object with a valid \"hooks\"; it is left as it is: fix it and run again"
  needs_decision=1
fi

# 3b. The squad's commands (agent-squad #100, #101), which the installer owns as it owns the hooks:
#     each written into .claude/commands/ from the playbook on every install, and git-ignored. A
#     file the project tracks at one of their paths is the project's: it is left as it is, and the
#     step needs a decision (agent-squad #104). A squad command that the playbook no longer has, as
#     after a rename (agent-squad #188), is removed, unless the project tracks it.
for file in "$project"/.claude/commands/squad-*.md; do
  name="$(basename "$file")"
  [ -f "$file" ] || continue
  [ ! -f "$playbook/commands/$name" ] || continue
  if tracked_by_project ".claude/commands/$name"; then
    say command "/${name%.md} is the project's own file, tracked by git, and not the squad's: left as it is"
  elif rm -f "$file"; then
    say command "removed /${name%.md}, which this release does not have"
  fi
done
# The commands written, rewritten and already in place, said in one line after the loop; a command
# that needs a decision is said at once (agent-squad #262).
wrote=() rewrote=() same=0 held=0
while IFS= read -r name; do
  path=".claude/commands/$name"
  if tracked_by_project "$path"; then
    say command "NOT INSTALLED: $path is the project's own file, tracked by git; it is left as it is: if it is a command of the project's own, rename it; if it is the squad's command committed by mistake, untrack it with git rm --cached; then run again"
    needs_decision=1
    held=$((held + 1))
  elif cmp -s "$playbook/commands/$name" "$project/$path"; then
    same=$((same + 1))
  else
    existed=false
    [ ! -e "$project/$path" ] || existed=true
    if mkdir -p "$project/.claude/commands" && cp "$playbook/commands/$name" "$project/$path"; then
      if $existed; then rewrote+=("/${name%.md}"); else wrote+=("/${name%.md}"); fi
    else
      say command "NOT INSTALLED: cannot write $path; fix it and run again"
      needs_decision=1
      held=$((held + 1))
    fi
  fi
done < <(squad_commands)
total=$((${#wrote[@]} + ${#rewrote[@]} + same))
# "The 12 squad commands", or "the other 11" when a NOT line has just named one (agent-squad #267).
counted="the $total squad commands"
[ "$held" -eq 0 ] || counted="the other $total squad commands"
[ "$total" -ne 1 ] || counted="${counted% commands} command"
if [ "$total" -gt 0 ] && [ "${#wrote[@]}" -eq "$total" ]; then
  say command "wrote $counted into .claude/commands/"
elif [ "$total" -gt 0 ] && [ "$same" -eq "$total" ]; then
  say command "$counted $([ "$total" -eq 1 ] && echo is || echo are) already in .claude/commands/"
elif [ "$total" -gt 0 ]; then
  summary=""
  [ "${#wrote[@]}" -eq 0 ] || summary="wrote $(listed "${wrote[@]}")"
  [ "${#rewrote[@]}" -eq 0 ] || summary="${summary:+$summary, }rewrote $(listed "${rewrote[@]}")"
  summary="$summary into .claude/commands/"
  if [ "$same" -eq 1 ]; then
    summary="$summary; the other one was already there"
  elif [ "$same" -gt 1 ]; then
    summary="$summary; the other $same were already there"
  fi
  say command "$summary"
fi

# 3c. The squad's mods (agent-squad #206), enabled for this project alone: the project's own
#     marketplace in .agent-squad/, and its entries in .claude/settings.local.json, where every
#     entry of an earlier squad release goes. Where Claude Code is older than the mods need, none is
#     enabled, the install says why, and it succeeds.
reason="$(mods_skip_reason)"
current="{}"
[ -f "$settings" ] && current="$(cat "$settings")"
[ -n "${current//[[:space:]]/}" ] || current="{}"
if [ -z "$reason" ]; then enable=true; else enable=false; fi
if ! printf '%s' "$current" | one_object \
  || ! merged="$(printf '%s' "$current" | mods_settings "$enable")" || ! printf '%s' "$merged" | one_object; then
  say mods "NOT ENABLED: .claude/settings.local.json is not one JSON object; it is left as it is: fix it and run again"
  needs_decision=1
else
  if $enable; then
    if ! { mkdir -p "$(dirname "$mods_marketplace")" && mods_marketplace_json > "$mods_marketplace.$$" \
        && mv "$mods_marketplace.$$" "$mods_marketplace"; }; then
      rm -f "$mods_marketplace.$$"
      say mods "NOT ENABLED: cannot write $mods_marketplace; fix it and run again"
      needs_decision=1
      merged="$(printf '%s' "$current" | mods_settings false)"
    fi
  else
    rm -f "$mods_marketplace"
  fi
  if [ "$merged" != "$current" ]; then
    printf '%s\n' "$merged" > "$settings"
  fi
  # What is on now, from the settings as written.
  on="$(jq -r --arg name "$(mods_name)" '.enabledPlugins // {} | to_entries[] | select(.value and (.key | endswith("@" + $name))) | .key | split("@")[0]' <<<"$merged" | join)"
  off="$(jq -r --arg name "$(mods_name)" '.enabledPlugins // {} | to_entries[] | select((.value | not) and (.key | endswith("@" + $name))) | .key | split("@")[0]' <<<"$merged" | join)"
  if ! $enable; then
    say mods "SKIPPED: $reason; no mod of the squad is enabled"
  elif [ -n "$on" ] || [ -n "$off" ]; then
    say mods "enabled for this project: ${on:-none}${off:+; turned off, as you left them: $off} (marketplace $(mods_name), in .agent-squad/; claude plugin disable <plugin>@$(mods_name) --scope local turns one off${off:+, and claude plugin enable <plugin>@$(mods_name) --scope local turns one back on})"
  fi
fi

# 3d. The worktrees' copies of the project's instructions (agent-squad #416), left out of every
#     session by claudeMdExcludes in .claude/settings.local.json: the squad's entries are replaced
#     by this release's, after the project's own, which are kept.
current="{}"
[ -f "$settings" ] && current="$(cat "$settings")"
[ -n "${current//[[:space:]]/}" ] || current="{}"
# shellcheck disable=SC2016 # $prefix and $excludes are jq variables
if printf '%s' "$current" | one_object \
  && merged="$(printf '%s' "$current" | jq --arg prefix "$excludes_prefix" --argjson excludes "$instructions_excludes" \
    "$excludes_ours"'.claudeMdExcludes = ((.claudeMdExcludes // [])
      | if type == "array" then map(select(ours | not)) + $excludes else error("not a list") end)')" \
  && printf '%s' "$merged" | one_object; then
  if [ -f "$settings" ] && [ "$merged" = "$current" ]; then
    say excludes "the worktrees' copies of the project's instructions are already left out, in .claude/settings.local.json"
  else
    mkdir -p "$project/.claude" && printf '%s\n' "$merged" > "$settings"
    say excludes "wrote claudeMdExcludes into .claude/settings.local.json, other settings kept: every session leaves out the worktrees' copies of the project's instructions"
  fi
else
  say excludes "NOT INSTALLED: .claude/settings.local.json is not one JSON object whose claudeMdExcludes is a list; it is left as it is: fix it and run again"
  needs_decision=1
fi

# 4. Pre-push shim (D8 of agent-squad #23) in the common git directory, so that every worktree runs
#    it. A project's own pre-push is kept as pre-push.local and run first; other hooks are left
#    alone.
hooks_paths="$(hooks_path_settings | join)"
if [ -n "$hooks_paths" ]; then
  say pre-push "NOT INSTALLED: core.hooksPath is set ($hooks_paths), so git never runs $hooks_dir there; decide with the CEO whether to unset it"
  needs_decision=1
elif [ -e "$hooks_dir/pre-push" ] && grep -q "$shim_marker" "$hooks_dir/pre-push" 2>/dev/null; then
  if [ "$(cat "$hooks_dir/pre-push")" = "$shim" ]; then
    say pre-push "the shim is already in place"
  else
    printf '%s\n' "$shim" > "$hooks_dir/pre-push" && chmod +x "$hooks_dir/pre-push"
    say pre-push "rewrote the shim"
  fi
elif [ -e "$hooks_dir/pre-push" ] || [ -L "$hooks_dir/pre-push" ]; then
  if [ -e "$hooks_dir/pre-push.local" ] || [ -L "$hooks_dir/pre-push.local" ]; then
    say pre-push "NOT INSTALLED: pre-push and pre-push.local both exist in $hooks_dir and neither is the shim; decide which one the shim runs"
    needs_decision=1
  else
    mv "$hooks_dir/pre-push" "$hooks_dir/pre-push.local"
    printf '%s\n' "$shim" > "$hooks_dir/pre-push" && chmod +x "$hooks_dir/pre-push"
    say pre-push "kept the project's pre-push as pre-push.local, run first; wrote the shim"
  fi
else
  mkdir -p "$hooks_dir"
  printf '%s\n' "$shim" > "$hooks_dir/pre-push" && chmod +x "$hooks_dir/pre-push"
  say pre-push "wrote the shim"
fi

# 4b. The keepalive on a push's ssh connection (agent-squad #438), in the project's .git/config,
#     unless core.sshCommand is set already, by the project or by the machine.
ssh_command="$(git -C "$project" config --get core.sshCommand 2>/dev/null)"
if [ "$ssh_command" = "$ssh_keepalive" ]; then
  say ssh "core.sshCommand already keeps a push's ssh connection alive"
elif [ -n "$ssh_command" ]; then
  say ssh "core.sshCommand is the project's or this machine's own ($ssh_command), so it is left as it is"
elif [ -n "${GIT_SSH:-}" ]; then
  say ssh "GIT_SSH names this machine's own program ($GIT_SSH), which core.sshCommand would override, so none is set"
elif git -C "$project" config --local core.sshCommand "$ssh_keepalive" 2>/dev/null; then
  say ssh "set core.sshCommand to '$ssh_keepalive' in .git/config, so that a push keeps its connection while its checks run"
else
  say ssh "NOT INSTALLED: cannot write core.sshCommand in .git/config; fix it and run again"
  needs_decision=1
fi

# 5. GitHub templates, created from the playbook only when the project has none; the project owns
#    them afterwards.
#    What was created and what was kept are said in one line (agent-squad #262).
created=() kept=() dependabot_created=0
for template in "${github_templates[@]}"; do
  if own="$(own_copy "$template")"; then
    kept+=("$own")
  elif [ ! -f "$playbook/$template" ]; then
    say templates "$template is not in the playbook, skipped"
  else
    mkdir -p "$(dirname "$project/$template")" && cp "$playbook/$template" "$project/$template"
    created+=("$template")
    [ "$template" != .github/dependabot.yml ] || dependabot_created=1
  fi
done
if [ "${#created[@]}" -gt 0 ] && [ "${#kept[@]}" -gt 0 ]; then
  say templates "created $(listed "${created[@]}"); kept $(listed "${kept[@]}"), already there"
elif [ "${#created[@]}" -gt 0 ]; then
  say templates "created $(listed "${created[@]}")"
elif [ "${#kept[@]}" -gt 0 ]; then
  say templates "kept $(listed "${kept[@]}"), already there"
fi

# 6. The remote's default branch, which the pre-push gate protects and the worktrees start from
#    (agent-squad #72). When git does not know it, the remote is asked once, which records it for
#    the gate too; when the remote cannot tell, nothing is assumed: the gate would protect main,
#    whatever the remote says.
if base="$(known_default_branch)"; then
  say branch "the remote's default branch is $base (origin/HEAD), the one the gate protects"
elif bounded git -C "$project" remote set-head origin --auto >/dev/null 2>&1 && base="$(known_default_branch)"; then
  say branch "recorded origin/HEAD -> origin/$base, as the remote answered: the gate protects $base"
elif refs="$(bounded git -C "$project" ls-remote origin 2>/dev/null)" && [ -z "$refs" ]; then
  # The remote answers, but has no branch yet: a new project before its bootstrap commit.
  base=""
  say branch "NOT YET: the remote has no branch yet, so the gate protects main; run the installer again once the default branch has a commit"
  needs_decision=1
else
  # The remote's silence, when the last question got no answer in time, is named as such.
  asked=$?
  unasked="could not be asked"
  [ "$asked" -ne 124 ] || unasked="did not answer within $net_seconds s"
  base=""
  say branch "NOT KNOWN: origin/HEAD is not set and the remote $unasked, so the gate protects main; set it with git remote set-head origin --auto and run again"
  needs_decision=1
fi

# 7. The DEV and QA worktrees (D3 of agent-squad #23), detached at the default branch as it is
#    locally: no fetch.
#    Those created and those kept are said in one line (agent-squad #262).
created=() kept=()
for agent in dev qa; do
  worktree="$squad/worktrees/$agent"
  if [ -e "$worktree" ]; then
    kept+=("$agent")
  elif [ -z "$base" ]; then
    say worktrees "NOT CREATED: .agent-squad/worktrees/$agent, because the remote's default branch is not known yet"
    needs_decision=1
  elif ! git -C "$project" rev-parse -q --verify "origin/$base^{commit}" >/dev/null; then
    say worktrees "NOT CREATED: .agent-squad/worktrees/$agent, because origin/$base does not exist yet; run again once it does"
    needs_decision=1
  elif error="$(git -C "$project" worktree add -q --detach "$worktree" "origin/$base" 2>&1)"; then
    created+=("$agent")
  else
    say worktrees "NOT CREATED: .agent-squad/worktrees/$agent: $error"
    needs_decision=1
  fi
done
[ "${#created[@]}" -eq 0 ] \
  || say worktrees "created $(listed "${created[@]}") in .agent-squad/worktrees/, detached at origin/$base"
[ "${#kept[@]}" -eq 0 ] || say worktrees "kept $(listed "${kept[@]}") in .agent-squad/worktrees/, already there"

# 8. What only the CTO can do: the project's own tracked files. The run ends one of two ways,
#    chosen by whether the squad is set up, that is whether AGENTS.md imports the charter, not by
#    whether this is the first install (agent-squad #271). Until it is set up, a run prints no By
#    hand list and ends with the next steps (section 9), whether it is the first, a second or an
#    upgrade: the CTO finds what is left with --check while following BOOTSTRAP.md
#    (agent-squad #267). Once it is set up, a run prints the list, for the CTO who upgrades with
#    /squad-upgrade or runs the installer again, and no next steps.
set_up=0
imports_charter "$project/AGENTS.md" && set_up=1
if [ "$set_up" -eq 1 ]; then
  echo
  echo "By hand, for the CTO, who does it while following BOOTSTRAP.md or /squad-upgrade:"
  items=0
  item() {
    items=$((items + 1))
    printf '  %d. %s\n' "$items" "$1"
  }
  loads_agents_md \
    || item "Make CLAUDE.md a symlink to AGENTS.md (ln -s AGENTS.md CLAUDE.md), once its content is in AGENTS.md; where git writes no symlinks, as on Windows without Developer Mode, make it a file that imports @AGENTS.md on a line of its own instead"
  if ! lists_a_command "$project/.agent-squad-checks"; then
    item "Write .agent-squad-checks: the commands the project's CI runs, one per line; until it lists one the gate refuses every push"
  fi
  # Dependabot, which this run turned on in the project's files: GitHub's side and the project's
  # ecosystems are the CTO's (agent-squad #617).
  if [ "$dependabot_created" -eq 1 ]; then
    item "Add the project's ecosystems to .github/dependabot.yml, which the installer created with github-actions alone, and turn on Dependabot's alerts and security updates on GitHub, as BOOTSTRAP.md row 9c says"
  fi
  # Each template the project keeps that this release changes, with a command that shows the change,
  # from the main checkout: the run that installs the release names it (agent-squad #512).
  for template in ${changed_templates[@]+"${changed_templates[@]}"}; do
    item "Bring $tag's change to the playbook's $template into the project's own, which the installer keeps: diff -u <(gh api -H 'Accept: application/vnd.github.raw' 'repos/$upstream/contents/$template?ref=$previous') .agent-squad/playbook/$template shows it"
  done
  # The squad's files that belong in git, as git sees them now: whichever run wrote them, they are
  # left to commit until a PR takes them.
  uncommitted="$(git -C "$project" status --porcelain --untracked-files=all -- .gitignore \
    "${github_templates[@]}" .github/dependabot.yaml | cut -c4- | LC_ALL=C sort \
    | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')"
  if [ -n "$uncommitted" ]; then
    item "Commit these files, which the squad writes and git shows as not committed, through a PR: $uncommitted"
  fi
  [ "$items" -gt 0 ] || echo "  nothing"
fi

# 9. A run before the squad is set up ends with what comes next, in the README's own words (Quick
#    start, steps 2 and 3), with the project's name in the sessions' names (agent-squad #262,
#    #271). The name is the main checkout's folder, quoted for the shell as a pasted line is read:
#    in double quotes, as the README writes them, or in single quotes when it holds a `!`, which an
#    interactive bash or zsh expands even inside double quotes (agent-squad #267). A run once the
#    squad is set up has none of it.
# `session_word <role>` prints the quoted argument of `claude -n` for that role.
session_word() {
  local word
  word="$1:$(basename "$main_checkout")"
  if [[ "$word" == *'!'* ]]; then
    printf "'%s'" "$(printf '%s' "$word" | sed "s/'/'\\\\''/g")"
  else
    word="${word//\\/\\\\}" word="${word//\"/\\\"}" word="${word//\$/\\\$}" word="${word//\`/\\\`}"
    printf '"%s"' "$word"
  fi
}
if [ "$set_up" -eq 0 ]; then
  echo
  echo "Next steps:"
  echo "- Start three Claude Code sessions in your project's folder, each in its own terminal:"
  for role in CTO DEV QA; do
    printf '    claude -n %s\n' "$(session_word "$role")"
  done
  echo "  If you like, give each session its colour on the squad board: /color yellow in the CTO's,"
  echo "  /color blue in DEV's and /color green in QA's."
  echo "- Tell the CTO: \"Follow .agent-squad/playbook/BOOTSTRAP.md.\""
fi

if [ "$needs_decision" -ne 0 ]; then
  echo "squad-install: the steps marked NOT were not done; resolve them and run the installer again" >&2
fi
exit "$needs_decision"
