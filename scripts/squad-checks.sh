#!/usr/bin/env bash
# The checks of SQUAD.md §4.2, which the pre-push gate runs: run every check listed in
# .agent-squad-checks, at the root of the checkout, as a command of its own, print one status line
# per check, and exit non-zero when any of them failed. The checks run one after another, or side
# by side when the list has the line `# squad-checks: side by side` (agent-squad #459).
# A check may declare the paths that do not affect it, at the end of its line, with the name and the
# patterns of GitHub Actions' paths-ignore (agent-squad #642): `<command>  # paths-ignore: **/*.md
# docs/** !docs/DESIGN.md`. Given the files a push changes, in the file SQUAD_CHECKS_CHANGED names,
# NUL-separated, as the pre-push gate gives them, a check whose patterns match every one of those
# files is skipped, and said to be. The patterns follow GitHub's filter pattern cheat sheet: each
# matches the whole path from the repository's root; * matches any characters but /, ** any at
# all, and **/ none too, so that **/README.md matches README.md; ? and + repeat the character
# before, zero or one time and one or more; [] is one character of a set. They are read in order,
# and the last that matches a path decides: a pattern that starts with ! takes it back. A pattern
# holds no space. Without that file, or with no file in it, every check runs, as a run by hand does.
# Usage: <playbook>/scripts/squad-checks.sh, from anywhere inside the repository. <playbook> is the
#        main checkout's .agent-squad/playbook (SQUAD.md §2.4); in the agent-squad repository
#        itself, the script is scripts/squad-checks.sh.
# Exit: 0 all passed, 1 at least one failed, 2 the list is missing or empty.
set -u

root="$(git rev-parse --show-toplevel)" || exit 2
cd "$root" || exit 2
list=".agent-squad-checks"

# A hook runs with git's own variables set (GIT_DIR and others). A check that uses git, such as a
# test that builds a repository in a temporary directory, would otherwise act on this repository:
# commit into it, or even reinitialise its configuration. The checks start without them.
# shellcheck disable=SC2046 # the names are split on purpose, one variable each
unset $(git rev-parse --local-env-vars)

