#!/usr/bin/env bash
# Check the triage workflow (agent-squad #281, #623): an issue opened by an account outside the
# squad gets 📥 needs-triage, and one opened from inside gets nothing; once a day, and when run by
# hand, each open pull request from outside that carries neither an owner label nor that label, and
# that Dependabot did not open, gets it too. It reads .github/workflows/triage.yml and pins its
# triggers, pull_request_target not among them, since GitHub blocks it in public repositories, and
# the three rules that keep the workflow safe: no code checked out, no title or body in any
# command, and no permission beyond writing issues and pull requests. Then it runs each job's step,
# as written there, with a gh that records its calls. This script touches neither its repository
# nor GitHub.
# shellcheck disable=SC2016 # the programs given to bash -c expand their own arguments
set -u

root="$(git rev-parse --show-toplevel)" || exit 2
workflow="$root/.github/workflows/triage.yml"
[ -f "$workflow" ] || { echo "check-triage: $workflow is missing" >&2; exit 2; }
label="📥 needs-triage"

# The lab goes under TMPDIR, through a template: macOS's mktemp -d alone ignores TMPDIR.
lab="${TMPDIR:-/tmp}"
lab="$(mktemp -d "${lab%/}/squad-check-triage.XXXXXX")" || exit 2
trap 'rm -rf "$lab"' EXIT
status=0

pass() { echo "  ok      $1" >&2; }
fail() { echo "  FAILED  $1" >&2; status=1; }
# `check <description> <command...>` passes when the command succeeds.
check() {
  local description="$1"
  shift
  if "$@"; then pass "$description"; else fail "$description"; fi
}

# The workflow, read as text: it is this repository's own, and kept simple enough for that.
# `block <key>` prints the lines nested under a top-level key, such as `on:` or `permissions:`.
block() { awk -v key="$1:" '$0 == key { inside = 1; next } /^[^ #]/ { inside = 0 } inside && NF' "$workflow"; }
# `run_script <n>` prints the n-th step's run: | script, without its indentation: the issues job's
# is the first, the pull requests job's the second.
run_script() {
  awk -v want="$1" '/^ *run: \|$/ { n++; indent = index($0, "r") - 1; inside = (n == want); next }
       inside && NF && (match($0, /^ */) && RLENGTH <= indent) { inside = 0 }
       inside { print substr($0, indent + 3) }' "$workflow"
}
issues_script="$(run_script 1)"
pulls_script="$(run_script 2)"

# 1. When it runs: an issue opened, once a day, and by hand; never on pull_request_target, which
#    GitHub blocks in public repositories since 2026-12-02 (agent-squad #623).
check "it runs when an issue is opened, once a day and by hand, and on nothing else" \
  [ "$(block on)" = "$(printf '  issues:\n    types: [opened]\n  schedule:\n    - cron: "17 6 * * *"\n  workflow_dispatch:')" ]
check "its issues job runs on an issue's opening alone, its pull requests job on the rest" \
  [ "$(grep -E '^    if: ' "$workflow")" = "$(printf '%s\n' "    if: \${{ github.event_name == 'issues' }}" "    if: \${{ github.event_name != 'issues' }}")" ]

# 2. The three rules.
check "it checks out no code: no step uses an action, and no command fetches the repository" \
  bash -c '! grep -qE "^[[:space:]]*-?[[:space:]]*uses:|checkout|git (clone|fetch|pull)|gh (pr|repo) (checkout|clone)" "$1"' _ "$workflow"
# Every expression in the file is one of these, and none is inside a script.
allowed="github.token
github.repository
github.event.issue.number
github.event.issue.author_association
github.event_name == 'issues'
github.event_name != 'issues'"
expressions="$(grep -oE '\$\{\{[^}]*\}\}' "$workflow" | sed -E 's/^\$\{\{ *//; s/ *\}\}$//' | LC_ALL=C sort -u)"
check "its only expressions are the token, the repository, the event, and an issue's number and author's association" \
  [ "$expressions" = "$(printf '%s\n' "$allowed" | LC_ALL=C sort -u)" ]
check "so no title, no body and no other text of what was opened reaches it" \
  bash -c '! grep -qE "github\.event\.[a-z_]+\.(title|body|head|user|labels)|github\.head_ref" "$1"' _ "$workflow"
check "and its scripts read them only from the environment, with no expression inside them" \
  bash -c '[ -n "$1" ] && [ -n "$2" ] && ! grep -qF "\${{" <<<"$1$2"' _ "$issues_script" "$pulls_script"
check "its token may write issues and pull requests, nothing more" \
  [ "$(block permissions)" = "$(printf '  issues: write\n  pull-requests: write')" ]
check "and no job asks for other permissions" [ "$(grep -c 'permissions:' "$workflow")" -eq 1 ]

# A gh that records each call, one argument per line, and a blank line after it. Asked for a list
# with --jq, it answers with $lab/pulls.json run through that jq program, as gh does, or fails when
# GH_FAIL is set.
mkdir -p "$lab/bin"
cat > "$lab/bin/gh" <<GH
#!/usr/bin/env bash
printf "%s\n" "\$@" "" >> "$lab/calls.txt"
program="" previous=""
for arg; do [ "\$previous" != --jq ] || program="\$arg"; previous="\$arg"; done
[ -z "\$program" ] || { [ -z "\${GH_FAIL:-}" ] && jq -r "\$program" "$lab/pulls.json"; }
GH
chmod +x "$lab/bin/gh"
# `labels <number>...` prints the calls that label each of those issues or pull requests.
labels() { local n; for n; do printf '%s\n' api --method POST "repos/o/r/issues/$n/labels" -f "labels[]=$label" ''; done; }

