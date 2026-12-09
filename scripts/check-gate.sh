#!/usr/bin/env bash
# Check that the pre-push gate of SQUAD.md §4.2 behaves as the charter says (agent-squad #21): a
# failing check refuses the push, a passing one lets it through from a linked worktree and from the
# main checkout, a check that uses git leaves the pushing repository's commits and configuration
# alone, and a push that only deletes runs no check at all. The gate finds squad-checks.sh through
# its own location (#34): the gate is tested as an installed playbook (git-ignored, nested in the
# main checkout), then at the root of a repository as this one has it, and a gate that cannot find
# its runner must refuse the push. Only a PR changes main (#59): a push to the remote's default
# branch is refused unless SQUAD_MAIN_EXCEPTION names an approved exception's issue, and branches
# and tags are not affected. A ref whose commit the remote's branches already contain carries no
# new code (#143): it goes through with no check and no checkout of it, but not to main without an
# exception, and a stale remote-tracking ref cannot vouch for a commit the remote dropped.
# Everything happens in a temporary directory: this script never touches the repository it is run
# from.
set -u

root="$(git rev-parse --show-toplevel)" || exit 2
# This script builds repositories of its own; git's own variables, which a hook exports, would
# point every one of its commands at the repository being pushed (#19).
# shellcheck disable=SC2046 # the names are split on purpose, one variable each
unset $(git rev-parse --local-env-vars)
# Nor may an exception exported in the environment of whoever runs this change the outcome.
unset SQUAD_MAIN_EXCEPTION

# The lab goes under TMPDIR, through a template: macOS's mktemp -d alone ignores TMPDIR.
lab="${TMPDIR:-/tmp}"
lab="$(mktemp -d "${lab%/}/squad-check-gate.XXXXXX")" || exit 2
trap 'rm -rf "$lab"' EXIT
status=0

pass() { echo "  ok      $1" >&2; }
fail() { echo "  FAILED  $1" >&2; status=1; }

# `unjobbed [<file>]` prints the file, or its input, without the lines that bash's job control writes
# there: squad-checks.sh starts its checks under `set -m`, and a loaded machine can refuse a child's
# setpgid, which bash reports on the run's stderr as `<shell>: child setpgid (<pid> to <pid>):
# <error>` (agent-squad #557, as #536 found for check-coverage.sh). Every other byte is kept, NULs
# included. `jobbed <command...>` writes such a line, then runs the command, as a loaded run would.
unjobbed() { grep -a -vE ': child setpgid \([0-9]+ to [0-9]+\): ' "$@"; }
jobbed() { echo "$1: child setpgid (89940 to 89940): Operation not permitted" >&2; "$@"; }
if [ "$(unjobbed <<<"checks: running: true"$'\n'"$(jobbed true 2>&1)"$'\n'"  FAILED  true (exit 1)")" \
    = "checks: running: true"$'\n'"  FAILED  true (exit 1)" ] \
  && [ -z "$(jobbed true 2>&1 | unjobbed)" ] \
  && [ "$(unjobbed <<<"a child setpgid line without its numbers")" = "a child setpgid line without its numbers" ]; then
  pass "only bash's setpgid lines are dropped: the lines around one are kept as they are, and one alone leaves nothing"
else
  fail "unjobbed drops more, or less, than bash's setpgid lines"
fi

# `list <directory> <command>` makes that checkout's checks the one command given.
list() { printf '# the sandbox checks\n%s\n' "$2" > "$1/.agent-squad-checks"; }

# `commit <directory> <message>` records whatever changed there, quietly.
commit() { git -C "$1" add -A && git -C "$1" commit -qm "$2"; }

# `install_gate <directory>` copies the gate under test into <directory>/.githooks and
# <directory>/scripts, the layout the hook expects around itself.
install_gate() {
  mkdir -p "$1/.githooks" "$1/scripts"
  cp "$root/.githooks/pre-push" "$1/.githooks/pre-push"
  cp "$root/scripts/squad-checks.sh" "$root/scripts/squad-timeout.sh" "$1/scripts/"
  chmod +x "$1/.githooks/pre-push" "$1/scripts/squad-checks.sh" "$1/scripts/squad-timeout.sh"
}

# A clone with a bare remote and the gate installed as a playbook: git-ignored, in the main
# checkout only, reached from every worktree by an absolute path.
git init -q --bare "$lab/remote.git" || exit 2
git init -q "$lab/work" || exit 2
work="$lab/work"
git -C "$work" config user.email gate@example.com
git -C "$work" config user.name "Gate check"
git -C "$work" config core.bare false
git -C "$work" remote add origin "$lab/remote.git"
playbook="$work/.agent-squad/playbook"
install_gate "$playbook"
echo ".agent-squad/" > "$work/.gitignore"
git -C "$work" config core.hooksPath "$playbook/.githooks"
list "$work" true
commit "$work" "the sandbox" >/dev/null || exit 2
if ! git -C "$work" push -q origin HEAD:refs/heads/start 2>/dev/null; then
  fail "the first push, with a passing check, was refused: the gate cannot run from a playbook"
  exit 1
fi

# A check that uses git as a project's tests do: its own repository in a temporary directory.
cat > "$work/uses-git.sh" <<'CHECK'
#!/usr/bin/env bash
set -eu
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
git init -q .
# Written first, before anything that a leaked GIT_DIR would make fail: under a leak this is the
# deliberate write that lands in the repository being pushed, and the test looks for it there.
git config squadgate.stray yes
git config user.email inner@example.com
git config user.name Inner
echo inner > f.txt
git add f.txt
git commit -qm "a commit that belongs to this temporary repository"
test "$(git rev-list --count HEAD)" = 1
CHECK
chmod +x "$work/uses-git.sh"
# A check that records every time it runs, to tell a push that ran nothing from one that did.
printf '#!/usr/bin/env bash\necho ran >> "%s/ran.txt"\n' "$lab" > "$work/records.sh"
chmod +x "$work/records.sh"
commit "$work" "the checks this test uses" >/dev/null

# The worktree every agent pushes from, and where git exports GIT_DIR to the hook (#19).
git -C "$work" worktree add -q -b wt "$lab/wt" || exit 2
wt="$lab/wt"

# 1. A failing check refuses the push, from the worktree.
list "$wt" false
commit "$wt" "a failing check" >/dev/null
if git -C "$wt" push -q origin HEAD:refs/heads/wt 2>/dev/null; then
  fail "a failing check let the push through"
else
  pass "a failing check refuses the push"
fi

# 2. A passing list lets it through, from the worktree.
list "$wt" true
commit "$wt" "a passing check" >/dev/null
if git -C "$wt" push -q origin HEAD:refs/heads/wt 2>/dev/null; then
  pass "a passing check lets the push through, from a linked worktree"
else
  fail "a passing check refused the push from a linked worktree"
fi

# 3. And from the main checkout.
list "$work" true
commit "$work" "a passing check in the main checkout" >/dev/null
if git -C "$work" push -q origin HEAD:refs/heads/from-main-checkout 2>/dev/null; then
  pass "a passing check lets the push through, from the main checkout"
else
  fail "a passing check refused the push from the main checkout"
fi

# 4. A check that uses git leaves the repository that is pushing alone (#19). Pushed from the
#    worktree, which is the only place git hands the hook its own GIT_DIR.
list "$wt" ./uses-git.sh
commit "$wt" "a check that uses git" >/dev/null
# Taken with the commit already made: what must not change is what the push starts from.
expected_head="$(git -C "$wt" rev-parse HEAD)"
before_refs="$(git -C "$work" show-ref)"
before_bare="$(git -C "$work" config --get core.bare)"
before_stray="$(git -C "$work" config --get squadgate.stray || true)$(git -C "$wt" config --get squadgate.stray || true)"
if git -C "$wt" push -q origin HEAD:refs/heads/wt 2>/dev/null; then
  pass "a check that uses git passes and its push goes through"
else
  fail "a check that uses git could not push"
fi
after_head="$(git -C "$wt" rev-parse HEAD)"
after_bare="$(git -C "$work" config --get core.bare)"
after_stray="$(git -C "$work" config --get squadgate.stray || true)$(git -C "$wt" config --get squadgate.stray || true)"
if [ "$after_head" = "$expected_head" ]; then
  pass "the pushing worktree's HEAD is the commit it pushed, not one its checks made"
else
  fail "the checks moved the pushing worktree's HEAD: $expected_head -> $after_head"
fi
# Only the remote-tracking ref of the branch just pushed may be new.
unexpected="$(git -C "$work" show-ref | grep -v 'refs/remotes/origin/' | diff - <(echo "$before_refs" | grep -v 'refs/remotes/origin/') || true)"
if [ -z "$unexpected" ]; then
  pass "no ref of the pushing repository changed but its remote-tracking ones"
else
  fail "the checks changed refs of the pushing repository: $unexpected"
fi
if [ "$after_bare" = "$before_bare" ] && [ "$after_stray" = "$before_stray" ]; then
  pass "the pushing repository's configuration is untouched"
else
  fail "the checks wrote configuration into the pushing repository (core.bare $before_bare -> $after_bare, squadgate.stray '$before_stray' -> '$after_stray')"
fi