# The project's own checks, one shell command per line. Blank lines and comments are skipped,
# indented ones included: run as commands, they would pass as checks that check nothing. A list
# saved with CRLF line endings has its carriage returns dropped: kept, they would end every command.
# The comment that opts in to running them side by side is that line alone, blanks around it aside,
# so that a release that does not know it reads it as the comment it is.
commands=()
side_by_side=no
if [ -f "$list" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    trimmed="${line#"${line%%[![:space:]]*}"}"
    [ "${trimmed%"${trimmed##*[![:space:]]}"}" = "# squad-checks: side by side" ] && side_by_side=yes
    case "$trimmed" in ''|'#'*) continue ;; esac
    commands+=("$line")
  done < "$list"
fi
if [ "${#commands[@]}" -eq 0 ]; then
  echo "checks: $list is missing or lists no command; list the project's checks there, one per line" >&2
  exit 2
fi

# The checks that the push's files leave out (agent-squad #642). A declaration is a comment to bash,
# so a release that does not know it runs the check. The files come from the gate; none, or no
# file to read them from, leaves every check to run.
changed=()
if [ -n "${SQUAD_CHECKS_CHANGED:-}" ] && [ -f "$SQUAD_CHECKS_CHANGED" ]; then
  while IFS= read -r -d '' path || [ -n "$path" ]; do changed+=("$path"); done < "$SQUAD_CHECKS_CHANGED"
fi
declared='[[:space:]]# paths-ignore:[[:space:]]+(.*)$'
# `regex <pattern>` sets $regex to the extended regular expression of a GitHub path pattern,
# anchored at both ends: ** before a / is any directories, or none, and elsewhere any characters;
# * is any characters but /; ?, + and [] keep their meaning; every other character is itself, the
# others that a regular expression reads escaped.
regex() {
  local pattern="$1" i=0 c
  regex=''
  while [ "$i" -lt "${#pattern}" ]; do
    c="${pattern:$i:1}"
    if [ "${pattern:$i:3}" = '**/' ] && { [ "$i" -eq 0 ] || [ "${pattern:$((i - 1)):1}" = / ]; }; then
      regex+='(.*/)?' i=$((i + 3))
      continue
    elif [ "${pattern:$i:2}" = '**' ]; then
      regex+='.*' i=$((i + 2))
      continue
    fi
    case "$c" in
      '*') regex+='[^/]*' ;;
      . | '^' | '$' | '(' | ')' | '{' | '}' | '|' | "\\") regex+="\\$c" ;;
      *) regex+="$c" ;;
    esac
    i=$((i + 1))
  done
  regex="^$regex\$"
}
# `unaffected <patterns>` passes when the patterns match every file of the push, and there is one:
# read in order, the last pattern that matches a file decides, a ! one against it.
unaffected() {
  local path pattern held patterns=()
  [ "${#changed[@]}" -gt 0 ] || return 1
  read -ra patterns <<<"$1"
  [ "${#patterns[@]}" -gt 0 ] || return 1
  for path in "${changed[@]}"; do
    held=no
    for pattern in "${patterns[@]}"; do
      regex "${pattern#!}"
      [[ "$path" =~ $regex ]] || continue
      case "$pattern" in '!'*) held=no ;; *) held=yes ;; esac
    done
    [ "$held" = yes ] || return 1
  done
}
skipped=()
if [ "${#changed[@]}" -gt 0 ]; then
  run=()
  for line in "${commands[@]}"; do
    if [[ "$line" =~ $declared ]] && unaffected "${BASH_REMATCH[1]}"; then skipped+=("$line"); else run+=("$line"); fi
  done
  commands=(${run[@]+"${run[@]}"})
  for line in ${skipped[@]+"${skipped[@]}"}; do
    echo "checks: skipped: $line (its paths-ignore matches every file the push changes)" >&2
  done
fi

# The machine does not idle-sleep while the checks run, which can take longer than its idle delay:
# a sleep during a push's checks closes its connection to the remote (agent-squad #458). caffeinate
# holds that for as long as this script runs, and lets go once it ends, however it ends. Where there
# is no caffeinate, as off macOS, the attempt fails without a word and the checks run all the same.
caffeinate -i -w "$$" </dev/null >/dev/null 2>&1 &