# 3. The issues job's step, as the workflow has it, for each association GitHub reports.
# `run_issue <number> <association>` runs it and prints the calls it made to gh.
run_issue() {
  rm -f "$lab/calls.txt"
  PATH="$lab/bin:$PATH" GH_TOKEN=x REPO=o/r NUMBER="$1" ASSOCIATION="$2" bash -c "$issues_script" >/dev/null 2>&1 || return
  cat "$lab/calls.txt" 2>/dev/null
}
for association in OWNER MEMBER COLLABORATOR; do
  check "an issue whose author is $association is inside: no label" [ -z "$(run_issue 7 "$association")" ]
done
for association in CONTRIBUTOR FIRST_TIME_CONTRIBUTOR FIRST_TIMER MANNEQUIN NONE; do
  check "an issue whose author is $association is outside: $label, added once" [ "$(run_issue 7 "$association")" = "$(labels 7)" ]
done
rm -f "$lab/calls.txt"
check "a number that is not one stops the step, with no call to gh" \
  bash -c '! (PATH="$1/bin:$PATH" REPO=o/r NUMBER="7; touch $1/ran" ASSOCIATION=NONE bash -c "$2" >/dev/null 2>&1) \
    && [ ! -e "$1/calls.txt" ] && [ ! -e "$1/ran" ]' _ "$lab" "$issues_script"

# 4. The pull requests job's step, as the workflow has it, on GitHub's list of open pull requests.
#    Each title and body would run a command if a shell read it. #11, #18 and #19 are from outside
#    and untriaged, so labelled: #18 carries a label of Dependabot's, #19 a login that only looks
#    like Dependabot's. #12 waits with the label already, #13 was triaged, #14 is Dependabot's, and
#    #15 to #17 are from inside.
# `pull <number> <login> <association> [label...]` prints an open pull request as GitHub lists it.
pull() {
  local n="$1" login="$2" association="$3"
  shift 3
  jq -nc --argjson n "$n" --arg l "$login" --arg a "$association" --arg ran "$lab/ran" \
    '{number: $n, user: {login: $l}, author_association: $a, labels: ($ARGS.positional | map({name: .})),
      title: "$(touch \($ran))", body: "`touch \($ran)`; touch \($ran)"}' --args "$@"
}
echo "[$(pull 11 stranger NONE),$(pull 12 helper CONTRIBUTOR "$label"),$(pull 13 stranger NONE '👷🏼‍♂️ owner:cto' '🐛 bug'),$(pull 14 'dependabot[bot]' NONE dependencies),$(pull 15 gzurl OWNER),$(pull 16 teammate MEMBER),$(pull 17 friend COLLABORATOR),$(pull 18 newcomer FIRST_TIME_CONTRIBUTOR dependencies),$(pull 19 dependabot NONE)]" \
  > "$lab/pulls.json"
# `run_pulls [VAR=value...]` runs it and leaves the calls it made to gh in $calls, its exit code in
# $code.
run_pulls() {
  rm -f "$lab/calls.txt"
  env PATH="$lab/bin:$PATH" GH_TOKEN=x REPO=o/r "$@" bash -c "$pulls_script" >/dev/null 2>&1
  code=$?
  calls="$(grep -v '^$' "$lab/calls.txt" 2>/dev/null | grep -c '^api$')"
  labelled="$(awk 'previous == "POST" { print } { previous = $0 }' "$lab/calls.txt" 2>/dev/null)"
}
run_pulls
check "each untriaged pull request from outside, Dependabot's aside, gets $label, once" \
  bash -c '[ "$1" -eq 0 ] && [ "$2" = "$(printf "%s\n" repos/o/r/issues/11/labels repos/o/r/issues/18/labels repos/o/r/issues/19/labels)" ]' \
  _ "$code" "$labelled"
check "and the labels are those of the issues job, in the calls after the list's" \
  bash -c '[ "$(sed "1,/^\$/d" "$1/calls.txt")" = "$2" ]' _ "$lab" "$(labels 11 18 19)"
check "it reads the open pull requests, every page of them, once" \
  bash -c '[ "$(head -n 3 "$1/calls.txt")" = "$(printf "%s\n" api --paginate "repos/o/r/pulls?state=open&per_page=100")" ] && [ "$2" -eq 4 ]' \
  _ "$lab" "$calls"
check "and no title or body of theirs ran" [ ! -e "$lab/ran" ]
run_pulls GH_FAIL=1
check "the list unreadable fails the step, with no label" bash -c '[ "$1" -ne 0 ] && [ -z "$2" ]' _ "$code" "$labelled"
jq -c '.[0].number = "11; touch \($ran)"' --arg ran "$lab/ran" "$lab/pulls.json" > "$lab/bad.json" && mv "$lab/bad.json" "$lab/pulls.json"
run_pulls
check "a number that is not one stops the step, with no label" \
  bash -c '[ "$1" -ne 0 ] && [ -z "$2" ] && [ ! -e "$3/ran" ]' _ "$code" "$labelled" "$lab"

# 5. The label is the one BOOTSTRAP.md has the CTO create.
check "the label is in BOOTSTRAP.md's table of labels" grep -qF "| \`$label\` |" "$root/BOOTSTRAP.md"

exit "$status"