# 5. A push that only deletes runs no check.
list "$wt" ./records.sh
commit "$wt" "the recording check" >/dev/null
git -C "$wt" push -q origin HEAD:refs/heads/doomed 2>/dev/null
runs_before="$(wc -l < "$lab/ran.txt" 2>/dev/null || echo 0)"
git -C "$wt" push -q origin :refs/heads/doomed 2>/dev/null
runs_after="$(wc -l < "$lab/ran.txt" 2>/dev/null || echo 0)"
if [ "$runs_before" = "$runs_after" ]; then
  pass "a push that only deletes runs no check"
else
  fail "a delete-only push ran the checks"
fi

# 6. A hook that cannot run squad-checks.sh next to it, missing or not executable, refuses every
#    push, one whose checks pass and one that only deletes, and says why: no other refusal counts.
# `refused_for_runner <description> <refspec>` pushes from the worktree and expects the hook's own
# message about its runner.
refused_for_runner() {
  local errors
  if errors="$(git -C "$wt" push -q origin "$2" 2>&1)"; then
    fail "$1 let the push through"
  elif grep -q 'is missing or not executable' <<<"$errors"; then
    pass "$1 refuses the push and says why"
  else
    fail "$1 refused the push for another reason: $errors"
  fi
}
runner="$playbook/scripts/squad-checks.sh"
list "$wt" true
commit "$wt" "a passing check, with the runner broken" >/dev/null
# A branch to delete below, pushed while the runner still works.
git -C "$wt" push -q origin HEAD:refs/heads/doomed-too 2>/dev/null
mv "$runner" "$lab/squad-checks.sh.aside"
refused_for_runner "a hook without squad-checks.sh next to it" HEAD:refs/heads/wt
refused_for_runner "a hook without squad-checks.sh, on a delete-only push," :refs/heads/doomed-too
mv "$lab/squad-checks.sh.aside" "$runner"
chmod -x "$runner"
refused_for_runner "a hook whose squad-checks.sh is not executable" HEAD:refs/heads/wt
chmod +x "$runner"
mv "$runner" "$lab/squad-checks.sh.aside"
mkdir "$runner"
refused_for_runner "a hook with a directory in place of squad-checks.sh" HEAD:refs/heads/wt
rmdir "$runner"
mv "$lab/squad-checks.sh.aside" "$runner"

# 6b. A list whose lines are only an indented comment and blanks runs no check: the gate says it
#     lists no command and refuses the push, instead of reporting those lines as passing checks.
list "$wt" '  # an indented comment
   '
commit "$wt" "a list with no command" >/dev/null
if errors="$(git -C "$wt" push -q origin HEAD:refs/heads/wt 2>&1)"; then
  fail "a list of an indented comment and blanks let the push through"
elif grep -q 'lists no command' <<<"$errors"; then
  pass "a list of an indented comment and blanks refuses the push: it lists no command"
else
  fail "a list of an indented comment and blanks refused the push for another reason: $errors"
fi

# 6c. A list saved with CRLF line endings runs its commands without the carriage return, and a
#     CRLF list of only a comment and a blank line lists no command (#46).
printf '# the sandbox checks\r\ntrue\r\n' > "$wt/.agent-squad-checks"
commit "$wt" "a CRLF list" >/dev/null
if errors="$(git -C "$wt" push -q origin HEAD:refs/heads/wt 2>&1)"; then
  pass "a CRLF list runs its commands and lets the push through"
else
  fail "a CRLF list refused the push: $errors"
fi
printf '# only a comment\r\n\r\n' > "$wt/.agent-squad-checks"
commit "$wt" "a CRLF list with no command" >/dev/null
if errors="$(git -C "$wt" push -q origin HEAD:refs/heads/wt 2>&1)"; then
  fail "a CRLF list of a comment and a blank line let the push through"
elif grep -q 'lists no command' <<<"$errors"; then
  pass "a CRLF list of a comment and a blank line refuses the push: it lists no command"
else
  fail "a CRLF list of a comment and a blank line refused the push for another reason: $errors"
fi

# 7. The same hook at the root of a repository, as this one has it: tracked, next to scripts/, and
#    reached through a relative core.hooksPath from the worktree that pushes. The recording check
#    proves that the hook found its runner and ran the list, not only that the push went through.
install_gate "$wt"
list "$wt" ./records.sh
commit "$wt" "the gate at the root of the repository" >/dev/null
git -C "$work" config core.hooksPath .githooks
runs_before="$(wc -l < "$lab/ran.txt" 2>/dev/null || echo 0)"
if git -C "$wt" push -q origin HEAD:refs/heads/wt 2>/dev/null \
  && [ "$(wc -l < "$lab/ran.txt" 2>/dev/null || echo 0)" -gt "$runs_before" ]; then
  pass "the hook at the root of a repository finds its runner and runs the checks"
else
  fail "the hook at the root of a repository did not run the checks"
fi

# 8. Only a PR changes main (#59). The worktree's list is the recording check, so that a refusal
#    can be told apart from a failing check. `push_to <refspec> [<VAR=value>...]` commits something
#    new in the worktree and pushes it there, with the variables given in the environment; git's
#    messages are left in $errors.
push_to() {
  local refspec="$1"
  shift
  echo "$refspec" >> "$wt/pushed.txt"
  commit "$wt" "a push to $refspec" >/dev/null
  errors="$(env "$@" git -C "$wt" push -q origin "$refspec" 2>&1)"
}
runs() { wc -l < "$lab/ran.txt" 2>/dev/null | tr -d ' ' || echo 0; }

runs_before="$(runs)"
if push_to HEAD:refs/heads/main; then
  fail "a push to main went through"
elif grep -q 'only a PR' <<<"$errors" && grep -q 'SQUAD_MAIN_EXCEPTION' <<<"$errors" \
  && [ "$(runs)" = "$runs_before" ]; then
  pass "a push to main is refused before any check runs, saying how an exception is pushed"
else
  fail "a push to main was refused, but not by the rule, or after running the checks: $errors"
fi

for exception in '#12' 12; do
  runs_before="$(runs)"
  if push_to HEAD:refs/heads/main SQUAD_MAIN_EXCEPTION="$exception" \
    && grep -q 'exception the CEO approved on #12' <<<"$errors" && [ "$(runs)" -gt "$runs_before" ]; then
    pass "SQUAD_MAIN_EXCEPTION=$exception lets the push to main through, names the issue and runs the checks"
  else
    fail "SQUAD_MAIN_EXCEPTION=$exception did not let the push to main through as announced: $errors"
  fi
done

for exception in abc '#' 12a 012 0 '#-1' '1 2'; do
  if push_to HEAD:refs/heads/main SQUAD_MAIN_EXCEPTION="$exception"; then
    fail "SQUAD_MAIN_EXCEPTION='$exception' let the push to main through"
  elif grep -q 'is not an issue number' <<<"$errors"; then
    pass "SQUAD_MAIN_EXCEPTION='$exception' is not an issue number, and the push to main is refused"
  else
    fail "SQUAD_MAIN_EXCEPTION='$exception' refused the push for another reason: $errors"
  fi
done

if push_to HEAD:refs/heads/a-branch && push_to HEAD:refs/heads/a-branch SQUAD_MAIN_EXCEPTION=abc; then
  pass "a branch push is not affected, whatever SQUAD_MAIN_EXCEPTION holds"
else
  fail "a branch push was refused: $errors"
fi

echo "a release" >> "$wt/pushed.txt"
commit "$wt" "a commit that only the tag carries to the remote" >/dev/null
git -C "$wt" tag -a v99 -m "a release" HEAD
runs_before="$(runs)"
if errors="$(git -C "$wt" push -q origin refs/tags/v99 2>&1)" && [ "$(runs)" -gt "$runs_before" ]; then
  pass "a tag on a new commit is not a push to main: it goes through, after the checks"
else
  fail "a tag push was refused, or ran no check: $errors"
fi

echo "two refs" >> "$wt/pushed.txt"
commit "$wt" "a push to a branch and to main at once" >/dev/null
if errors="$(git -C "$wt" push -q origin HEAD:refs/heads/a-branch HEAD:refs/heads/main 2>&1)"; then
  fail "a push to a branch and to main at once went through"
else
  pass "a push to a branch and to main at once is refused"
fi

# The protected branch is the remote's default one when git knows it, as git records it for origin.
git -C "$work" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
if push_to HEAD:refs/heads/trunk; then
  fail "a push to the remote's default branch, trunk, went through"
elif grep -q 'only a PR' <<<"$errors"; then
  pass "a push to the remote's default branch, when it is not main, is refused"
else
  fail "a push to trunk was refused for another reason: $errors"
fi
if push_to HEAD:refs/heads/main; then
  pass "and main, then an ordinary branch, is not protected"
else
  fail "a push to main was refused although the remote's default branch is trunk: $errors"
fi
git -C "$work" symbolic-ref --delete refs/remotes/origin/HEAD

# 9. A ref whose commit is already on the remote carries no new code (#143): the gate lets it
#    through as it does a deletion, with no check run and no look at uncommitted changes. What
#    counts is the remote's branches as the remote lists them at the push, so that a stale
#    remote-tracking ref can only make the gate refuse. A ref with a new commit still has to be
#    the checked-out one, and the protected branch still takes a PR, whatever the commit.
old="$(git -C "$wt" rev-parse refs/remotes/origin/a-branch)"
git -C "$wt" tag -a v1 -m "a past release" "$old"
echo "more work" >> "$wt/pushed.txt"
commit "$wt" "new work that the remote does not have" >/dev/null
echo "not committed" >> "$wt/pushed.txt"
runs_before="$(runs)"
if errors="$(git -C "$wt" push -q origin refs/tags/v1 2>&1)" && [ "$(runs)" = "$runs_before" ]; then
  pass "an annotated tag on a commit already on the remote goes through from another checkout, with no check run and a dirty tree"