# Each check runs on its own, so that one failing never hides behind another or behind a pipe, and
# as a job: job control gives it a process group of its own, which a stop reaches whole, and keeps
# SIGINT as a terminal leaves it, which a command started in the background without it ignores, and
# so would every test of an interruption that the check runs. $pids holds the checks started, and
# $work what the run keeps while it runs: the output of each check side by side, and a mark for
# each check that the terminal stopped.
# A TMPDIR that names no directory falls back to /tmp: one after another, the checks needed none
# before this (QA's finding on PR #497).
work="$(mktemp -d "${TMPDIR:-/tmp}/squad-checks.XXXXXX" 2>/dev/null || mktemp -d /tmp/squad-checks.XXXXXX)" || exit 2
trap 'rm -rf "$work"' EXIT
pids=()
# `stop [<pid>...]` ends those checks, or the checks started when none is named, with every process
# each started, as pgrep finds them under it or in its process group, and, when none is named, what
# `seen` finds still there of what the watch saw under them: SIGTERM, with SIGCONT for one that is
# stopped, so that it takes the SIGTERM, then SIGKILL to those still running two seconds later.
# kill passes while any of them is there to signal. The last job started counts too, should a
# signal come before its PID is in $pids.
# shellcheck disable=SC2317,SC2329 # run by the traps and the watch below
family() {
  local child
  for child in $(pgrep -P "$1"); do family "$child"; done
  echo "$1"
}
# `seen` prints those of the processes the watch saw the checks start that still run, by the same
# PID and start time, which a process given an ended one's PID does not have; it reads every
# process, as a list of those seen can outgrow what one argument takes. One that left its check's
# process group, and whose check then ended, as a job under a check's own job control does, has no
# parent nor group left that leads to it (agent-squad #506).
# shellcheck disable=SC2317,SC2329 # the same
seen() {
  [ -s "$work/seen" ] || return 0
  ps -A -o pid=,lstart= 2>/dev/null \
    | awk 'NR == FNR { seen[$0]; next } { $1 = $1 } $0 in seen { print $1 }' "$work/seen" -
}
# shellcheck disable=SC2317,SC2329 # the same
stop() {
  local stopping pid tenths=20 running=("$@") extra=()
  [ "$#" -gt 0 ] || { running=("${pids[@]}" "$!"); read -r -a extra <<<"$(seen | paste -sd ' ' -)"; }
  stopping="$(for pid in "${running[@]}" ${extra[@]+"${extra[@]}"}; do family "$pid"; done)"
  # shellcheck disable=SC2086 # the PIDs are split on purpose, one argument each
  kill -TERM -- $stopping "${running[@]/#/-}" 2>/dev/null
  # shellcheck disable=SC2086 # the same
  kill -CONT -- $stopping "${running[@]/#/-}" 2>/dev/null
  # shellcheck disable=SC2086 # the same
  while [ "$tenths" -gt 0 ] && kill -0 -- $stopping "${running[@]/#/-}" 2>/dev/null; do
    sleep 0.1
    tenths=$((tenths - 1))
  done
  # shellcheck disable=SC2086 # the same
  kill -KILL -- $stopping "${running[@]/#/-}" 2>/dev/null
}
# Interrupted, hung up, as a closed terminal does, or terminated, the run stops its checks first: in
# groups of their own, the checks get none of these signals themselves (QA's finding on PR #472).
# The script waits for its checks as jobs, so a signal reaches these traps at once, whatever a check
# does with it: waiting for a check in the foreground, bash would take a SIGINT that the check ends
# normally on as handled, and go on to the next check (agent-squad #494). SIGKILL, which no trap
# catches, leaves them running.
trap 'stop; exit 130' INT
trap 'stop; exit 129' HUP
trap 'stop; exit 143' TERM
# A check apart from the terminal's process group that reads the terminal, as a pager does, or
# writes to one set with `stty tostop`, is stopped by it until it is continued, which would hold
# the run for good (QA's finding on PR #497). `watch <pid>...`, in the background, looks at those
# checks twice a second with ps, stops any that is stopped, `T`, and leaves $work/<pid>.terminal
# for it; it ends once none of them runs, or the run itself has ended. It acts only on a process
# whose parent is this run: once a check has ended, its PID can name another process (QA's finding
# on PR #497). It also adds to $work/seen every process under those checks, at any depth, with its
# start time, for the stop to end it should it outlive its check (agent-squad #506): one that
# starts and loses its parent within the same half second is not seen.
# shellcheck disable=SC2317,SC2329 # run in the background below
watch() {
  local pid parent state
  while kill -0 "$@" 2>/dev/null && kill -0 "$$" 2>/dev/null; do
    while read -r pid parent state; do
      [ "$parent" = "$$" ] || continue
      case "$state" in T*) : >"$work/$pid.terminal"; stop "$pid" ;; esac
    done <<<"$(ps -o pid=,ppid=,stat= -p "$(IFS=,; echo "$*")" 2>/dev/null)"
    ps -A -o pid=,ppid=,lstart= 2>/dev/null | awk -v roots="$*" -v seen="$work/seen" '
      BEGIN { while ((getline line < seen) > 0) known[line]; n = split(roots, r, " ") }
      { pid = $1; parent[pid] = $2; $1 = ""; $2 = ""; sub(/^ +/, ""); start[pid] = $0; kids[parent[pid]] = kids[parent[pid]] " " pid }
      END { for (i = 1; i <= n; i++) queue[++q] = r[i]
            for (h = 1; h <= q; h++) { m = split(kids[queue[h]], c, " ")
              for (j = 1; j <= m; j++) { queue[++q] = c[j]; line = c[j] " " start[c[j]]
                if (!(line in known)) { print line >> seen; known[line] } } } }'
    sleep 0.5 || return
  done
}
# Once a check has ended, bash drops its status as soon as a new child of this shell gets its PID
# back, as PIDs wrap around on a loaded machine, and `wait` then says that it is not its child, exit
# 127 (agent-squad #553); a PID that another process's child gets leaves it alone. So between a
# check's start and its wait, this shell forks only what starts with it, an instant later, too soon
# for the PIDs to wrap around: the checks after it, side by side, and the watch. Everything else in
# between is builtins, these two functions included.
# `kept <i> <pid> <status>` sets check <i>'s code: its status, or `terminal` when the watch stopped it.
kept() { if [ -e "$work/$2.terminal" ]; then codes[$1]=terminal; else codes[$1]="$3"; fi; }
# `copied <file>` writes the file's bytes as they are, NULs and a last line with no newline included:
# `read -d ''` reads up to each NUL, which the C locale leaves every other byte to.
copied() {
  local LC_ALL=C chunk=''
  while IFS= read -r -d '' chunk; do printf '%s\0' "$chunk"; done < "$1"
  printf '%s' "$chunk"
}
# `watching <pid>...` starts the watch on those checks, its PID in $watcher, out of bash's table of
# jobs: ended with a signal once they have ended, it is then not reported, as bash on Linux reports
# a job killed so ("Terminated").
watching() {
  watch "$@" </dev/null >/dev/null 2>&1 &
  watcher=$!
  disown "$watcher"
}

