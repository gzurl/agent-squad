#!/usr/bin/env bash
# Check the first CI that templates/ci.yml gives a project with none (agent-squad #581): its step
# runs each check of .agent-squad-checks as squad-checks.sh reads the list, and fails when one
# fails, when the list is missing, or when it lists no check. The step's script is taken from the
# template and run as GitHub runs a `shell: bash` step, in a scratch directory, so this script
# touches neither the repository it is run from nor GitHub.
set -u

root="$(git rev-parse --show-toplevel)" || exit 2
template="$root/templates/ci.yml"

# The lab goes under TMPDIR, through a template: macOS's mktemp -d alone ignores TMPDIR.
lab="${TMPDIR:-/tmp}"
lab="$(mktemp -d "${lab%/}/squad-check-ci-template.XXXXXX")" || exit 2
trap 'rm -rf "$lab"' EXIT
status=0

pass() { echo "  ok      $1" >&2; }
fail() { echo "  FAILED  $1" >&2; status=1; }

# The step's script: the lines under its `run: |`, the template's last, without their indentation.
awk '/^ +run: \|$/ { on = 1; indent = index($0, "r") + 1; next }
     on { print substr($0, indent) }' "$template" > "$lab/step.sh"
[ -s "$lab/step.sh" ] || { fail "templates/ci.yml has no run: | block to test"; exit 1; }

# `run <list>` runs the step in a fresh directory whose .agent-squad-checks holds the text given,
# printf's escapes read, or none when it is the word none; $out holds its output and $code its exit
# status, and the checks write what they did to log, in that directory, which $dir names.
run() {
  dir="$(mktemp -d "$lab/run.XXXXXX")"
  [ "$1" = none ] || printf '%b' "$1" > "$dir/.agent-squad-checks"
  out="$(cd "$dir" && bash --noprofile --norc -eo pipefail "$lab/step.sh" 2>&1)"
  code=$?
}

# Blank lines, comments and indented comments are skipped, a carriage return is dropped, and each
# check runs once.
run '# a comment\necho one >> log\n\n   # an indented comment\necho two >> log\r\n'
if [ "$code" -eq 0 ] && [ "$(cat "$dir/log" 2>/dev/null)" = "$(printf 'one\ntwo')" ]; then
  pass "each check runs once, comments and blank lines skipped, a carriage return dropped"
else
  fail "a list of two checks: exit $code, log: $(cat "$dir/log" 2>/dev/null)"
fi

# A failing check fails the step, and the checks after it still run, the last one with no newline.
run 'echo one >> log\nfalse\necho three >> log'
if [ "$code" -ne 0 ] && [ "$(cat "$dir/log" 2>/dev/null)" = "$(printf 'one\nthree')" ] \
  && grep -q '^FAILED  false$' <<<"$out"; then
  pass "a failing check fails the step, names itself, and the next check still runs"
else
  fail "a failing check: exit $code, log: $(cat "$dir/log" 2>/dev/null)"
fi

# A check that reads its input reads nothing of the list.
run 'cat > read\necho after >> log\n'
if [ "$code" -eq 0 ] && [ ! -s "$dir/read" ] && [ "$(cat "$dir/log" 2>/dev/null)" = after ]; then
  pass "a check that reads its input takes nothing from the list"
else
  fail "a check that reads its input: exit $code, read: $(cat "$dir/read" 2>/dev/null)"
fi

# A missing list and a list with no check fail.
run none
if [ "$code" -ne 0 ] && grep -q 'is missing' <<<"$out"; then
  pass "a missing list fails the step"
else
  fail "a missing list: exit $code"
fi
run '# only a comment\n\n'
if [ "$code" -ne 0 ] && grep -q 'lists no check' <<<"$out"; then
  pass "a list with no check fails the step"
else
  fail "a list with no check: exit $code"
fi

# The template checks out with the action this repository's own CI pins, so that a bump of one is
# a bump of both.
pinned() { grep -o 'actions/checkout@[0-9a-f]*' "$1" | sort -u; }
ours="$(pinned "$template")" theirs="$(pinned "$root/.github/workflows/ci.yml")"
if [ -n "$ours" ] && [ "$ours" = "$theirs" ]; then
  pass "the template pins the checkout action this repository's CI pins"
else
  fail "templates/ci.yml pins '$ours', this repository's CI '$theirs'"
fi

exit "$status"