else
  fail "a tag on a commit already on the remote was refused, or ran the checks: $errors"
fi
git -C "$wt" checkout -q -- pushed.txt

git -C "$wt" tag -a v2 -m "an unreleased commit" HEAD
echo "later work" >> "$wt/pushed.txt"
commit "$wt" "the checkout moves on" >/dev/null
if errors="$(git -C "$wt" push -q origin refs/tags/v2 2>&1)"; then
  fail "a tag on a new commit that is not checked out went through"
elif grep -q 'is not the checked-out commit' <<<"$errors"; then
  pass "a tag on a new commit that is not checked out is still refused"
else
  fail "a tag on a new commit was refused for another reason: $errors"
fi

git -C "$wt" tag -a v3 -m "another past release" "$old"
runs_before="$(runs)"
if errors="$(git -C "$wt" push -q origin refs/tags/v3 HEAD:refs/heads/a-branch 2>&1)" \
  && [ "$(runs)" -gt "$runs_before" ]; then
  pass "an old tag pushed with the checked-out new commit runs the checks"
else
  fail "an old tag pushed with a new commit did not run the checks, or was refused: $errors"
fi

runs_before="$(runs)"
# Forced, so that git's own fast-forward rule does not refuse it before the gate has its say.
if errors="$(git -C "$wt" push -q origin "+$old:refs/heads/main" 2>&1)"; then
  fail "pointing main at a commit already on the remote went through without an exception"
elif grep -q 'only a PR' <<<"$errors" && [ "$(runs)" = "$runs_before" ]; then
  pass "pointing main at a commit already on the remote is still refused without an exception"
else
  fail "pointing main at an existing commit was refused for another reason: $errors"
fi

# A branch the remote no longer has, though the local remote-tracking ref still names it: its
# commit is new to the remote again, so its tag is treated as new code.
echo "gone" >> "$wt/pushed.txt"
commit "$wt" "a commit only a doomed branch carries" >/dev/null
git -C "$wt" push -q origin HEAD:refs/heads/doomed-branch 2>/dev/null || exit 2
doomed="$(git -C "$wt" rev-parse HEAD)"
git -C "$lab/remote.git" update-ref -d refs/heads/doomed-branch
git -C "$wt" tag -a v4 -m "a tag on a commit the remote dropped" "$doomed"
echo "moving on" >> "$wt/pushed.txt"
commit "$wt" "the checkout moves on again" >/dev/null
if git -C "$wt" rev-parse -q --verify refs/remotes/origin/doomed-branch >/dev/null \
  && ! errors="$(git -C "$wt" push -q origin refs/tags/v4 2>&1)" \
  && grep -q 'is not the checked-out commit' <<<"$errors"; then
  pass "a stale remote-tracking ref does not let a commit the remote dropped through unchecked"
else
  fail "a commit only a stale remote-tracking ref knows went through, or was refused otherwise: $errors"
fi

# 10. A tree whose tracked files have uncommitted changes is refused before any check runs: the
#     checks would test those changes, not the commit being pushed (#184). An untracked file does
#     not count, since no check sees it as part of the commit.
echo "pushed from a dirty tree" >> "$wt/pushed.txt"
commit "$wt" "a commit pushed while a tracked file changes" >/dev/null
echo "not committed" >> "$wt/pushed.txt"
runs_before="$(runs)"
if ! errors="$(git -C "$wt" push -q origin HEAD:refs/heads/dirty 2>&1)" \
  && grep -qF 'tracked files have uncommitted changes' <<<"$errors" && [ "$(runs)" = "$runs_before" ]; then
  pass "a tree with uncommitted changes to tracked files is refused, saying so, before any check runs"
else
  fail "a dirty tree went through, ran a check, or was refused for another reason: $errors"
fi
git -C "$wt" checkout -q -- pushed.txt
echo "not tracked" > "$wt/untracked.txt"
if git -C "$wt" push -q origin HEAD:refs/heads/dirty 2>/dev/null && [ "$(runs)" -gt "$runs_before" ]; then
  pass "an untracked file does not stop the push, and the checks run"
else
  fail "an untracked file stopped the push, or no check ran"
fi
rm -f "$wt/untracked.txt"

# 11. A remote that never lists its branches is stopped after SQUAD_GH_TIMEOUT seconds of wall-clock
#     time (agent-squad #435): the gate says so, and counts every ref pushed as new code, so the tag
#     of 9, on a commit the remote has, is refused as one not checked out. The hook runs here as git
#     runs it, with a git whose ls-remote never answers, its PID in hung.pid, ahead on PATH.
mkdir -p "$lab/git-hang"
printf '#!/usr/bin/env bash\ncase " $* " in *" ls-remote "*) echo "$$" > %q; exec sleep 60 ;; esac\nexec %q "$@"\n' \
  "$lab/hung.pid" "$(type -P git)" > "$lab/git-hang/git"
chmod +x "$lab/git-hang/git"
started=$SECONDS
errors="$(cd "$wt" && printf 'refs/tags/v1 %s refs/tags/v1 %s\n' "$(git rev-parse 'refs/tags/v1^{commit}')" "$(printf '%040d' 0)" \
  | PATH="$lab/git-hang:$PATH" SQUAD_GH_TIMEOUT=1 "$playbook/.githooks/pre-push" origin "$lab/remote.git" 2>&1)"
code=$?
took=$((SECONDS - started))
# Within 30 s: well under its stub's 60 s, and over what CI's kcov takes (agent-squad #447).
if [ "$code" -eq 1 ] && [ "$took" -le 30 ] \
  && grep -qxF "pre-push: origin did not list its branches and tags within 1 s, so every ref pushed counts as new code" <<<"$errors" \
  && grep -qF "refs/tags/v1 is not the checked-out commit" <<<"$errors" && ! kill -0 "$(cat "$lab/hung.pid")" 2>/dev/null; then
  pass "a remote that never lists its branches is stopped after the bound, saying so, and every ref counts as new code"
else
  fail "a remote that never lists its branches: exit $code after $took s, 30 s at most, said: $errors"
fi

# 12. The release branches that .agent-squad-release-branches declares take a PR too (agent-squad
#     #446). The declaration is read from main's tip as last fetched, here a list saved with CRLF,
#     its comments, blank lines and the spaces around a pattern counting for nothing (QA's finding
#     on PR #449); so that a push whose own commit removes it
#     is refused still. A branch that matches no pattern, and a tag whose commit a release branch on
#     the remote holds, are not held. A list of comments only, or none, holds nothing; with none on
#     main's tip, the working tree's counts. `declare_on_main <content>` pushes main with the list,
#     or with none when the content is empty, as the exception of #1.
declare_on_main() {
  if [ -n "$1" ]; then printf '%b' "$1" > "$wt/.agent-squad-release-branches"; else rm -f "$wt/.agent-squad-release-branches"; fi
  git -C "$wt" add -A && git -C "$wt" commit -qm "the release branches: ${1:-none}" \
    && SQUAD_MAIN_EXCEPTION='#1' git -C "$wt" push -q origin HEAD:refs/heads/main 2>/dev/null
}
# `held_refused <case> <branch>` passes when the last push was refused by the rule, naming the
# branch, before any check ran.
held_refused() {
  if [ "$code" -ne 0 ] && grep -qF "this push updates $2, which only a PR" <<<"$errors" && [ "$(runs)" = "$runs_before" ]; then
    pass "$1"
  else
    fail "$1: exit $code, said: $errors"
  fi
}
# `went_through <case>` passes when the last push went through, after the checks.
went_through() {
  if [ "$code" -eq 0 ] && [ "$(runs)" -gt "$runs_before" ]; then pass "$1"; else fail "$1: exit $code, said: $errors"; fi
}
declare_on_main '# the release branches\r\n\r\n  # an indented comment\r\n  release/*  \r\n' || exit 2
runs_before="$(runs)"
push_to HEAD:refs/heads/release/0.15
code=$?
held_refused "a push to a declared release branch is refused, naming it, before any check runs" release/0.15
runs_before="$(runs)"
push_to HEAD:refs/heads/release/0.15 SQUAD_MAIN_EXCEPTION='#7'
code=$?
went_through "SQUAD_MAIN_EXCEPTION lets it through, and the checks run"
if grep -qF "pushing to release/0.15 as the exception the CEO approved on #7" <<<"$errors"; then
  pass "naming the release branch and the issue"
else
  fail "the exception's line did not name them: $errors"