codes=()
if [ "${#commands[@]}" -eq 0 ]; then
  : # every check was skipped
elif [ "$side_by_side" = no ]; then
  # One after another, each check's output goes straight to the terminal.
  for i in "${!commands[@]}"; do
    echo "checks: running: ${commands[$i]}" >&2
    set -m
    bash -c "${commands[$i]}" </dev/null &
    pids=("$!")
    set +m
    watching "${pids[0]}"
    wait "${pids[0]}"
    kept "$i" "${pids[0]}" "$?"
    kill "$watcher" 2>/dev/null
  done
else
  # Side by side, each check writes to a file of its own, shown once it has ended if it failed:
  # interleaved, the output of several checks would not read.
  set -m
  for i in "${!commands[@]}"; do
    echo "checks: running: ${commands[$i]}" >&2
    bash -c "${commands[$i]}" </dev/null >"$work/$i" 2>&1 &
    pids+=("$!")
  done
  set +m
  watching "${pids[@]}"
  for i in "${!commands[@]}"; do
    wait "${pids[$i]}"
    kept "$i" "${pids[$i]}" "$?"
    if [ "${codes[$i]}" != 0 ]; then
      echo "checks: output of ${commands[$i]}:" >&2
      copied "$work/$i" >&2
    fi
  done
  kill "$watcher" 2>/dev/null
fi

# One line per check, so that a failure is read and not only counted.
failed=0
echo "checks: summary" >&2
for line in ${skipped[@]+"${skipped[@]}"}; do echo "  skipped $line" >&2; done
for i in "${!commands[@]}"; do
  if [ "${codes[$i]}" = 0 ]; then
    echo "  ok      ${commands[$i]}" >&2
  elif [ "${codes[$i]}" = terminal ]; then
    echo "  FAILED  ${commands[$i]} (stopped: it read the terminal, or wrote to it under stty tostop)" >&2
    failed=1
  else
    echo "  FAILED  ${commands[$i]} (exit ${codes[$i]})" >&2
    failed=1
  fi
done
exit "$failed"