fi
git -C "$wt" rm -q .agent-squad-release-branches && git -C "$wt" commit -qm "the declaration removed" || exit 2
runs_before="$(runs)"
push_to HEAD:refs/heads/release/0.16
code=$?
held_refused "a push whose own commit removes the declaration is refused still, as main declares it" release/0.16
git -C "$wt" checkout -q refs/remotes/origin/main -- .agent-squad-release-branches && git -C "$wt" commit -qm "the declaration back" || exit 2
runs_before="$(runs)"
push_to HEAD:refs/heads/feature/release
code=$?
went_through "a branch that matches no pattern goes through, after the checks"
released="$(git -C "$wt" rev-parse refs/remotes/origin/release/0.15)"
git -C "$wt" tag -a v15 -m "0.15, from its release branch" "$released"
runs_before="$(runs)"
errors="$(git -C "$wt" push -q origin refs/tags/v15 2>&1)"
code=$?
if [ "$code" -eq 0 ] && [ "$(runs)" = "$runs_before" ]; then
  pass "a tag whose commit a release branch on the remote holds goes through with no check run"
else
  fail "a tag on a release branch's commit was refused, or ran the checks: exit $code, said: $errors"
fi
for content in '# none yet\n\n  # really none\n' ''; do
  declare_on_main "$content" || exit 2
  runs_before="$(runs)"
  push_to HEAD:refs/heads/release/0.17
  code=$?
  if [ -n "$content" ]; then kind="a list of comments only"; else kind="no list"; fi
  went_through "with $kind, a release branch is not held"
done
printf 'release/*\n' > "$wt/.agent-squad-release-branches"
git -C "$wt" add .agent-squad-release-branches && git -C "$wt" commit -qm "a declaration main does not have yet" || exit 2
runs_before="$(runs)"
push_to HEAD:refs/heads/release/0.18
code=$?
held_refused "with no list on main's tip, the working tree's counts" release/0.18

# 13. After checks that passed and ran longer than SQUAD_LONG_CHECKS seconds, the gate's last line
#     says that a broken pipe from git means the connection closed while they ran, and to push
#     again (agent-squad #438); after quick ones it says nothing of the kind.
printf '# the sandbox checks\n./records.sh\nsleep 2\n' > "$wt/.agent-squad-checks"
runs_before="$(runs)"
push_to HEAD:refs/heads/long-checks SQUAD_LONG_CHECKS=1
code=$?
if [ "$code" -eq 0 ] && [ "$(runs)" -gt "$runs_before" ] \
  && grep -qE "^pre-push: the checks passed after [0-9]+ s; if git now fails with a broken pipe or exit 141, its connection to origin closed while they ran, as across a sleep: push again$" <<<"$errors"; then
  pass "after long checks that passed, the gate says what a broken pipe would mean, and to push again"
else
  fail "after long checks: exit $code, said: $errors"
fi
push_to HEAD:refs/heads/long-checks
code=$?
if [ "$code" -eq 0 ] && ! grep -q "broken pipe" <<<"$errors"; then
  pass "after checks within the default 120 s, it says nothing of it"
else
  fail "after quick checks: exit $code, said: $errors"
fi
printf '# the sandbox checks\n./records.sh\n' > "$wt/.agent-squad-checks"

# 14. A push by URL is held as one by the name of the remote whose URL it is (agent-squad #450): a
#     commit that removes the declaration main's tip holds is refused on a release branch, and the
#     remote's default branch, here trunk, takes a PR, by URL as by name. A URL that no remote has
#     is taken as it is: the working tree's declaration, and main. `push_by <url> <refspec>
#     [<VAR=value>...]` commits something new in the worktree and pushes it by that URL.
push_by() {
  local url="$1" refspec="$2"
  shift 2
  echo "$refspec" >> "$wt/pushed.txt"
  commit "$wt" "a push by URL to $refspec" >/dev/null
  errors="$(env "$@" git -C "$wt" push -q "$url" "$refspec" 2>&1)"
}
declare_on_main 'release/*\n' || exit 2
git -C "$wt" rm -q --ignore-unmatch .agent-squad-release-branches && git -C "$wt" commit -qm "the declaration removed" || exit 2
runs_before="$(runs)"
push_by "$lab/remote.git" HEAD:refs/heads/release/0.20
code=$?
held_refused "by URL, a push whose own commit removes the declaration is refused, as by the remote's name" release/0.20
git -C "$work" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
runs_before="$(runs)"
push_by "$lab/remote.git" HEAD:refs/heads/trunk
code=$?
held_refused "by URL, a push to the remote's default branch, trunk, is refused" trunk
git -C "$work" symbolic-ref --delete refs/remotes/origin/HEAD
#     A remote's push URL counts as its URL does: viapush fetches from one repository and pushes to
#     another, whose default branch, as git records it for viapush, is trunk.
git init -q --bare "$lab/fetched.git" && git init -q --bare "$lab/pushed.git" || exit 2
git -C "$work" remote add viapush "$lab/fetched.git" && git -C "$work" config remote.viapush.pushurl "$lab/pushed.git" || exit 2
git -C "$work" symbolic-ref refs/remotes/viapush/HEAD refs/remotes/viapush/trunk
runs_before="$(runs)"
push_by "$lab/pushed.git" HEAD:refs/heads/trunk
code=$?
held_refused "by a remote's push URL, its default branch is refused too" trunk
git init -q --bare "$lab/other.git" || exit 2
runs_before="$(runs)"
push_by "$lab/other.git" HEAD:refs/heads/release/0.20
code=$?
went_through "by a URL that no remote has, the working tree's declaration, here none, counts"
runs_before="$(runs)"
push_by "$lab/other.git" HEAD:refs/heads/main
code=$?
held_refused "and main is held" main

# 15. The machine does not idle-sleep while the checks run (agent-squad #458): squad-checks.sh, as
#     the gate runs it from the worktree, holds caffeinate on itself, and where there is none, runs
#     its checks as before. Its check here leaves $lab/waiting as it starts, waits for
#     $lab/release, then exits with the status that file holds. It is one perl process, which starts
#     no command: a bash loop of `sleep` outlives a SIGINT that lands as one of them ends normally,
#     since bash then takes the signal as handled, and a loaded machine widens that moment enough
#     to hold the run (agent-squad #490). `checks_in_background [<VAR=value>...]` starts the run
#     with those variables, in a process group of its own, as a terminal's Ctrl-C finds it, with
#     its PID in $checker and its errors in $lab/checks.err. `within <tenths> <command>...` passes
#     once the command does, tried every tenth of a second, for at most that many tenths. A wait
#     that only guards against a hang gives 300, half a minute, where what it waits for takes a
#     second at most on an idle machine, and a case it fails says so (agent-squad #498).
cat > "$lab/waits.sh" <<WAITS
#!/usr/bin/env perl
open(my \$mark, '>', q{$lab/waiting}) or die "waits.sh: \$!\\n";
close \$mark;
select(undef, undef, undef, 0.1) until -e q{$lab/release};
open(my \$release, '<', q{$lab/release}) or die "waits.sh: \$!\\n";
exit((<\$release> // 0) + 0);
WAITS
chmod +x "$lab/waits.sh"
list "$wt" "$(printf %q "$lab/waits.sh")"
checks_in_background() {
  set -m
  (cd "$wt" && exec env "$@" "$runner") </dev/null >/dev/null 2>"$lab/checks.err" &
  checker=$!
  set +m
}
within() {
  local tenths="$1"
  shift
  until "$@"; do
    tenths=$((tenths - 1))
    [ "$tenths" -gt 0 ] || return 1
    sleep 0.1
  done
}
#     `finished` waits for that run to end, which `over` tells, for half a minute at most, and leaves
#     its exit status in $code. A run still going then is killed, with its process group, and $code
#     says so: a run that did not stop fails its case, instead of holding the checks for good
#     (agent-squad #490).
# shellcheck disable=SC2317,SC2329 # run through within
over() { ! kill -0 "$checker" 2>/dev/null; }
finished() {
  if within 300 over; then
    wait "$checker"
    code=$?
  else
    kill -KILL -- "-$checker" 2>/dev/null
    wait "$checker" 2>/dev/null
    code="none: it still ran after 30 s, so it was killed"
  fi
}
#     On every platform, a caffeinate ahead on PATH records how it was called: on the run itself,
#     for as long as it runs.
mkdir -p "$lab/stub"
printf '#!/usr/bin/env bash\necho "$*" > %q\n' "$lab/caffeinated" > "$lab/stub/caffeinate"
chmod +x "$lab/stub/caffeinate"
echo 0 > "$lab/release"
checks_in_background PATH="$lab/stub:$PATH"
finished
if [ "$code" = 0 ] && within 300 test -s "$lab/caffeinated" && [ "$(cat "$lab/caffeinated")" = "-i -w $checker" ]; then
  pass "the checks hold caffeinate -i -w on their own run"
else
  fail "the checks with caffeinate on PATH: exit $code, caffeinate called within 30 s with '$(cat "$lab/caffeinated" 2>/dev/null)', not '-i -w $checker'"
fi
#     Without caffeinate on PATH, the checks run as before, and say nothing more: each its line, and
#     the exit status of one that failed. PATH holds only what the run needs.
mkdir -p "$lab/bare"
for tool in bash git mktemp rm ps sleep; do ln -s "$(type -P "$tool")" "$lab/bare/$tool"; done
list "$wt" 'true
false'
for run in plain jobbed; do
  if [ "$run" = plain ]; then
    errors="$(cd "$wt" && PATH="$lab/bare" "$runner" </dev/null 2>&1)"
  else
    errors="$(cd "$wt" && PATH="$lab/bare" jobbed "$runner" </dev/null 2>&1)"
  fi
  code=$?
  if [ "$code" -eq 1 ] && [ "$(unjobbed <<<"$errors")" = "checks: running: true
checks: running: false
checks: summary
  ok      true
  FAILED  false (exit 1)" ]; then
    pass "without caffeinate, the checks run as before, and a failing one fails the run ($run)"
  else
    fail "without caffeinate ($run): exit $code, said: $errors"
  fi
done
list "$wt" "$(printf %q "$lab/waits.sh")"
#     On macOS, pmset lists a PreventUserIdleSystemSleep that caffeinate holds on behalf of the run
#     while it runs, and none once it has ended: passed, failed or interrupted, the interruption
#     coming once its check runs. `held_for <pid>` passes while pmset lists it for that process, and
#     `released <pid>` once neither the assertion nor its caffeinate is left.
held_for() {
  pmset -g assertions | awk -v pid="$1" '
    /PreventUserIdleSystemSleep/ { idle = 1; next }
    idle && $0 ~ "caffeinate asserting on behalf of Process ID " pid "[[:space:]]*$" { found = 1 }
    { idle = 0 }
    END { exit !found }'
}
released() { ! held_for "$1" && ! pgrep -fx "caffeinate -i -w $1" >/dev/null; }
if command -v caffeinate >/dev/null && command -v pmset >/dev/null; then
  for outcome in passed:0 failed:1 "been interrupted:130"; do
    rm -f "$lab/release" "$lab/waiting"
    checks_in_background
    if within 300 held_for "$checker"; then held=yes; else held=no; fi
    if within 300 test -e "$lab/waiting"; then waiting=yes; else waiting=no; fi
    case "$outcome" in
      "been interrupted":*) kill -INT -- "-$checker" ;;
      *) echo "${outcome#*:}" > "$lab/release" ;;
    esac
    finished
    if [ "$held" = yes ] && [ "$waiting" = yes ] && [ "$code" = "${outcome#*:}" ] && within 300 released "$checker"; then
      pass "pmset lists the run's PreventUserIdleSystemSleep while its checks run, and none once they have ${outcome%:*}"
    else
      fail "once the checks have ${outcome%:*}: held within 30 s: $held, its check started within 30 s: $waiting, exit $code, released 30 s later: $(released "$checker" && echo yes || echo no)"
    fi
  done
else
  echo "  note    no caffeinate and pmset here, as off macOS: the hold itself is checked on macOS only" >&2
fi


# 16. The checks run side by side when the list has the line `# squad-checks: side by side`, blanks
#     around it aside, and one after another without it (agent-squad #459). Two checks that each
#     wait for the other tell them apart: each leaves its mark, then waits five seconds at most for
#     the other's, which one after another the first never sees. `meet <list>` writes the list from
#     its lines, \n between them, and runs the checks from the worktree, with their errors in
#     $errors and their exit status in $code.
# shellcheck disable=SC2016 # the expansions are the script's own, run when it runs
printf '#!/usr/bin/env bash\ntouch %q/"$1"\nfor _ in $(seq 50); do [ -e %q/"$2" ] && exit 0; sleep 0.1; done\nexit 1\n' \
  "$lab/marks" "$lab/marks" > "$lab/meets.sh"
chmod +x "$lab/meets.sh"
meets="$(printf %q "$lab/meets.sh")"
meet() {
  rm -rf "$lab/marks" && mkdir -p "$lab/marks" "$lab/tmp"
  printf '%b\n' "$1" > "$wt/.agent-squad-checks"
  errors="$(cd "$wt" && TMPDIR="$lab/tmp" "$runner" </dev/null 2>&1)"
  code=$?
}
meet "# the sandbox checks\n$meets a b\n$meets b a"
if [ "$code" -eq 1 ] && grep -qxF "  FAILED  $meets a b (exit 1)" <<<"$errors" && grep -qxF "  ok      $meets b a" <<<"$errors"; then
  pass "without the line, the checks run one after another"
else
  fail "without the line: exit $code, said: $errors"
fi
meet "# the sandbox checks\n  # squad-checks: side by side \r\n$meets a b\n$meets b a"
if [ "$code" -eq 0 ] && [ "$(grep -c '^  ok      ' <<<"$errors")" -eq 2 ] && [ -z "$(ls -A "$lab/tmp")" ]; then
  pass "with it, indented and saved with CRLF, they run side by side, and leave nothing in TMPDIR"
else
  fail "with the line: exit $code, left in TMPDIR: $(ls -A "$lab/tmp"), said: $errors"
fi
meet "# the sandbox checks\n# squad-checks: side-by-side\n$meets a b\n$meets b a"
if [ "$code" -eq 1 ] && grep -qxF "  FAILED  $meets a b (exit 1)" <<<"$errors"; then
  pass "a line that only looks like it opts in to nothing"
else
  fail "a line that only looks like it: exit $code, said: $errors"
fi
meet '# squad-checks: side by side'
if [ "$code" -eq 2 ] && grep -qF 'lists no command' <<<"$errors"; then
  pass "the line alone lists no command"
else
  fail "the line alone: exit $code, said: $errors"
fi
#     A failing check gets its status line, and its output is shown, after a line that names it;
#     the output of one that passed is not. A check that sends itself SIGINT is ended by it: the
#     checks, run in the background, still take SIGINT as a terminal leaves it, as the tests of an
#     interruption among them need.
meet "# squad-checks: side by side\necho passed-quietly\necho failed-loudly; echo to-stderr >&2; exit 3\nkill -INT \$\$; exit 0"
if [ "$code" -eq 1 ] && grep -qxF "  ok      echo passed-quietly" <<<"$errors" && ! grep -qxF passed-quietly <<<"$errors" \
  && grep -qxF "  FAILED  echo failed-loudly; echo to-stderr >&2; exit 3 (exit 3)" <<<"$errors" \
  && grep -A2 -xF "checks: output of echo failed-loudly; echo to-stderr >&2; exit 3:" <<<"$errors" | grep -qxF to-stderr \
  && grep -qxF "  FAILED  kill -INT \$\$; exit 0 (exit 130)" <<<"$errors"; then
  pass "side by side, a failing check's output is shown, a passing one's is not, and a check takes SIGINT"
else
  fail "side by side, with a failing check: exit $code, said: $errors"
fi
#     The output is shown byte for byte, as the check wrote it: a carriage return, a NUL, a last line
#     with no newline, and \001\335\001, whose second \001 bash 5.3's read drops in a UTF-8 locale.
#     The run copies it with builtins, since its shell forks nothing while it waits for the checks
#     (agent-squad #553).
printf 'one\r\ntwo\000three\n\001\335\001v\nno newline' > "$lab/odd-output"
odd="cat $(printf %q "$lab/odd-output"); exit 1"
printf '# squad-checks: side by side\n%s\n' "$odd" > "$wt/.agent-squad-checks"
{ printf 'checks: running: %s\nchecks: output of %s:\n' "$odd" "$odd"; cat "$lab/odd-output"
  printf 'checks: summary\n  FAILED  %s (exit 1)\n' "$odd"; } > "$lab/odd-expected"
for run in plain jobbed; do
  if [ "$run" = plain ]; then
    (cd "$wt" && TMPDIR="$lab/tmp" "$runner" </dev/null 2>"$lab/odd-shown")
  else
    (cd "$wt" && TMPDIR="$lab/tmp" jobbed "$runner" </dev/null 2>"$lab/odd-shown")
  fi
  if unjobbed "$lab/odd-shown" | cmp -s "$lab/odd-expected" -; then
    pass "side by side, a failing check's output is shown byte for byte, a NUL and no last newline included ($run)"
  else
    fail "side by side, a failing check's output is not shown as it was written ($run): $(od -c "$lab/odd-shown" | head -8)"
  fi
done
#     Through the gate, a failing check refuses the push, and passing ones let it through.
printf '# squad-checks: side by side\ntrue\nfalse\n' > "$wt/.agent-squad-checks"
commit "$wt" "failing checks, side by side" >/dev/null
if errors="$(git -C "$wt" push -q origin HEAD:refs/heads/side-by-side 2>&1)"; then
  fail "side by side, a failing check let the push through"
else
  pass "side by side, a failing check refuses the push"
fi
printf '# squad-checks: side by side\ntrue\n./records.sh\n' > "$wt/.agent-squad-checks"
commit "$wt" "passing checks, side by side" >/dev/null
runs_before="$(runs)"
if errors="$(git -C "$wt" push -q origin HEAD:refs/heads/side-by-side 2>&1)" && [ "$(runs)" -gt "$runs_before" ]; then
  pass "side by side, passing checks let the push through"
else
  fail "side by side, passing checks: said: $errors"
fi
#     Interrupted, hung up or terminated, as a signal to the run's process group, the run stops every
#     check, with what each started (QA's finding on PR #472): each check here starts a sleep, writes
#     its PID and its own to $lab/started, and waits. The second ignores SIGTERM, as its sleep then
#     does, and gets SIGKILL; the third starts its sleep under job control, in a process group of its
#     own, as the tests of an interruption do; the fourth ends at once, and leaves its sleep behind,
#     with no parent but in its process group. Each sleep lasts ten minutes, far longer than any
#     wait here, so that one the run leaves behind cannot end by itself before the case has looked
#     (QA's finding on PR #508).
printf '#!/usr/bin/env bash\nstarted=%q\n' "$lab/started" > "$lab/starts.sh"
cat >> "$lab/starts.sh" <<'CHECK'
case "${1:-}" in
  deaf) trap "" TERM ;;
  apart) set -m ;;
  orphan) (sleep 600 & echo "$! $$" >> "$started"; echo "$! orphan" >> "$started.kinds"); exit 0 ;;
esac
sleep 600 &
echo "$! $$" >> "$started"
echo "$! ${1:-plain}" >> "$started.kinds"
wait
CHECK
chmod +x "$lab/starts.sh"
starts="$(printf %q "$lab/starts.sh")"
printf '# squad-checks: side by side\n%s\n%s deaf\n%s apart\n%s orphan\n' "$starts" "$starts" "$starts" "$starts" \
  > "$wt/.agent-squad-checks"
# shellcheck disable=SC2317,SC2329 # run through within
started_all() { [ "$(grep -c . "$lab/started" 2>/dev/null)" = 4 ]; }
#     `still_there` prints, one per line, each process of $lab/started that is still there and has
#     not ended, with its state, its parent and its command; a zombie, which has ended though its
#     parent has not waited for it, is no such process, though kill -0 still reaches it (agent-squad
#     #506). `zombies` prints those, with their parent, which has not reaped them. `stopped` passes
#     once nothing is still there.
# shellcheck disable=SC2317,SC2329 # run through within, and in the messages
still_there() {
  ps -o pid=,stat=,ppid=,pgid=,comm= -p "$(tr -s ' \n' ',' < "$lab/started" | sed 's/,$//')" 2>/dev/null \
    | awk -v kinds="$lab/started.kinds" '
        BEGIN { while ((getline line < kinds) > 0) { split(line, f, " "); kind[f[1]] = f[2] } }
        $2 !~ /^Z/ { printf "%s (%s, parent %s, group %s: %s%s)\n", $1, $2, $3, $4, $5,
                     ($1 in kind) ? ", from the " kind[$1] " check" : "" }'
}
# shellcheck disable=SC2317,SC2329 # the same
zombies() {
  ps -o pid=,stat=,ppid= -p "$(tr -s ' \n' ',' < "$lab/started" | sed 's/,$//')" 2>/dev/null \
    | awk '$2 ~ /^Z/ { printf "%s (parent %s) ", $1, $3 }'
}
# shellcheck disable=SC2317,SC2329 # the same
stopped() { [ -z "$(still_there)" ]; }
for signal in INT:130:interrupted HUP:129:hung\ up TERM:143:terminated; do
  rm -rf "$lab/started" "$lab/started.kinds" "$lab/tmp" && mkdir -p "$lab/tmp"
  checks_in_background TMPDIR="$lab/tmp"
  if within 300 started_all; then started=yes; else started=no; fi
  # What each of the run's processes was just before the signal, for a failure to show.
  before="$(ps -o pid=,stat=,ppid=,pgid=,comm= -p "$(tr -s ' \n' ',' < "$lab/started" | sed 's/,$//')" 2>/dev/null | tr -s ' ' | paste -sd ';' -)"
  kill "-${signal%%:*}" -- "-$checker"
  finished
  expected="${signal#*:}" how="${signal##*:}"
  if [ "$started" = yes ] && [ "$code" = "${expected%%:*}" ] && within 300 stopped && [ -z "$(ls -A "$lab/tmp")" ]; then
    pass "$how, the run stops every check, with what each started, and leaves nothing in TMPDIR"
  else
    fail "$how: all started within 30 s: $started, exit $code, still running 30 s later: $(if stopped; then echo none; else still_there | paste -sd ';' -; fi), left in TMPDIR: $(ls -A "$lab/tmp"); before the signal: $before"
  fi
  [ -z "$(zombies)" ] || echo "  note    $how: ended, but not yet reaped: $(zombies)" >&2
  # shellcheck disable=SC2046 # the same
  kill -KILL $(cat "$lab/started") 2>/dev/null
done
#     A shell under a check that starts a process under its own job control, in a process group of
#     its own, and ends, leaves that process with no parent and no group that leads to it: the run's
#     stop ends it all the same, from what its watch saw under the check (agent-squad #506). The
#     first check here runs such a shell, which writes the PIDs of that process, of itself and of
#     the check to $lab/left, and ends two seconds later, once the watch has seen it, as the check
#     does then; the process left, the check's grandchild, sleeps ten minutes, as above. The second
#     check waits, so that the run goes on. In each mode, once the first check and its shell have
#     ended, the run is interrupted. `left_alone` passes once they have, and `left_gone` once the
#     process they left no longer runs, a zombie being no process that runs.
printf '#!/usr/bin/env bash\nbash -c %q\nexit 0\n' \
  "set -m; sleep 600 & echo \"\$! \$\$ \$PPID\" > $(printf %q "$lab/left"); sleep 2" > "$lab/leaves.sh"
chmod +x "$lab/leaves.sh"
# shellcheck disable=SC2317,SC2329 # run through within
left_alone() {
  [ -s "$lab/left" ] && ! kill -0 "$(cut -d' ' -f2 "$lab/left")" 2>/dev/null \
    && ! kill -0 "$(cut -d' ' -f3 "$lab/left")" 2>/dev/null
}
# shellcheck disable=SC2317,SC2329 # the same
left_gone() { ! ps -o stat= -p "$(cut -d' ' -f1 "$lab/left")" 2>/dev/null | grep -qv '^Z'; }
for mode in "one after another:" "side by side:# squad-checks: side by side"; do
  rm -f "$lab/left" "$lab/started"
  printf '%s\n%s\n%s\n' "${mode#*:}" "$(printf %q "$lab/leaves.sh")" "$starts" > "$wt/.agent-squad-checks"
  checks_in_background
  if within 300 left_alone; then alone=yes; else alone=no; fi
  kill -INT -- "-$checker"
  finished
  if [ "$alone" = yes ] && [ "$code" = 130 ] && within 300 left_gone; then
    pass "${mode%%:*}, the run stops what a shell under a check left under its own job control once they ended"
  else
    fail "${mode%%:*}, what a shell under a check left under its own job control: they ended within 30 s: $alone, exit $code, still there 30 s later: $(if left_gone; then echo no; else ps -o pid=,stat=,ppid=,pgid=,comm= -p "$(cut -d' ' -f1 "$lab/left")" | tr -s ' '; fi)"
  fi
  # shellcheck disable=SC2046 # the PIDs are split on purpose, one argument each
  kill -KILL "$(cut -d' ' -f1 "$lab/left" 2>/dev/null)" $(cat "$lab/started" 2>/dev/null) 2>/dev/null
done
#     One after another, the same signals end the run as side by side, whatever its check does
#     with them (agent-squad #494). The first check here marks its start with its PID in
#     $lab/handling, then ends normally, with 0, on SIGINT, SIGHUP or SIGTERM: a run that waited for
#     it in the foreground would take a SIGINT as handled, and start the second check, which marks
#     that it ran in $lab/later.
cat > "$lab/handles.sh" <<HANDLES
#!/usr/bin/env perl
\$SIG{\$_} = sub { exit 0 } for qw(INT HUP TERM);
open(my \$mark, '>', q{$lab/handling}) or die "handles.sh: \$!\\n";
print \$mark "\$\$\\n";
close \$mark;
sleep 60;
exit 1;
HANDLES
chmod +x "$lab/handles.sh"
printf '%s\ntouch %q\n' "$(printf %q "$lab/handles.sh")" "$lab/later" > "$wt/.agent-squad-checks"
# shellcheck disable=SC2317,SC2329 # run through within
handler_gone() { ! kill -0 "$(cat "$lab/handling")" 2>/dev/null; }
for signal in INT:130:interrupted HUP:129:hung\ up TERM:143:terminated; do
  rm -f "$lab/handling" "$lab/later"
  checks_in_background
  if within 300 test -s "$lab/handling"; then handling=yes; else handling=no; fi
  kill "-${signal%%:*}" -- "-$checker"
  finished
  expected="${signal#*:}" how="${signal##*:}"
  if [ "$handling" = yes ] && [ "$code" = "${expected%%:*}" ] && [ ! -e "$lab/later" ] \
    && within 300 handler_gone; then
    pass "$how one after another, the run stops a check that ends normally on the signal, and starts no later one"
  else
    fail "$how one after another: its check started within 30 s: $handling, exit $code, a later check started: $([ -e "$lab/later" ] && echo yes || echo no), its check gone 30 s later: $(handler_gone && echo yes || echo no)"
  fi
  kill -KILL "$(cat "$lab/handling" 2>/dev/null)" 2>/dev/null
done
#     A check that the terminal stops, as one that reads it does from a process group of its own,
#     fails, and the run goes on, in both modes (QA's finding on PR #497): here the check marks its
#     PID in $lab/stopping, then stops itself, as SIGTTIN would stop it, and the next check marks
#     that it ran in $lab/later. `stopped_gone` passes once the stopped check no longer runs.
printf '#!/usr/bin/env bash\necho "$$" > %q\nkill -STOP "$$"\n' "$lab/stopping" > "$lab/stops.sh"
chmod +x "$lab/stops.sh"
stops="$(printf %q "$lab/stops.sh")"
# shellcheck disable=SC2317,SC2329 # run through within
stopped_gone() { ! kill -0 "$(cat "$lab/stopping")" 2>/dev/null; }
for mode in "one after another:" "side by side:# squad-checks: side by side"; do
  rm -f "$lab/stopping" "$lab/later"
  printf '%s\n%s\ntouch %q\n' "${mode#*:}" "$stops" "$lab/later" > "$wt/.agent-squad-checks"
  checks_in_background
  finished
  said="$(cat "$lab/checks.err")"
  if [ "$code" = 1 ] && grep -qxF "  FAILED  $stops (stopped: it read the terminal, or wrote to it under stty tostop)" <<<"$said" \
    && [ -e "$lab/later" ] && within 300 stopped_gone; then
    pass "${mode%%:*}, a check that the terminal stops fails, saying so, and the run goes on"
  else
    fail "${mode%%:*}, a check that the terminal stops: exit $code, a later check ran: $([ -e "$lab/later" ] && echo yes || echo no), the stopped check gone 30 s later: $(stopped_gone && echo yes || echo no), said: $said"
  fi
  kill -KILL "$(cat "$lab/stopping" 2>/dev/null)" 2>/dev/null
done
#     A TMPDIR that names no directory falls back to /tmp, so that one after another the checks
#     still need none (QA's finding on PR #497).
printf 'true\n' > "$wt/.agent-squad-checks"
errors="$(cd "$wt" && TMPDIR="$lab/no-such-directory" "$runner" </dev/null 2>&1)"
code=$?
if [ "$code" -eq 0 ] && grep -qxF "  ok      true" <<<"$errors"; then
  pass "with a TMPDIR that names no directory, the checks run all the same"
else
  fail "with a TMPDIR that names no directory: exit $code, said: $errors"
fi


# 17. A release branch is cut with no exception at a commit that the remote's default branch, a
#     held branch or a tag already holds, by a push that creates it (agent-squad #482): it runs no
#     check, since it pushes no code. One cut from a tag whose branch was merged and deleted goes
#     through too, as another project's was, and so does one from a lightweight tag. A
#     commit that only a feature branch holds, which no PR has reviewed, is no such commit (QA's
#     finding on PR #484). A push that moves a release branch that exists, or creates one at a
#     commit the remote lacks, is refused as before. The worktree's committed list comes
#     back first, and main declares release/*. `cut <case> <commit> <branch>` pushes that commit to
#     the new branch, and passes when it went through with no check run and the remote has it.
git -C "$wt" checkout -q -- .agent-squad-checks
declare_on_main 'release/*\n' || exit 2
cut() {
  runs_before="$(runs)"
  errors="$(git -C "$wt" push -q origin "$2:refs/heads/$3" 2>&1)"
  code=$?
  if [ "$code" -eq 0 ] && [ "$(runs)" = "$runs_before" ] \
    && [ "$(git -C "$lab/remote.git" rev-parse -q --verify "refs/heads/$3")" = "$(git -C "$wt" rev-parse "$2^{commit}")" ]; then
    pass "$1"
  else
    fail "$1: exit $code, said: $errors"
  fi
}
cut "a release branch cut at main's tip goes through, with no exception and no check run" HEAD release/0.30
#     A commit that only a tag holds: pushed to a branch that is then deleted, as a merged release
#     branch is, with its tag left behind.
echo "the release's last fix" >> "$wt/pushed.txt"
commit "$wt" "the last fix of 0.31" >/dev/null
fixed="$(git -C "$wt" rev-parse HEAD)"
git -C "$wt" push -q origin HEAD:refs/heads/topic/0.31 2>/dev/null && git -C "$wt" tag -a v31 -m "0.31" "$fixed" \
  && git -C "$wt" push -q origin refs/tags/v31 2>/dev/null && git -C "$wt" push -q origin :refs/heads/topic/0.31 2>/dev/null || exit 2
if [ -z "$(git -C "$lab/remote.git" branch --contains "$fixed")" ]; then
  cut "and so does one cut from a tag whose branch was merged and deleted" "v31^{commit}" release/0.31
else
  fail "the tag's commit is still on a branch of the remote, so the case proves nothing"
fi
#     A commit that only a lightweight tag holds, pushed the same way.
echo "the last fix of 0.34" >> "$wt/pushed.txt"
commit "$wt" "the last fix of 0.34" >/dev/null
git -C "$wt" push -q origin HEAD:refs/heads/topic/0.34 2>/dev/null && git -C "$wt" tag v34 \
  && git -C "$wt" push -q origin refs/tags/v34 2>/dev/null && git -C "$wt" push -q origin :refs/heads/topic/0.34 2>/dev/null || exit 2
cut "and so does one cut from a lightweight tag" v34 release/0.34
#     A commit that only a feature branch holds.
echo "a feature no PR has reviewed" >> "$wt/pushed.txt"
commit "$wt" "an unreviewed feature" >/dev/null
git -C "$wt" push -q origin HEAD:refs/heads/feature/x 2>/dev/null || exit 2
runs_before="$(runs)"
errors="$(git -C "$wt" push -q origin HEAD:refs/heads/release/0.33 2>&1)"
code=$?
held_refused "a release branch cut at a commit only a feature branch holds is refused" release/0.33
runs_before="$(runs)"
errors="$(git -C "$wt" push -q origin "$fixed:refs/heads/release/0.30" 2>&1)"
code=$?
held_refused "a push that moves a release branch that exists, to a commit the remote holds, is refused" release/0.30
runs_before="$(runs)"
push_to HEAD:refs/heads/release/0.32
code=$?
held_refused "and so is one that creates a release branch at a commit the remote lacks" release/0.32
#     The remote's default branch, here trunk, which it does not have yet, takes an exception even
#     at a commit the remote holds.
git -C "$work" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
runs_before="$(runs)"
errors="$(git -C "$wt" push -q origin "$fixed:refs/heads/trunk" 2>&1)"
code=$?
held_refused "and so is one that creates the default branch, at a commit the remote holds" trunk
git -C "$work" symbolic-ref --delete refs/remotes/origin/HEAD

# 18. A check whose line declares the paths that do not affect it is skipped when every file the
#     push changes against its base is among them (agent-squad #642). A remote of its own, whose
#     main lists three checks that record their name: docs, unaffected by docs/ and *.md but for
#     docs/api/; always,
#     which declares nothing; code, unaffected by src/. `pushed <case> <branch> <expected>` pushes
#     the checked-out commit there, and passes when it went through and exactly the expected
#     checks ran, in order.
s18="$lab/s18"
git init -q --bare "$s18/remote.git" && git init -q "$s18/work" || exit 2
w18="$s18/work"
git -C "$w18" config user.email gate@example.com && git -C "$w18" config user.name "Gate check"
git -C "$w18" remote add origin "$s18/remote.git"
install_gate "$w18/.agent-squad/playbook"
echo ".agent-squad/" > "$w18/.gitignore"
git -C "$w18" config core.hooksPath "$w18/.agent-squad/playbook/.githooks"
# shellcheck disable=SC2016 # the check's $1 is its own, written as it is
printf '#!/usr/bin/env bash\necho "$1" >> "%s/ran"\n' "$s18" > "$w18/rec.sh" && chmod +x "$w18/rec.sh"
printf '%s\n' './rec.sh docs  # paths-ignore: docs/** **/*.md !docs/api/**' './rec.sh always' \
  './rec.sh code # paths-ignore: src/**' 'release/*' > "$w18/lines"
head -n 3 "$w18/lines" > "$w18/.agent-squad-checks" && tail -n 1 "$w18/lines" > "$w18/.agent-squad-release-branches"
rm "$w18/lines"
mkdir -p "$w18/docs" "$w18/src" && echo guide > "$w18/docs/guide.md" && echo code > "$w18/src/lib.sh" && echo readme > "$w18/README.md"
git -C "$w18" checkout -q -b main && commit "$w18" "main" >/dev/null || exit 2
SQUAD_MAIN_EXCEPTION='#1' git -C "$w18" push -q origin HEAD:refs/heads/main 2>"$s18/err" || { cat "$s18/err" >&2; exit 2; }
git -C "$w18" fetch -q origin
pushed() {
  rm -f "$s18/ran"
  out18="$(git -C "$w18" push -q origin "HEAD:refs/heads/$2" 2>&1)"
  code=$?
  ran="$(tr '\n' ' ' 2>/dev/null < "$s18/ran")"
  if [ "$code" -eq 0 ] && [ "$ran" = "$3" ]; then pass "$1"; else fail "$1: exit $code, ran '$ran', said: $out18"; fi
}
#     Only documentation, a file under docs/ that is no .md among it: the docs check is skipped, and
#     said to be, with the count of files.
git -C "$w18" checkout -q -b b1 origin/main
echo more >> "$w18/docs/guide.md" && echo more >> "$w18/README.md" && echo notes > "$w18/docs/notes.txt" \
  && commit "$w18" "docs" >/dev/null
pushed "a push that changes only what a check declares unaffected skips that check, and runs the rest" b1 "always code "
if grep -qF "checks: skipped: ./rec.sh docs  # paths-ignore: docs/** **/*.md !docs/api/**" <<<"$out18" \
  && grep -qF "pre-push: the push changes 3 file(s) against origin/main" <<<"$out18"; then
  pass "and the gate says which check it skipped, and against what"
else
  fail "the skip was not said: $out18"
fi
#     Documentation and code: the docs check runs, since src/lib.sh is not among its paths.
git -C "$w18" checkout -q -b b2 origin/main
echo more >> "$w18/docs/guide.md" && echo more >> "$w18/src/lib.sh" && commit "$w18" "docs and code" >/dev/null
pushed "a push that also changes another file runs the check" b2 "docs always code "
#     A file under docs/api/, which the docs check's last pattern takes back with !, runs it.
git -C "$w18" checkout -q -b b8 origin/main
mkdir -p "$w18/docs/api" && echo ref > "$w18/docs/api/ref.md" && commit "$w18" "the API reference" >/dev/null
pushed "a file that a ! pattern takes back runs the check" b8 "docs always code "
#     A push that changes no file, as an empty commit, runs every check, and says why.
git -C "$w18" checkout -q -b b9 origin/main
git -C "$w18" commit -q --allow-empty -m "nothing"
pushed "a push that changes no file runs every check" b9 "docs always code "
if grep -qF "pre-push: every check runs, as the list declares paths-ignore but it changes no file against origin/main" <<<"$out18"; then
  pass "and says why"
else
  fail "the push with no file was not said: $out18"
fi
#     A list that declares nothing runs as it always has, and the gate says nothing of files.
git -C "$w18" checkout -q -b b10 origin/main
sed -i.bak 's/  *# paths-ignore:.*$//' "$w18/.agent-squad-checks" && rm "$w18/.agent-squad-checks.bak"
echo more >> "$w18/docs/guide.md" && commit "$w18" "a list without declarations" >/dev/null
pushed "a list that declares nothing runs every check" b10 "docs always code "
if grep -q "^pre-push: " <<<"$out18"; then
  fail "the gate spoke of files for a list that declares none: $out18"
else
  pass "and the gate says nothing of files"
fi
git -C "$w18" checkout -q origin/main -- .agent-squad-checks
#     A new file that no declaration names runs every check.
git -C "$w18" checkout -q -b b3 origin/main
echo new > "$w18/new.txt" && commit "$w18" "a new file" >/dev/null
pushed "a new file that no line declares runs every check" b3 "docs always code "
#     A file moved from src/ to docs/ counts under both names, so the docs check runs.
git -C "$w18" checkout -q -b b4 origin/main
git -C "$w18" mv src/lib.sh docs/lib.sh && commit "$w18" "a move" >/dev/null
pushed "a file moved out of a check's paths counts under its old name too" b4 "docs always code "
#     A branch cut from a release branch is measured against it, not against main: release/1 holds
#     a change to src/ that main lacks, and the branch changes only documentation.
git -C "$w18" checkout -q -b release/1 origin/main
echo "a release fix" >> "$w18/src/lib.sh" && commit "$w18" "a fix on release/1" >/dev/null
SQUAD_MAIN_EXCEPTION='#1' git -C "$w18" push -q origin HEAD:refs/heads/release/1 2>/dev/null || exit 2
git -C "$w18" checkout -q -b b5 && echo more >> "$w18/docs/guide.md" && commit "$w18" "docs on the release" >/dev/null
pushed "a branch cut from a release branch is measured against that branch" b5 "always code "
#     A push to a branch that only a PR changes runs every check, as main's own CI does.
git -C "$w18" checkout -q -b b6 origin/main
echo more >> "$w18/docs/guide.md" && commit "$w18" "docs on main" >/dev/null
rm -f "$s18/ran"
out18="$(SQUAD_MAIN_EXCEPTION='#1' git -C "$w18" push -q origin HEAD:refs/heads/main 2>&1)"
code=$?
if [ "$code" -eq 0 ] && [ "$(tr '\n' ' ' < "$s18/ran")" = "docs always code " ] \
  && grep -qF "pre-push: every check runs, as the list declares paths-ignore but it updates main" <<<"$out18"; then
  pass "a push to main runs every check, and says why"
else
  fail "a push to main: exit $code, ran '$(tr '\n' ' ' < "$s18/ran" 2>/dev/null)', said: $out18"
fi
#     A base this clone does not have, as when main moved on since its last fetch: every check runs.
git clone -q -b main "$s18/remote.git" "$s18/other" && git -C "$s18/other" config user.email o@example.com \
  && git -C "$s18/other" config user.name Other && echo moved >> "$s18/other/README.md" \
  && git -C "$s18/other" commit -qam "main moves on" && git -C "$s18/other" push -q --no-verify origin HEAD:refs/heads/main || exit 2
git -C "$w18" checkout -q -b b7 b1
echo again >> "$w18/docs/guide.md" && commit "$w18" "docs again" >/dev/null
pushed "a base the clone does not have runs every check" b7 "docs always code "
if grep -qF "pre-push: every check runs, as the list declares paths-ignore but this clone lacks the tip of origin/main, which a fetch brings" <<<"$out18"; then
  pass "and says why"
else
  fail "the unknown base was not said: $out18"
fi
#     A branch that shares no history with main or a release branch has no base: every check runs.
git -C "$w18" fetch -q origin
git -C "$w18" checkout -q --orphan b11 origin/main
commit "$w18" "a history of its own" >/dev/null
pushed "a branch with no base among the remote's held branches runs every check" b11 "docs always code "
if grep -qF "pre-push: every check runs, as the list declares paths-ignore but no branch of origin that only a PR changes is a base it can tell" <<<"$out18"; then
  pass "and says why"
else
  fail "the missing base was not said: $out18"
fi
#     A list whose every check the push leaves out runs none, and the push goes through.
git -C "$w18" checkout -q -b b12 origin/main
printf '%s\n' './rec.sh one  # paths-ignore: docs/**' './rec.sh two # paths-ignore: **/*.md' \
  > "$w18/.agent-squad-checks" && commit "$w18" "two checks that documentation leaves out" >/dev/null
SQUAD_MAIN_EXCEPTION='#1' git -C "$w18" push -q origin HEAD:refs/heads/main 2>/dev/null || exit 2
git -C "$w18" fetch -q origin
echo more >> "$w18/docs/guide.md" && commit "$w18" "docs alone" >/dev/null
pushed "a push that every check's paths hold runs none, and goes through" b13 ""
#     A release that does not know declarations, which runs each line with bash -c, runs the check.
rm -f "$s18/ran"
(cd "$w18" && bash -c './rec.sh docs  # paths-ignore: docs/** **/*.md !docs/api/**')
if [ "$(cat "$s18/ran" 2>/dev/null)" = docs ]; then
  pass "to bash -c, as an older release or today's CI runs a line, a declaration is a comment: the check runs"
else
  fail "bash -c did not run the declared check"
fi

# 19. The patterns follow GitHub's filter pattern cheat sheet (agent-squad #642): each case is a row
#     of its table, or one that bounds a row. squad-checks.sh is given one file that the push
#     changes, and a list of one check whose paths-ignore is the pattern. `ignores <patterns> <file>
#     <yes|no>` passes when the check is skipped for yes, and runs for no.
s19="$lab/s19"
git init -q "$s19" && printf '#!/usr/bin/env bash\ntrue\n' > "$s19/rec.sh" && chmod +x "$s19/rec.sh" || exit 2
ignores() {
  local got said
  printf './rec.sh x  # paths-ignore: %s\n' "$1" > "$s19/.agent-squad-checks"
  printf '%s\0' "$2" > "$s19/changed"
  if (cd "$s19" && SQUAD_CHECKS_CHANGED="$s19/changed" "$root/scripts/squad-checks.sh" 2>&1) | grep -q '^checks: skipped: '; then
    got=yes
  else
    got=no
  fi
  if [ "$3" = yes ]; then said="matches"; else said="does not match"; fi
  if [ "$got" = "$3" ]; then pass "paths-ignore '$1' $said $2"; else fail "paths-ignore '$1' on $2: skipped $got, expected $3"; fi
}
ignores '*' README.md yes
ignores '*' docs/a.md no
ignores '*.jsx?' page.js yes
ignores '*.jsx?' page.jsx yes
ignores '*.jsx?' page.jsxx no
ignores '**' all/the/files.md yes
ignores '*.js' app.js yes
ignores '*.js' js/index.js no
ignores '**.js' src/js/app.js yes
ignores 'docs/*' docs/file.txt yes
ignores 'docs/*' docs/mona/octocat.txt no
ignores 'docs/**' docs/mona/octocat.txt yes
ignores 'docs/**' docsx/a.txt no
ignores 'docs/**' old/docs/a.txt no
ignores 'docs/**/*.md' docs/README.md yes
ignores 'docs/**/*.md' docs/a/markdown/file.md yes
ignores 'docs/**/*.md' docs/a.txt no
ignores '**/docs/**' dir/docs/my-file.txt yes
ignores '**/docs/**' mydocs/a.txt no
ignores '**/README.md' README.md yes
ignores '**/README.md' js/README.md yes
ignores '**/README.md' README.md.bak no
ignores '**/README.md' xREADME.md no
ignores '**/*src/**' my-src/code/js/app.js yes
ignores '**/*-post.md' path/their-post.md yes
ignores '**/migrate-*.sql' db/sept/migrate-v1.sql yes
ignores '*.md' READMEmd no
ignores '[CB]at' Cat yes
ignores '[CB]at' Hat no
ignores '*.md !README.md' hello.md yes
ignores '*.md !README.md' README.md no
ignores '*.md !README.md' docs/hello.md no
ignores '*.md !README.md README*' README.md yes
ignores '*.md !README.md README*' README.doc yes

exit "$status"
