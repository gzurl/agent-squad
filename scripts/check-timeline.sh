#!/usr/bin/env bash
# Check scripts/squad-timeline.sh (agent-squad #574, #582) against a stub gh that answers every call
# it makes from a world of files, and Claude Code transcripts in a directory of the lab's own: the
# milestones, their issues with the PRs that close them, each issue's and PR's timeline, each PR's
# inline comments, the tags, and the turns of the squad's sessions. Each table is compared whole.
# v76 and v77, rebuilt from their own events and turns, give the tables of #582, computed by hand; a
# release in progress, chosen by its open plan issue, runs its open spans to the time of the run;
# with no plan issue open, the milestone closed last, whose rows hold the edge cases: no PR, a PR
# that never carried a status label, a PR opened before the in-progress label, several PRs, label
# events out of order, a night, the accounts and the lines that do not count. A release built for
# its effort: steps shared by a role, a PR of QA's that DEV reviews, a wait for the CEO, a gap of an
# hour and one of 45 min, events before and after the window, turns cut at it, a fork's copy,
# sessions named either way or not at all, a line that is not JSON, the tag over the milestone's
# closing; Effort with no data, and why; Windows' directory names. A
# milestone named by its title or its first word, or by neither; no milestone; a jq that ends its
# lines with CRLF, as on Windows (agent-squad #405); --post, which writes the table on the plan
# issue once and edits it after, a write whose answer is lost included (agent-squad #584); each
# failed read or write, a garbled answer and a call that never ends; bad usage. Nothing reaches
# GitHub.
# shellcheck disable=SC2016 # the checks' bash -c bodies take their values as arguments
set -u

root="$(git rev-parse --show-toplevel)" || exit 2
timeline="$root/scripts/squad-timeline.sh"
# This script builds a repository of its own; git's own variables, which a hook exports, would
# point every one of its commands at the repository being pushed (#19).
# shellcheck disable=SC2046 # the names are split on purpose, one variable each
unset $(git rev-parse --local-env-vars)

# The lab goes under TMPDIR, through a template: macOS's mktemp -d alone ignores TMPDIR.
lab="${TMPDIR:-/tmp}"
lab="$(mktemp -d "${lab%/}/squad-check-timeline.XXXXXX")" || exit 2
trap 'rm -rf "$lab"' EXIT
status=0

pass() { echo "  ok      $1" >&2; }
fail() { echo "  FAILED  $1" >&2; status=1; }
# `check <description> <command...>` passes when the command does.
check() {
  local description="$1"
  shift
  if "$@"; then pass "$description"; else fail "$description"; fi
}
# `same <expected file>` passes when the last run printed exactly that file on its output, nothing
# on its errors, and exited 0; it shows the difference otherwise.
# shellcheck disable=SC2317,SC2329 # invoked through check
same() { diff "$1" <(printf '%s\n' "$out") >&2 && [ -z "$err" ] && [ "$code" -eq 0 ]; }
# `says <line>` passes when the last run exited 0 and printed that line.
# shellcheck disable=SC2317,SC2329 # invoked through check
says() { [ "$code" -eq 0 ] && grep -qxF -- "$1" <<<"$out"; }

# GitHub, as far as the script is concerned: the files of the world $W. Each call is logged to
# $CALLS, one line. A call whose words hold STUB_FAIL fails, as gh does when GitHub cannot be
# reached; one whose words hold STUB_GARBAGE answers what is not JSON; and one whose words hold
# STUB_HANG never answers, its PID in $W/hung.pid; one whose words hold STUB_LOST writes, then fails
# as a call whose answer is lost. Every API call prints a hint on stderr, as gh does for a pull
# request's endpoints.
mkdir -p "$lab/bin"
cat > "$lab/bin/gh" <<'GH'
#!/usr/bin/env bash
# gh's own --jq ends its lines with LF on Windows too (go-gh's pkg/jq/jq.go), whatever jq does.
unset STUB_CRLF
printf '%s\n' "$*" >> "$CALLS"
if [ -n "${STUB_FAIL:-}" ] && [[ "$*" == *"$STUB_FAIL"* ]]; then echo "HTTP 502: Bad Gateway" >&2; exit 1; fi
if [ -n "${STUB_HANG:-}" ] && [[ "$*" == *"$STUB_HANG"* ]]; then echo "$$" > "$W/hung.pid"; exec sleep 60; fi
if [ -n "${STUB_GARBAGE:-}" ] && [[ "$*" == *"$STUB_GARBAGE"* ]]; then echo "<html>not JSON</html>"; exit 0; fi
case "$1 $2" in
  "repo view") echo o/r; exit 0 ;;
  "api "*) shift ;;
  *) exit 1 ;;
esac
echo "hint: what gh says on stderr about this call" >&2
lost=false
if [ -n "${STUB_LOST:-}" ] && [[ "$*" == *"$STUB_LOST"* ]]; then lost=true; fi
milestone="" query="" endpoint="" method=GET body=""
while [ $# -gt 0 ]; do
  case "$1" in
    --paginate|--slurp) shift ;;
    -X) method="$2"; shift 2 ;;
    --jq) shift 2 ;;
    -F) [[ "$2" != milestone=* ]] || milestone="${2#milestone=}"
        [[ "$2" != body=@* ]] || { body="$(cat "${2#body=@}")" && [ "$method" != GET ] || method=POST; }
        shift 2 ;;
    -f) [[ "$2" != query=* ]] || query="${2#query=}"; shift 2 ;;
    *) endpoint="$1"; shift ;;
  esac
done
# An array as --paginate --slurp gives it: pages of two, and one empty page for an empty array.
pages='[range(0; [length, 1] | max; 2) as $i | .[$i:$i + 2]]'
case "$endpoint" in
  "repos/o/r/milestones?state=all&per_page=100") jq "$pages" "$W/milestones.json" ;;
  # The open issues, and an open PR whose description holds the plan's markers, which is no plan
  # issue.
  "repos/o/r/issues?state=open&per_page=100")
    jq '[.[] | select(.state == "open") | {number, body, milestone: (if .milestone then {number: .milestone} else null end)}]
      + [{number: 999, pull_request: {}, milestone: {number: 61}, body: "<!-- squad-plan:start -->\n<!-- squad-plan:end -->"}]
      | '"$pages" "$W/issues.json" ;;
  # The milestone's issues, by pages, as gh paginates a query that takes $endCursor: their labels,
  # their labelled events (a priority label first, then each in-progress label), and the PRs that
  # close them.
  graphql)
    # shellcheck disable=SC2016 # GraphQL's variable, not the shell's
    [[ "$query" == *'after: $endCursor'* ]] || exit 1
    jq --argjson m "$milestone" '[.[] | select(.milestone == $m) | {number, state: (.state | ascii_upcase), body,
        labels: {nodes: [.labels[] | {name: .}]},
        timelineItems: {nodes: ([{createdAt: "2026-11-01T00:00:00Z", label: {name: "🔵 P3"}}]
          + [.starts[] | {createdAt: ., label: {name: "🚧 status:in-progress"}}])},
        closedByPullRequestsReferences: {nodes: [.prs[] | {number, state, body, createdAt, mergedAt,
          repository: {nameWithOwner: .repo}}]}}]
      | [range(0; [length, 1] | max; 2) as $i | {data: {repository: {milestone: {issues: {nodes: .[$i:$i + 2]}}}}}]' \
      "$W/issues.json" ;;
  # An issue's or a PR's timeline: a commit, which has no time, a priority label; an issue's
  # in-progress labels and the PRs that cross-reference it, which have none either; then its labels,
  # its reviews and its comments, which have none either, and its other events, which have one.
  "repos/o/r/issues/"*"/timeline?per_page=100")
    number="${endpoint#repos/o/r/issues/}"
    jq --arg n "${number%%/*}" --slurpfile issues "$W/issues.json" '
      ([$issues[0][] | select(.number == ($n | tonumber))] | first // {}) as $issue
      | .[$n] // {} | [{event: "committed", sha: "abc1234"},
        {event: "labeled", created_at: "2026-11-01T00:00:00Z", label: {name: "🐛 bug"}}]
      + [$issue.starts // [] | .[] | {event: "labeled", created_at: ., label: {name: "🚧 status:in-progress"}}]
      + [$issue.xrefs // [] | .[] | {event: "cross-referenced",
          source: {type: "issue", issue: {number, body, pull_request: {}, repository: {full_name: .repo}}}}]
      + [.labels // [] | .[] | {event: (if .on then "labeled" else "unlabeled" end), created_at: .at, label: {name}}]
      + [.reviews // [] | .[] | {event: "reviewed", state: "commented", author_association: .assoc, body}]
      + [.comments // [] | .[] | {event: "commented", author_association: .assoc, body}]
      + [.stamps // [] | .[] | {event: "referenced", created_at: .}]
      | '"$pages" "$W/timelines.json" ;;
  "repos/o/r/pulls/"*"/comments?per_page=100")
    number="${endpoint#repos/o/r/pulls/}"
    jq --arg n "${number%%/*}" '[.[$n].inline // [] | .[]
        | {author_association: .assoc, body, in_reply_to_id: (if .reply then 7001 else null end)}] | '"$pages" "$W/timelines.json" ;;
  # The tags whose names start with vN, as GitHub matches them, and an annotated tag's object.
  "repos/o/r/git/matching-refs/tags/"*)
    jq --arg v "${endpoint##*/}" '[to_entries[] | select(.key | startswith($v))
      | {ref: "refs/tags/\(.key)", object: {type: (if .value.date then "tag" else "commit" end), sha: "sha-\(.key)"}}]' "$W/tags.json" ;;
  "repos/o/r/git/tags/sha-"*)
    jq --arg v "${endpoint##*/sha-}" '{tag: $v, tagger: {date: .[$v].date}}' "$W/tags.json" ;;
  # An issue's comments; one posted on it, or edited, answers its URL, as --jq .html_url gives it.
  "repos/o/r/issues/"*"/comments?per_page=100")
    number="${endpoint#repos/o/r/issues/}"
    jq --argjson n "${number%%/*}" '[.[] | select(.issue == $n) | {id, author_association: .assoc, body, html_url}] | '"$pages" \
      "$W/comments.json" ;;
  "repos/o/r/issues/"*"/comments"|"repos/o/r/issues/comments/"*)
    case "$method:$endpoint" in
      POST:*/comments) number="${endpoint#repos/o/r/issues/}" number="${number%%/*}" id="$(($(jq length "$W/comments.json") + 7100))" ;;
      PATCH:*) id="${endpoint##*/}" number="$(jq --argjson id "$id" '.[] | select(.id == $id) | .issue' "$W/comments.json")" ;;
      *) exit 1 ;;
    esac
    [ -n "$number" ] || exit 1
    jq --argjson n "$number" --argjson id "$id" --arg body "$body" '[.[] | select(.id != $id)]
      + [{issue: $n, id: $id, assoc: "OWNER", body: $body, html_url: "https://github.com/o/r/issues/\($n)#issuecomment-\($id)"}]
      | sort_by(.id)' "$W/comments.json" > "$W/comments.new" && mv "$W/comments.new" "$W/comments.json"
    ! $lost || { echo "HTTP 504: Gateway Timeout" >&2; exit 1; }
    echo "https://github.com/o/r/issues/$number#issuecomment-$id" ;;
  *) exit 1 ;;
esac
GH
chmod +x "$lab/bin/gh"
# jq as on Windows (agent-squad #405), in the runs that `crlf <command...>` makes: every line it
# writes ends with CRLF. The stub gh, which uses jq too, sets it aside.
mkdir -p "$lab/crlf"
printf '#!/usr/bin/env bash\n[ -n "${STUB_CRLF:-}" ] || exec %q "$@"\n%q "$@" | awk %q\nexit "${PIPESTATUS[0]}"\n' \
  "$(command -v jq)" "$(command -v jq)" '{ printf "%s\r\n", $0 }' > "$lab/crlf/jq"
chmod +x "$lab/crlf/jq"
crlf() { STUB_CRLF=1 PATH="$lab/crlf:$PATH" "$@"; }
export PATH="$lab/bin:$PATH" CALLS="$lab/calls" W="$lab/world" TZ=UTC CLAUDE_CONFIG_DIR="$lab/claude"

# The scratch checkout the script runs from, and the directory where Claude Code keeps the
# transcripts of the sessions launched from it: named after its path, every character other than a
# letter or a digit replaced by "-".
project="$lab/Project"
git init -q "$project"
named="$(cd "$project" && pwd -P)" && named="${named//[^A-Za-z0-9]/-}"
sessions="$CLAUDE_CONFIG_DIR/projects/$named"
# `run [args]` runs the script from the checkout at $now, into out, err and code, after clearing
# the log.
run() {
  : > "$CALLS"
  out="$(cd "$project" && SQUAD_NOW="$now" "$timeline" "$@" 2>"$lab/err" </dev/null)"
  code=$?
  err="$(cat "$lab/err")"
}

# The world. A time is a time of day on $DAY, 2026-11-13 unless set, in UTC, or a full ISO time;
# - is none.
iso() {
  case "$1" in
    -|*T*) echo "$1" ;;
    ??:??) echo "${DAY:-2026-11-13}T$1:00Z" ;;
    *) echo "${DAY:-2026-11-13}T$1Z" ;;
  esac
}
# A text of several lines, its lines ending with CRLF when $CRLF is set, as some clients write.
lines() { if [ -n "${CRLF:-}" ]; then printf '%s\r\n' "$@"; else printf '%s\n' "$@"; fi; }
world() {
  rm -rf "$W" "$CLAUDE_CONFIG_DIR" && mkdir -p "$W"
  echo '[]' > "$W/milestones.json" && echo '[]' > "$W/issues.json" && echo '{}' > "$W/timelines.json" && echo '{}' > "$W/tags.json"
  echo '[]' > "$W/comments.json"
}
# `update <file> <jq program> [<jq option>...]` changes a file of the world.
update() {
  local file="$W/$1" program="$2"
  shift 2
  jq "$@" "$program" "$file" > "$W/new" && mv "$W/new" "$file"
}
# `milestone <number> <open|closed> <closed at|-> <title>`
milestone() {
  update milestones.json '. + [{number: $n, title: $title, state: $state, closed_at: (if $at == "-" then null else $at end),
      html_url: "https://github.com/o/r/milestone/\($n)", open_issues: 0}]' \
    --argjson n "$1" --arg state "$2" --arg at "$(iso "$3")" --arg title "$4"
}
# `tag <name> <time|->`: an annotated tag made at that time, or with -, a tag that only points at a
# commit.
tag() { update tags.json '.[$v] = {date: (if $at == "-" then null else $at end)}' --arg v "$1" --arg at "$(iso "$2")"; }
# `issue <milestone|-> <number> <open|closed> <owner: CTO, DEV, QA or -> <in-progress label|->
# [plan|quoted]`: an issue, its first in-progress label at that time; a plan issue's description
# holds the plan's markers, each on a line of its own, and a quoted one names them inline.
issue() {
  local body
  case "${6:-}" in
    plan) body="$(lines "**👷🏼‍♂️[CTO]:** The plan." "" "<!-- squad-plan:start -->" "| table |" "<!-- squad-plan:end -->")" ;;
    quoted) body="It writes the table between <!-- squad-plan:start --> and <!-- squad-plan:end -->." ;;
    *) body="**👷🏼‍♂️[CTO]:** An issue." ;;
  esac
  update issues.json '. + [{milestone: (if $m == "-" then null else ($m | tonumber) end), number: $n, state: $state, body: $body,
      labels: (["🔵 P3"] + ({CTO: ["👷🏼‍♂️ owner:cto"], DEV: ["👨🏼‍💻 owner:dev"], QA: ["👩🏼‍🔬 owner:qa"]}[$owner] // [])),
      starts: (if $start == "-" then [] else [$start] end), prs: [], xrefs: []}]' \
    --arg m "$1" --argjson n "$2" --arg state "$3" --arg owner "$4" --arg start "$(iso "$5")" --arg body "$body"
}
# `relabel <issue> <time>`: the issue goes in progress again.
relabel() { update issues.json 'map(if .number == $n then .starts += [$at] else . end)' --argjson n "$1" --arg at "$(iso "$2")"; }
# `xref <plan issue> <pr> [<description> [<repository>]]`: a PR that cross-references the plan
# issue, by default its version PR: of o/r, naming it ("Part of #N") and closing no issue.
xref() {
  update issues.json 'map(if .number == $plan then .xrefs += [{number: $n, body: $body, repo: $repo}] else . end)' \
    --argjson plan "$1" --argjson n "$2" --arg body "${3:-**👷🏼‍♂️[CTO]:** The version. Part of #$1.}" --arg repo "${4:-o/r}"
}
# `pr <issue> <pr> <MERGED|OPEN|CLOSED> <created> <merged|-> <signature: CTO, DEV, QA or ->
# [<repository>]`: a PR that closes the issue, of o/r unless another repository is given.
pr() {
  local body
  case "$6" in
    CTO) body="**👷🏼‍♂️[CTO]:** The change." ;;
    DEV) body="**👨🏼‍💻[DEV]:** The change." ;;
    QA) body="**👩🏼‍🔬[QA]:** The change." ;;
    *) body="The change, unsigned." ;;
  esac
  update issues.json 'map(if .number == $issue then .prs += [{number: $n, state: $state, body: $body, createdAt: $created,
      mergedAt: (if $merged == "-" then null else $merged end), repo: $repo}] else . end)' \
    --argjson issue "$1" --argjson n "$2" --arg state "$3" --arg created "$(iso "$4")" --arg merged "$(iso "$5")" \
    --arg body "$body" --arg repo "${7:-o/r}"
}
# `label <pr> <+|-><in-review|in-progress|approved> <time>`: the PR's status label added or removed;
# `ceo <issue or pr> <+|-> <time>`: needs-ceo added or removed.
label() {
  update timelines.json '.[$n].labels += [{on: ($change[0:1] == "+"), at: $at,
      name: {"in-review": "👀 status:in-review", "in-progress": "🚧 status:in-progress", approved: "✅ status:approved"}[$change[1:]]}]' \
    --arg n "$1" --arg change "$2" --arg at "$(iso "$3")"
}
ceo() {
  update timelines.json '.[$n].labels += [{on: ($change == "+"), at: $at, name: "👨🏻‍💼 needs-ceo"}]' \
    --arg n "$1" --arg change "$2" --arg at "$(iso "$3")"
}
# `stamps <issue or pr> <time>...`: the times of its other events, its commits, comments, reviews,
# references, merge and closing among them.
stamps() {
  local n="$1" at=""
  shift
  for t in "$@"; do at+="\"$(iso "$t")\","; done
  update timelines.json '.[$n].stamps += $at' --arg n "$n" --argjson at "[${at%,}]"
}
# `review <pr> <association> <last line>`: a review by an account of that association, whose last
# line is that one, followed by a newline, as GitHub stores every review (QA's finding on PR #577).
review() {
  update timelines.json '.[$n].reviews += [{assoc: $assoc, body: $body}]' --arg n "$1" --arg assoc "$2" \
    --arg body "$(lines "**👩🏼‍🔬[QA]:** ✅ The review." "" "$3")"$'\n'
}
# `comment <pr> <association> <first line>` and `inline <pr> <association> <top|reply> <first
# line>`: a comment on the PR, or an inline one, opening a thread or replying in one.
comment() {
  update timelines.json '.[$n].comments += [{assoc: $assoc, body: $body}]' --arg n "$1" --arg assoc "$2" \
    --arg body "$(lines "$3" "" "The detail.")"
}
inline() {
  update timelines.json '.[$n].inline += [{assoc: $assoc, reply: ($where == "reply"), body: $body}]' --arg n "$1" --arg assoc "$2" \
    --arg where "$3" --arg body "$(lines "$4" "The detail.")"
}
# `turns <session> <end>/<milliseconds>...`: a session's turns, each a prompt and the record that
# ends it at that time and gives its length, as Claude Code writes them in the transcript of the
# session, $sessions/<session>.jsonl, which first names the session <session>:r when it has no line
# yet, as CTO:r for the CTO.
turns() {
  local session="$1" file="$sessions/$1.jsonl" turn
  shift
  mkdir -p "$sessions"
  [ -s "$file" ] || printf '{"type":"agent-name","agentName":"%s:r","sessionId":"s"}\n' "$session" > "$file"
  for turn in "$@"; do
    printf '{"type":"user","message":{"role":"user","content":"a prompt"},"timestamp":"%s"}\n' "$(iso "${turn%/*}")" >> "$file"
    printf '{"parentUuid":"p","type":"system","subtype":"turn_duration","durationMs":%s,"timestamp":"%s","isMeta":false}\n' \
      "${turn#*/}" "$(iso "${turn%/*}")" >> "$file"
  done
}
# `loose <session> <start>/<last>...`: turns that Claude Code left without their record
# (agent-squad #589), each a prompt at its start and an answer at its last entry.
loose() {
  local session="$1" turn
  shift
  for turn in "$@"; do
    printf '{"type":"user","message":{"role":"user","content":"a prompt"},"timestamp":"%s"}\n{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"an answer"}]},"timestamp":"%s"}\n' \
      "$(iso "${turn%/*}")" "$(iso "${turn#*/}")" >> "$sessions/$session.jsonl"
  done
}
# `session <session> <agent-name|custom-title> <name>`: a line of the session's transcript that
# names it, as Claude Code writes one each time a session is named or renamed.
session() {
  mkdir -p "$sessions"
  jq -nc --arg type "$2" --arg name "$3" '{type: $type, sessionId: "s"}
    + if $type == "agent-name" then {agentName: $name} else {customTitle: $name} end' >> "$sessions/$1.jsonl"
}
# `note <issue> <id> <association> <body>`: a comment on an issue, as a plan issue's.
note() {
  update comments.json '. + [{issue: $n, id: $id, assoc: $assoc, body: $body, html_url: "https://github.com/o/r/issues/\($n)#issuecomment-\($id)"}]' \
    --argjson n "$1" --argjson id "$2" --arg assoc "$3" --arg body "$4"
}
# `expect <name>` writes the expected output from its input, into $lab/<name>.
expect() { cat > "$lab/$1"; }

header='| | Issue | PR | Author | Before the PR | In review | Changes requested | Approved | Total | Effort | Wall-clock | Rounds | Sent back | Findings |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|'
active='Times count only while the squad was active on GitHub: a gap of more than 45 min with no activity is left out, and a wait for the CEO counts. Effort is the working time of whoever owned each step. Wall-clock is the clock from start to end.'
work="Work of the agents (Claude Code's turns on this machine):"
none="- Effort: no transcript of this project's Claude Code sessions is on this machine, so Effort and the work of the agents have no data."

echo "check-timeline: the tables" >&2
# 1. v76, rebuilt from its own events: its plan issue, #564, and its five issues, each closed by its
#    PR, with their status labels, reviews and findings as GitHub recorded them, and the comments
#    and replies that are no findings; the plan's version PR, #571; every other event of each, the
#    tag, and the turns of the three sessions around the release. It gives #582's table of v76,
#    computed by hand.
v76() {
  world
  milestone 61 closed 22:35:04 "v76 — a plan's own steps are the project's checklist; two races in the watch and the plan"
  tag v76 22:34:00 && tag v7 21:00:00 && tag v760 23:00:00
  issue 61 564 closed CTO - plan && xref 564 571
  issue 61 560 closed DEV 20:04:55 && pr 560 570 MERGED 20:24:56 20:58:04 DEV
  issue 61 561 closed DEV 19:56:48 && pr 561 569 MERGED 20:02:55 20:26:54 DEV
  issue 61 562 closed DEV 19:44:00 && pr 562 566 MERGED 19:55:32 20:07:39 DEV
  issue 61 563 closed CTO 19:43:20 && pr 563 565 MERGED 19:47:12 19:56:37 CTO
  issue 61 567 closed CTO 19:57:09 && pr 567 568 MERGED 19:59:04 20:08:40 CTO
  label 565 +in-review 19:47:15 && label 565 +approved 19:54:51 && label 565 -in-review 19:54:51
  review 565 OWNER "QA-VERDICT: APPROVED"
  comment 565 OWNER '**👩🏼‍🔬[QA]:** ✅ State: approved `df146f3` with 2 P3s.'
  inline 565 OWNER top "**👩🏼‍🔬[QA]:** ⚠️ [P3] The table's description now"
  inline 565 OWNER top "**👩🏼‍🔬[QA]:** ⚠️ [P3] A plan can now hold several"
  inline 565 OWNER reply "**👷🏼‍♂️[CTO]:** ⏳ Deferred to #567, in v76."
  inline 565 OWNER reply "**👷🏼‍♂️[CTO]:** ⏳ Deferred to #567, in v76."
  label 566 +in-review 19:58:53 && label 566 -in-review 20:06:11 && label 566 +approved 20:06:11
  review 566 OWNER "QA-VERDICT: APPROVED"
  comment 566 OWNER '**👩🏼‍🔬[QA]:** ✅ State: approved `df48c8e`, no findings.'
  label 568 +in-review 19:59:08 && label 568 -in-review 20:07:40 && label 568 +approved 20:07:40
  review 568 OWNER "QA-VERDICT: APPROVED"
  label 569 +in-review 20:06:27 && label 569 -in-review 20:12:38 && label 569 +approved 20:12:38
  label 569 +in-review 20:24:23 && label 569 -approved 20:24:23 && label 569 -in-review 20:25:58 && label 569 +approved 20:25:59
  review 569 OWNER "QA-VERDICT: APPROVED" && review 569 OWNER "" && review 569 OWNER "QA-VERDICT: APPROVED"
  inline 569 OWNER top "**👩🏼‍🔬[QA]:** ⚠️ [P3] The rewrap left this line at 129 columns."
  inline 569 OWNER reply '**👨🏼‍💻[DEV]:** ✅ Fixed in `95b61bc`, rewrapped.'
  label 570 +in-review 20:28:02 && label 570 +in-progress 20:38:29 && label 570 -in-review 20:38:29
  label 570 -in-progress 20:46:49 && label 570 +in-review 20:46:49 && label 570 -in-review 20:50:27 && label 570 +approved 20:50:27
  label 570 +in-review 20:55:45 && label 570 -approved 20:55:45 && label 570 -in-review 20:57:18 && label 570 +approved 20:57:18
  review 570 OWNER "QA-VERDICT: CHANGES-REQUESTED" && review 570 OWNER "" && review 570 OWNER "QA-VERDICT: APPROVED"
  review 570 OWNER "" && review 570 OWNER "QA-VERDICT: APPROVED"
  comment 570 OWNER '**👩🏼‍🔬[QA]:** ✅ State: approved `e811d22`, every thread resolved.'
  inline 570 OWNER top "**👩🏼‍🔬[QA]:** ❌ [P2] claims: yes. Claim 2 fails for a fence."
  inline 570 OWNER reply '**👨🏼‍💻[DEV]:** ✅ Fixed in `1536b56` with your change.'
  inline 570 OWNER top "**👩🏼‍🔬[QA]:** ⚠️ [P3] This line runs to 133 columns."
  inline 570 OWNER reply '**👨🏼‍💻[DEV]:** ✅ Fixed in `e811d22` with your rewrap.'
  DAY=2026-11-07 ceo 560 + 07:04:25
  DAY=2026-11-13 ceo 560 - 19:42:36
  DAY=2026-11-13 stamps 560 19:41:55 19:42:19 19:42:34 19:42:47 19:43:01 19:47:13 19:55:52 \
    19:56:39 19:59:06 20:05:07 20:08:42 20:24:58 20:27:50 20:27:50 20:58:07 20:58:18 20:58:29 \
    21:01:26 21:13:00
  DAY=2026-11-13 stamps 561 19:23:53 19:23:53 19:23:53 19:41:58 19:42:35 19:42:47 19:43:02 \
    19:56:58 20:02:56 20:06:14 20:06:14 20:26:56 20:27:08 20:27:19 21:01:26 21:13:02
  DAY=2026-11-13 stamps 562 19:23:55 19:23:55 19:23:56 19:42:00 19:42:35 19:42:47 19:43:05 \
    19:44:10 19:44:53 19:45:13 19:55:33 19:55:40 19:58:41 19:58:41 20:07:41 20:07:52 20:08:07 \
    21:01:26 21:13:03
  DAY=2026-11-13 stamps 563 19:42:18 19:42:20 19:42:20 19:42:21 19:42:33 19:42:47 19:43:06 \
    19:43:32 19:47:13 19:47:27 19:47:27 19:49:47 19:56:39 19:56:45 20:24:58 20:58:07 21:01:26 \
    21:13:01
  DAY=2026-11-13 stamps 567 19:55:51 19:55:53 19:55:53 19:55:53 19:56:54 19:56:56 19:57:20 \
    19:59:06 19:59:20 19:59:20 20:01:16 20:08:41 20:08:48 20:24:58 20:58:07 21:01:26 21:08:53 \
    21:13:01
  DAY=2026-11-13 ceo 564 + 21:13:20
  DAY=2026-11-13 ceo 564 - 22:33:52
  DAY=2026-11-13 stamps 564 19:42:46 19:42:47 19:42:47 19:42:48 19:42:48 19:43:01 19:43:02 \
    19:43:05 19:43:06 19:47:13 19:55:33 19:56:39 19:56:56 19:59:06 20:02:56 20:07:42 20:08:42 \
    20:09:06 20:24:58 20:26:56 20:58:06 21:01:26 21:03:51 21:13:00 21:13:18 21:13:39 22:33:49
  DAY=2026-11-13 stamps 570 20:19:47 20:21:42 20:22:50 20:25:11 20:26:10 20:28:37 20:38:25 \
    20:38:26 20:42:26 20:44:12 20:50:15 20:50:16 20:51:36 20:53:42 20:57:15 20:58:04 20:58:05 \
    20:58:11 21:01:26 21:13:00
  DAY=2026-11-13 stamps 569 20:01:22 20:03:04 20:05:06 20:08:29 20:12:35 20:12:35 20:20:07 \
    20:21:33 20:25:46 20:26:54 20:26:54 20:27:01 20:50:17 21:01:26 21:13:02
  DAY=2026-11-13 stamps 566 19:53:50 19:55:41 19:56:54 19:56:59 19:59:26 20:06:08 20:07:39 \
    20:07:39 20:07:45 20:25:47 21:01:26 21:13:03
  DAY=2026-11-13 stamps 565 19:45:31 19:47:25 19:49:48 19:50:12 19:54:41 19:54:41 19:54:41 \
    19:55:52 19:55:52 19:55:54 19:56:37 19:56:37 19:56:43 19:59:06 20:06:09 20:08:42 21:01:26 \
    21:08:54 21:13:01
  DAY=2026-11-13 stamps 568 19:57:30 19:59:18 20:01:17 20:07:06 20:07:29 20:08:40 20:08:40 \
    20:08:46 20:12:51 20:24:58 20:58:08 21:01:26 21:13:02
  DAY=2026-11-13 label 571 +in-review 21:01:28
  DAY=2026-11-13 label 571 +approved 21:06:45
  DAY=2026-11-13 label 571 -in-review 21:06:45
  DAY=2026-11-13 label 571 -approved 21:09:06
  DAY=2026-11-13 label 571 +in-review 21:09:06
  DAY=2026-11-13 label 571 -in-review 21:12:12
  DAY=2026-11-13 label 571 +approved 21:12:13
  DAY=2026-11-13 stamps 571 20:59:42 21:01:37 21:04:15 21:06:42 21:06:42 21:07:29 21:09:03 \
    21:12:09 21:12:58 21:12:58 21:13:04
  DAY=2026-11-13 turns DEV 20:25:22.152/2530392 20:27:29.176/60558 20:28:16.239/39813 \
    20:28:24.830/2275 20:44:29.576/337559 20:47:06.163/24346 20:47:13.471/1867 20:53:57.286/190065 \
    20:56:06.503/29889 20:56:16.076/2243 20:58:45.510/61425 22:35:34.739/14453
  DAY=2026-11-13 turns QA 19:43:28.520/16591 19:44:03.007/10017 19:55:36.053/349788 \
    19:56:30.524/31735 19:57:24.902/17576 20:13:25.270/851288 20:26:33.816/113896 \
    20:38:58.860/645913 20:50:51.474/227837 20:57:47.560/105424 21:07:16.537/206270 \
    21:12:40.299/58099 22:38:02.860/162785
  DAY=2026-11-13 turns CTO 19:24:05.874/54849 19:43:41.616/159500 19:50:02.441/380814 \
    19:56:02.872/35186 20:01:21.012/299293 20:01:28.975/3131 20:09:14.369/65698 20:17:29.593/32263 \
    20:27:39.703/15332 20:47:30.348/32689 21:04:07.755/329375 21:04:13.906/6144 \
    21:11:48.735/278577 21:11:57.103/4675 21:13:53.111/76864 21:17:27.155/30301 21:47:32.718/35726 \
    22:17:34.986/37751 22:30:57.550/12266 22:32:26.182/13634 22:35:35.783/118311 22:35:37.822/2021 \
    22:38:07.150/10639
}
expect v76 <<EOF
**[v76 — a plan's own steps are the project's checklist; two races in the watch and the plan](https://github.com/o/r/milestone/61)** · 5 of 5 issues closed · as of 2026-11-25 22:00

$header
| 1 | #560 | #570 | DEV | 20 min | 15 min | 8 min | 6 min | 53 min | 38 min | 53 min | 3 | 1 | P2 1 · P3 1 |
| 2 | #561 | #569 | DEV | 6 min | 7 min | 0 min | 12 min | 30 min | 19 min | 30 min | 2 | 0 | P3 1 |
| 3 | #562 | #566 | DEV | 11 min | 7 min | 0 min | 1 min | 23 min | 15 min | 23 min | 1 | 0 | — |
| 4 | #563 | #565 | CTO | 3 min | 7 min | 0 min | 1 min | 13 min | 10 min | 13 min | 1 | 0 | P3 2 |
| 5 | #567 | #568 | CTO | 1 min | 8 min | 0 min | 1 min | 11 min | 7 min | 11 min | 1 | 0 | — |
| | **Total** | | | 41 min | 44 min | 8 min | 21 min | 2 h 10 min | 1 h 29 min | 2 h 10 min | 8 | 1 | P2 1 · P3 4 |

$active
$work CTO 28 min · DEV 54 min · QA 43 min = 2 h 5 min, 1 h 29 min of it on the issues.
EOF
now="$(jq -nr '"2026-11-25T22:00:00Z" | fromdateiso8601')"
v76
run v76
check "v76 by its first word: #582's table, computed by hand from the same events and turns" same "$lab/v76"
run "v76 — a plan's own steps are the project's checklist; two races in the watch and the plan"
check "v76 by its whole title: the same table" same "$lab/v76"
crlf run v76
check "v76 with a jq that ends its lines with CRLF: the same table" same "$lab/v76"
check "a run writes nothing to GitHub, and reads each item's timeline once, each PR's inline comments once, and the tag" \
  bash -c '! grep -qE -- "-X|POST|PATCH|DELETE|edit" "$1" && [ "$(grep -c "/timeline" "$1")" -eq 12 ] \
    && [ "$(grep -c "/comments" "$1")" -eq 6 ] && [ "$(grep -c "/git/" "$1")" -eq 2 ]' _ "$CALLS"

# 2. v77, the same: two issues, a night between their reviews, the plan's version PR, #578, a wait
#    for the CEO on the plan issue, after the merges, and one on #574 before it started; QA's
#    review of PR #576, a turn that Claude Code left without its record, counts (agent-squad
#    #589). The plan
#    issue is also referenced by a PR that closes an issue, one of another repository and one that
#    names another plan, none of them a version PR.
v77() {
  world
  milestone 62 closed 2026-11-26T10:42:46Z "v77 — a release timeline, and timed-out writes looked up before a retry"
  tag v77 2026-11-26T10:39:46Z
  DAY=2026-11-25
  issue 62 575 closed CTO - plan && xref 575 578
  xref 575 576 "**👷🏼‍♂️[CTO]:** The change. Closes #572. Part of #575."
  xref 575 590 "**👷🏼‍♂️[CTO]:** Part of #575, elsewhere." o/other
  xref 575 591 "**👷🏼‍♂️[CTO]:** Part of #57, another plan."
  issue 62 572 closed CTO 21:09:17 && pr 572 576 MERGED 21:14:04 2026-11-26T09:20:49Z CTO
  issue 62 574 closed DEV 21:10:58 && pr 574 577 MERGED 21:45:54 2026-11-26T09:36:23Z DEV
  unset DAY
  review 576 OWNER "QA-VERDICT: CHANGES-REQUESTED" && review 576 OWNER "QA-VERDICT: APPROVED"
  comment 576 OWNER "**👩🏼‍🔬[QA]:** ✅ State: post-merge checks done."
  inline 576 OWNER top "**👩🏼‍🔬[QA]:** ❌ [P2] claims: yes. The lookup can come before the write"
  inline 576 OWNER reply '**👷🏼‍♂️[CTO]:** ✅ Fixed in `53f2636`, your suggestion word for word.'
  review 577 OWNER "QA-VERDICT: APPROVED" && review 577 OWNER "QA-VERDICT: APPROVED"
  comment 577 OWNER '**👩🏼‍🔬[QA]:** ⏳ State: resumed on PR #577 at `18f2640`.'
  comment 577 OWNER "**👩🏼‍🔬[QA]:** ⚠️ [P3] The description has 315 visible words."
  comment 577 OWNER '**👨🏼‍💻[DEV]:** ✅ Answer to your P3 on the budget.'
  inline 577 OWNER top "**👩🏼‍🔬[QA]:** ⚠️ [P3] No fixture has a review body in the shape GitHub"
  inline 577 OWNER top "**👩🏼‍🔬[QA]:** ⚠️ [P3] This jq reads both the timeline and the inline"
  inline 577 OWNER top "**👩🏼‍🔬[QA]:** ⚠️ [P3] The sentence this PR extends names who includes"
  inline 577 OWNER reply '**👨🏼‍💻[DEV]:** ✅ Fixed in `7a909a9` with your change.'
  review 578 OWNER "QA-VERDICT: APPROVED"
  DAY=2026-11-25 stamps 572 21:09:26 21:14:05 21:17:55 21:17:55 21:55:11
  DAY=2026-11-26 stamps 572 09:20:51 09:21:04 09:39:52 09:46:44
  DAY=2026-11-25 ceo 574 + 12:16:33
  DAY=2026-11-25 ceo 574 - 12:23:31
  DAY=2026-11-25 stamps 574 21:11:09 21:45:55 21:52:08 21:52:08
  DAY=2026-11-26 stamps 574 09:29:12 09:36:25 09:36:41 09:39:52 09:46:43
  DAY=2026-11-26 ceo 575 + 09:47:00
  DAY=2026-11-26 ceo 575 - 10:39:29
  DAY=2026-11-25 stamps 575 21:14:05 21:45:55
  DAY=2026-11-26 stamps 575 09:20:52 09:21:53 09:36:26 09:39:52 09:46:42 09:46:58 10:39:15
  DAY=2026-11-25 label 576 +in-review 21:17:41
  DAY=2026-11-25 label 576 +in-progress 21:52:49
  DAY=2026-11-25 label 576 -in-review 21:52:49
  DAY=2026-11-26 label 576 +in-review 09:10:45
  DAY=2026-11-26 label 576 -in-progress 09:10:45
  DAY=2026-11-26 label 576 -in-review 09:20:00
  DAY=2026-11-26 label 576 +approved 09:20:00
  DAY=2026-11-25 stamps 576 21:12:08 21:14:19 21:17:53 21:20:42 21:27:25 21:27:25 21:53:51 \
    21:55:21 21:58:48
  DAY=2026-11-26 stamps 576 09:12:49 09:19:46 09:20:49 09:20:49 09:20:56 09:39:52 09:46:44
  DAY=2026-11-25 label 577 +in-review 21:52:21
  DAY=2026-11-26 label 577 -in-review 09:18:19
  DAY=2026-11-26 label 577 +approved 09:18:19
  DAY=2026-11-26 label 577 -approved 09:33:03
  DAY=2026-11-26 label 577 +in-review 09:33:03
  DAY=2026-11-26 label 577 -in-review 09:35:34
  DAY=2026-11-26 label 577 +approved 09:35:35
  DAY=2026-11-25 stamps 577 21:38:02 21:42:27 21:44:04 21:46:13 21:52:18 21:53:44
  DAY=2026-11-26 stamps 577 09:11:06 09:18:04 09:18:04 09:18:04 09:18:04 09:18:07 09:18:33 \
    09:19:47 09:27:53 09:29:36 09:29:38 09:29:40 09:29:41 09:35:20 09:35:54 09:36:23 09:36:23 \
    09:36:30 09:39:52 09:46:43
  DAY=2026-11-26 label 578 +in-review 09:42:48
  DAY=2026-11-26 label 578 -in-review 09:45:47
  DAY=2026-11-26 label 578 +approved 09:45:47
  DAY=2026-11-26 stamps 578 09:38:00 09:40:19 09:43:36 09:45:44 09:46:41 09:46:41 09:46:47
  DAY=2026-11-25 turns DEV 21:46:21.247/2255336 21:52:51.469/65782 21:53:02.001/10525 \
    21:58:58.259/33814
  DAY=2026-11-26 turns DEV 09:10:49.225/30592 09:12:31.259/18222 09:30:04.533/680081 \
    09:33:21.638/36646 09:33:30.456/4479 09:37:12.535/67941 10:32:43.405/28862 10:40:35.640/5141 \
    10:42:34.400/15028
  DAY=2026-11-25 turns QA 21:09:13.215/27108 22:00:41.890/482064
  DAY=2026-11-25 loose QA 21:18:10.874/21:27:44.308
  DAY=2026-11-26 turns QA 09:20:41.758/622923 09:22:06.598/37752 09:36:10.492/174969 \
    09:42:31.184/38073 09:46:20.941/191786 10:32:55.249/44047 10:41:49.585/78851 \
    10:43:18.416/59262
  DAY=2026-11-25 turns CTO 21:14:27.075/373191 21:18:28.067/64864 21:55:51.244/152860 \
    21:58:49.181/38396 21:59:12.622/19823 22:00:54.440/20815 22:01:01.863/7418
  DAY=2026-11-26 turns CTO 09:11:24.678/79740 09:11:30.323/5008 09:13:27.339/84271 \
    09:22:25.540/115451 09:30:22.255/16427 09:30:27.666/5405 09:33:37.523/32208 \
    09:40:45.731/220259 09:43:15.777/36842 09:43:21.475/4802 09:47:40.114/85971 10:03:40.204/35815 \
    10:32:39.651/44477 10:32:44.060/4395 10:32:53.809/4138 10:33:49.296/12743 10:40:53.844/115119 \
    10:41:19.420/16897 10:42:58.120/74587 10:43:03.318/5189 10:43:17.016/5913 10:44:03.929/23557 \
    10:46:27.409/61287
}
expect v77 <<EOF
**[v77 — a release timeline, and timed-out writes looked up before a retry](https://github.com/o/r/milestone/62)** · 2 of 2 issues closed · as of 2026-11-25 22:00

$header
| 1 | #572 | #576 | CTO | 4 min | 44 min | 5 min | 0 min | 59 min | 25 min | 12 h 11 min | 2 | 1 | P2 1 |
| 2 | #574 | #577 | DEV | 34 min | 16 min | 0 min | 15 min | 1 h 13 min | 1 h 1 min | 12 h 25 min | 2 | 0 | P3 4 |
| | **Total** | | | 38 min | 1 h | 5 min | 15 min | 2 h 12 min | 1 h 26 min | 24 h 36 min | 4 | 1 | P2 1 · P3 4 |

$active
$work CTO 24 min · DEV 53 min · QA 36 min = 1 h 53 min, 1 h 26 min of it on the issues.
EOF
v77
run v77
check "v77 by its first word: #582's table, with the night left out" same "$lab/v77"
check "it reads the version PR's timeline and inline comments, and no other PR that references the plan issue" \
  bash -c 'grep -q "issues/578/timeline" "$1" && grep -q "pulls/578/comments" "$1" && ! grep -qE "/(590|591)/" "$1" \
    && [ "$(grep -c "issues/576/timeline" "$1")" -eq 1 ]' _ "$CALLS"

# 3. The release in progress, chosen by its open plan issue, #575, when no milestone is named:
#    v77, open, with no tag yet, beside v76, closed, and a phase whose issue only quotes the plan's
#    markers. An open PR under review, then being fixed; an issue in progress with no PR; one not
#    started. Its open spans run to the time of the run, but its active time ends at its last
#    event; v76's turns are none of its own.
in_progress() {
  v76
  milestone 62 open - "v77 — a release timeline"
  milestone 63 open - "Phase 2"
  issue 63 590 open CTO - quoted
  DAY=2026-11-25
  issue 62 575 open CTO - plan
  issue 62 572 open CTO 21:00 && pr 572 576 OPEN 21:04 - CTO
  label 576 +in-review 21:05 && label 576 -in-review 21:20 && label 576 +in-progress 21:20
  review 576 OWNER "QA-VERDICT: CHANGES-REQUESTED"
  inline 576 OWNER top "**👩🏼‍🔬[QA]:** ❌ [P1] The span runs past the merge."
  inline 576 OWNER reply "**👷🏼‍♂️[CTO]:** ⏳ [P2] Fixing it."
  issue 62 574 open DEV 21:11
  issue 62 577 open QA -
  unset DAY
}
expect in-progress <<EOF
**[v77 — a release timeline](https://github.com/o/r/milestone/62)** · 0 of 3 issues closed · as of 2026-11-25 21:30

$header
| 1 | #572 | #576 | CTO | 4 min | 15 min | 0 min | 0 min | 20 min | — | 30 min | 1 | 1 | P1 1 |
| 2 | #574 | — | DEV | 9 min | — | — | — | 9 min | — | 19 min | — | — | — |
| 3 | #577 | — | QA | — | — | — | — | — | — | — | — | — | — |
| | **Total** | | | 13 min | 15 min | 0 min | 0 min | 29 min | — | 49 min | 1 | 1 | P1 1 |

$active
$work —.
- #572: PR #576 is not merged yet: its times run to 2026-11-25 21:30.
- #574: no open PR yet: its times run to 2026-11-25 21:30.
- #577: not started yet.
- Effort: no turn of this project's Claude Code sessions on this machine falls between 2026-11-25 21:00 and 2026-11-25 21:30, as when Claude Code has removed old transcripts, so Effort and the work of the agents have no data.
EOF
now="$(jq -nr '"2026-11-25T21:30:00Z" | fromdateiso8601')"
in_progress
run
check "no milestone named: the release in progress, its open spans run to the time of the run, its activity to its last event" \
  same "$lab/in-progress"
crlf run
check "the release in progress with a jq that ends its lines with CRLF: the same table" same "$lab/in-progress"
#    Two plans open: each milestone's table, a blank line between, by number; a plan issue with no
#    milestone has none, and a milestone whose issues never went in progress has no window.
update issues.json 'map(if .number == 590 then .body = $plan else . end)' --arg plan "$(lines "<!-- squad-plan:start -->" "<!-- squad-plan:end -->")"
issue - 591 open CTO - plan
expect two <<EOF
$(cat "$lab/in-progress")

**[Phase 2](https://github.com/o/r/milestone/63)** · 0 of 0 issues closed · as of 2026-11-25 21:30

$header
| | **Total** | | | — | — | — | — | — | — | — | — | — | — |

$active
$work —.
- Effort: no issue went in progress, so the work of the agents has no window, and Effort no data.
EOF
run
check "two plan issues open: both milestones, by number, the one with no issue but its plan issue empty" same "$lab/two"

# 4. No plan issue open: the milestone closed last, by when it closed, not by its number, here v80
#    over v81; an open milestone with no plan issue is not in progress. Its activity spans two
#    days, and leaves the night out. Its rows hold the edge cases:
#    - #1: closed, never in progress, with no PR, and #6 the same with no owner either;
#    - #2: its PR opened before the in-progress label, and never labelled itself;
#    - #3: a night; label events out of order, the approved label kept after the merge; a closed
#      PR, two merged ones, the later unsigned, one of another repository merged later still, and an
#      open one; the reviews and the comments of outside accounts, a verdict that is not the last
#      line, a priority tag that does not open its line, an inline reply, and the findings of DEV
#      and of a signature without bold;
#    - #4: open, though its PR was merged, its approved label removed after the merge, its review's
#      lines ending with CRLF;
#    - #5: open and in progress, its one PR closed unmerged;
#    - #7: two open PRs, the later of which stands for it, never labelled.
#    No transcript is there.
world
milestone 70 closed 2026-11-20T10:00:00Z "v80 — closed last"
milestone 71 closed 2026-11-13T10:00:00Z "v81 — closed first"
milestone 72 open - "v82 — open, with no plan"
issue 71 700 closed DEV 09:00 && pr 700 701 MERGED 09:10 09:20 DEV && stamps 700 09:10 09:20
issue 72 710 open DEV 09:00
issue 70 1 closed CTO -
stamps 1 2026-11-12T17:30:00Z 2026-11-12T18:15:00Z 2026-11-12T19:00:00Z 2026-11-12T19:30:00Z 07:30 08:15 09:00 09:45 10:30 \
  11:15 12:00
issue 70 2 closed DEV 09:00 && pr 2 20 MERGED 08:50 10:00 DEV
issue 70 3 closed DEV 2026-11-12T18:00:00Z && relabel 3 08:00
pr 3 29 MERGED 2026-11-12T18:05:00Z 2026-11-12T19:00:00Z DEV && pr 3 30 CLOSED 2026-11-12T18:10:00Z - DEV
pr 3 31 MERGED 2026-11-12T18:30:00Z 09:03 -
pr 3 32 MERGED 2026-11-12T18:20:00Z 09:30 DEV o/other && pr 3 33 OPEN 08:40 - DEV
label 31 -in-review 2026-11-12T18:31:00Z && label 31 +in-review 2026-11-12T18:31:00Z
label 31 +in-review 2026-11-12T18:35:00Z && label 31 -in-review 08:00 && label 31 +approved 08:00
label 30 +in-review 2026-11-12T18:11:00Z
review 31 OWNER "QA-VERDICT: APPROVED" && review 31 MEMBER "QA-VERDICT: CHANGES-REQUESTED"
review 31 COLLABORATOR "QA-VERDICT: APPROVED" && review 31 CONTRIBUTOR "QA-VERDICT: APPROVED"
review 31 NONE "QA-VERDICT: CHANGES-REQUESTED" && review 31 OWNER "QA-VERDICT: APPROVED, as the line above says"
update timelines.json '.["31"].reviews += [{assoc: "OWNER", body: "QA-VERDICT: APPROVED\n\nA line after the verdict."}]'
comment 31 OWNER "**👩🏼‍🔬[QA]:** ⚠️ [P2] A body-only finding."
comment 31 OWNER "👩🏼‍🔬[QA]: ⚠️ [P2] A finding signed without bold, as before v40."
comment 31 NONE "**👩🏼‍🔬[QA]:** ⚠️ [P1] From an outside account."
comment 31 OWNER "**👩🏼‍🔬[QA]:** ✅ State: approved, and the [P3] is deferred."
inline 31 OWNER top "**👩🏼‍🔬[QA]:** [P3] A finding with no status emoji."
inline 31 OWNER top "**👨🏼‍💻[DEV]:** ❌ [P1] DEV reviews a PR that QA authors."
inline 31 OWNER reply "**👩🏼‍🔬[QA]:** ⚠️ [P1] A reply is no finding."
inline 31 FIRST_TIME_CONTRIBUTOR top "**👩🏼‍🔬[QA]:** ⚠️ [P1] From an outside account."
issue 70 4 open CTO 10:00 && pr 4 40 MERGED 10:05 10:20 CTO
label 40 +in-review 10:06 && label 40 -in-review 10:16 && label 40 +approved 10:16 && label 40 -approved 10:25
CRLF=1 review 40 OWNER "QA-VERDICT: APPROVED"
issue 70 5 open DEV 11:00 && pr 5 50 CLOSED 11:10 - DEV
issue 70 6 closed - -
issue 70 7 open DEV 11:30 && pr 7 72 OPEN 11:45 - DEV && pr 7 71 OPEN 11:40 - CTO
expect closed <<EOF
**[v80 — closed last](https://github.com/o/r/milestone/70)** · 4 of 7 issues closed · as of 2026-11-13 12:00

$header
| 1 | #1 | — | CTO | — | — | — | — | — | — | — | — | — | — |
| 2 | #2 | #20 | DEV | — | — | — | — | 1 h | — | 1 h | 0 | 0 | — |
| 3 | #3 | #31 | DEV | 30 min | 1 h 29 min | 0 min | 1 h 3 min | 3 h 3 min | — | 15 h 3 min | 3 | 1 | P1 1 · P2 2 · P3 1 |
| 4 | #4 | #40 | CTO | 5 min | 10 min | 0 min | 4 min | 20 min | — | 20 min | 1 | 0 | — |
| 5 | #5 | — | DEV | 1 h | — | — | — | 1 h | — | 1 h | — | — | — |
| 6 | #6 | — | — | — | — | — | — | — | — | — | — | — | — |
| 7 | #7 | #72 | DEV | 15 min | — | — | — | 30 min | — | 30 min | 0 | 0 | — |
| | **Total** | | | 1 h 50 min | 1 h 39 min | 0 min | 1 h 7 min | 5 h 53 min | — | 17 h 53 min | 4 | 1 | P1 1 · P2 2 · P3 1 |

$active
$work —.
- #1: never labelled in progress, so Before the PR, Total and Wall-clock have no start.
- #1: closed with no merged PR, so the PR's columns have no data.
- #2: labelled in progress only after PR #20 was opened, so Before the PR has no span.
- #2: PR #20 never carried a status label, so its three label columns have no data.
- #5: no open PR yet: its times run to 2026-11-13 12:00.
- #6: never labelled in progress, so Before the PR, Total and Wall-clock have no start.
- #6: closed with no merged PR, so the PR's columns have no data.
- #7: PR #72 is not merged yet: its times run to 2026-11-13 12:00.
- #7: PR #72 never carried a status label, so its three label columns have no data.
$none
EOF
now="$(jq -nr '"2026-11-13T12:00:00Z" | fromdateiso8601')"
run
check "no plan issue open: the milestone closed last, with each edge case's cells and notes, and the night left out" same "$lab/closed"
crlf run
check "the milestone closed last with a jq that ends its lines with CRLF: the same table" same "$lab/closed"
run "v81 — closed first"
check "a milestone named by its whole title, though another closed after it" \
  bash -c '[ "$1" -eq 0 ] && grep -qF "**[v81 — closed first](https://github.com/o/r/milestone/71)** · 1 of 1 issues closed" <<<"$2" \
    && grep -qxF "| 1 | #700 | #701 | DEV | 10 min | — | — | — | 20 min | — | 20 min | 0 | 0 | — |" <<<"$2"' _ "$code" "$out"

echo "check-timeline: the effort" >&2
# 5. v90, built for its effort, all of its time active, its tag before its milestone's closing:
#    - #1: DEV's PR, reviewed twice by QA, with changes asked between;
#    - #2: QA's PR, which DEV reviews;
#    - #3: the CTO's PR, under review through a wait for the CEO of an hour, with no other event;
#      a wait on the plan issue begins between two events.
#    The turns: DEV's first one, which owns #1's first step, then nothing; its second one, in a
#    session named "r:DEV", owns #2's review, then shares the time with #1's changes; QA's first
#    one owns #2's first step, then shares it with #1's review; a turn of the CTO's that starts
#    before the window, and one of QA's that ends after the tag. A fork's copy of DEV's first turn,
#    which counts once; a session renamed QA from CTO, whose turns are QA's; a session with no
#    role; a line that is not JSON.
effort() {
  world
  milestone 91 closed 13:00 "v90 — effort"
  tag v90 12:50 && tag v900 12:00
  issue 91 9 closed CTO - plan && ceo 9 + 12:35
  issue 91 1 closed DEV 10:00 && pr 1 11 MERGED 10:10 11:00 DEV
  issue 91 2 closed QA 10:05 && pr 2 21 MERGED 10:20 10:45 QA
  issue 91 3 closed CTO 11:20 && pr 3 31 MERGED 11:25 12:40 CTO
  label 11 +in-review 10:10 && label 11 -in-review 10:30 && label 11 +in-progress 10:30
  label 11 -in-progress 10:40 && label 11 +in-review 10:40 && label 11 -in-review 10:50 && label 11 +approved 10:50
  label 21 +in-review 10:20 && label 21 -in-review 10:35 && label 21 +approved 10:35
  label 31 +in-review 11:25 && ceo 3 + 11:30 && ceo 3 - 12:30
  stamps 1 09:50 10:00 10:10 10:20 10:30 10:40 10:50 11:00 && stamps 21 10:45 && stamps 31 12:40
  turns DEV 10:12/720000
  session dev2 custom-title "r:DEV" && turns dev2 10:35/780000
  session fork agent-name "DEV:r" && turns fork 10:12/720000
  session qa agent-name "CTO:r" && turns qa 10:17/720000 11:43/180000 13:30/2700000 && session qa agent-name "QA:r"
  turns CTO 10:30/5400000 11:24/240000
  session other agent-name "pc486-3f" && turns other 10:30/600000
  printf '%s\n' '{"type":"system","subtype":"turn_duration","durationMs":60000,"timestamp":"2026-11-13T10:5' >> "$sessions/CTO.jsonl"
}
expect effort <<EOF
**[v90 — effort](https://github.com/o/r/milestone/91)** · 3 of 3 issues closed · as of 2026-11-13 14:00

$header
| 1 | #1 | #11 | DEV | 10 min | 30 min | 10 min | 10 min | 1 h | 16 min | 1 h | 0 | 0 | — |
| 2 | #2 | #21 | QA | 15 min | 15 min | 0 min | 10 min | 40 min | 19 min | 40 min | 0 | 0 | — |
| 3 | #3 | #31 | CTO | 5 min | 1 h 15 min | 0 min | 0 min | 1 h 20 min | 7 min | 1 h 20 min | 0 | 0 | — |
| | **Total** | | | 30 min | 2 h | 10 min | 20 min | 3 h | 42 min | 3 h | 0 | 0 | — |

$active
$work CTO 34 min · DEV 25 min · QA 20 min = 1 h 19 min, 42 min of it on the issues.
EOF
now="$(jq -nr '"2026-11-13T14:00:00Z" | fromdateiso8601')"
effort
run v90
check "v90: each step's owner, the time a role shares split evenly, the wait for the CEO active, the turns cut at the window" \
  same "$lab/effort"
#    Events count from 45 min before the first in-progress label to the end of the release: a PR
#    of an issue that never went in progress, labelled before that, is active only from its first
#    event in that time; an issue still open after the tag, only up to the tag.
issue 91 4 closed DEV - && pr 4 41 MERGED 08:55 09:40 DEV && label 41 +in-review 09:00 && stamps 41 09:00 09:10 09:25
issue 91 5 open DEV 12:00 && stamps 5 13:00 13:20
run v90
check "events from 45 min before the first in-progress label: a PR labelled before then is active from its first event after it" \
  bash -c '[ "$1" -eq 0 ] && grep -qxF "| 4 | #4 | #41 | DEV | — | 15 min | 0 min | 0 min | — | 0 min | — | 0 | 0 | — |" <<<"$2"' _ "$code" "$out"
check "events up to the end of the release: an issue still open after the tag is active up to it" \
  bash -c '[ "$1" -eq 0 ] && grep -qxF "| 5 | #5 | — | DEV | 50 min | — | — | — | 50 min | 0 min | 2 h | — | — | — |" <<<"$2"' _ "$code" "$out"
#    Without the wait for the CEO, the hour with no event is left out, and a gap of exactly 45 min
#    is not.
effort && update timelines.json '.["3"].labels = []' && stamps 3 11:30 12:30
run v90
check "a gap of an hour with no event and no wait for the CEO is left out" \
  bash -c '[ "$1" -eq 0 ] && grep -qxF "| 3 | #3 | #31 | CTO | 5 min | 15 min | 0 min | 0 min | 20 min | 7 min | 1 h 20 min | 0 | 0 | — |" <<<"$2"' _ "$code" "$out"
stamps 31 11:45
run v90
check "a gap of exactly 45 min is active" \
  bash -c '[ "$1" -eq 0 ] && grep -qxF "| 3 | #3 | #31 | CTO | 5 min | 1 h 15 min | 0 min | 0 min | 1 h 20 min | 7 min | 1 h 20 min | 0 | 0 | — |" <<<"$2"' _ "$code" "$out"
#    One of 45 min and 1 s is not (QA's finding on PR #588).
effort && update timelines.json '.["3"].labels = []' && stamps 3 11:30 12:30 && stamps 31 11:44:59
run v90
check "a gap of 45 min and 1 s is left out" \
  bash -c '[ "$1" -eq 0 ] && grep -qxF "| 3 | #3 | #31 | CTO | 5 min | 29 min | 0 min | 0 min | 34 min | 7 min | 1 h 20 min | 0 | 0 | — |" <<<"$2"' _ "$code" "$out"
effort
#    A tag that only points at a commit has no time: the milestone's closing ends the release, and
#    QA's last turn runs to it.
tag v90 -
run v90
check "a tag with no time of its own: the release ends at the milestone's closing" \
  says "$work CTO 34 min · DEV 25 min · QA 30 min = 1 h 29 min, 42 min of it on the issues."
#    A turn that Claude Code left without its record counts from its prompt to its last answer
#    (agent-squad #589): here one of QA's cut short between two recorded ones, during #3's review,
#    its last entry its latest answer, not the attachment after it, though that holds a user's
#    entry, and a session that ends on such a turn. A tool's result starts no turn; a prompt with no
#    answer counts nothing; a prompt within a recorded turn, or one queued before it, adds nothing
#    to it; a side chain's entries are not the session's.
effort
printf '%s\n' '{"type":"agent-name","agentName":"QA:r"}' \
  '{"type":"user","message":{"content":"a prompt"},"timestamp":"2026-11-13T12:00:00.000Z"}' \
  '{"type":"assistant","message":{"content":[]},"timestamp":"2026-11-13T12:01:00.000Z"}' \
  '{"type":"system","subtype":"turn_duration","durationMs":120000,"timestamp":"2026-11-13T12:02:00.000Z"}' \
  '{"type":"user","message":{"content":[{"type":"text","text":"another session'"'"'s message"}]},"isMeta":true,"timestamp":"2026-11-13T12:03:00.000Z"}' \
  '{"type":"assistant","message":{"content":[]},"timestamp":"2026-11-13T12:05:30.000Z"}' \
  '{"type":"user","message":{"content":[{"type":"tool_result","content":"done"}]},"timestamp":"2026-11-13T12:04:00.000Z"}' \
  '{"type":"attachment","attachment":{"type":"queued_command","prompt":{"type":"user"}},"timestamp":"2026-11-13T12:06:45.000Z"}' \
  '{"type":"user","message":{"content":"<task-notification>done</task-notification>"},"timestamp":"2026-11-13T12:07:00.000Z"}' \
  '{"type":"system","subtype":"turn_duration","durationMs":60000,"timestamp":"2026-11-13T12:08:00.000Z"}' \
  '{"type":"user","message":{"content":"a prompt"},"timestamp":"2026-11-13T12:10:00.000Z"}' \
  '{"type":"assistant","message":{"content":[]},"timestamp":"2026-11-13T12:11:00.000Z"}' \
  '{"type":"user","message":{"content":"<system-reminder>within the turn</system-reminder>"},"isMeta":true,"timestamp":"2026-11-13T12:12:00.000Z"}' \
  '{"type":"assistant","message":{"content":[]},"timestamp":"2026-11-13T12:13:00.000Z"}' \
  '{"type":"system","subtype":"turn_duration","durationMs":240000,"timestamp":"2026-11-13T12:14:00.000Z"}' \
  '{"type":"user","message":{"content":"a prompt queued a minute before its turn"},"timestamp":"2026-11-13T12:15:00.000Z"}' \
  '{"type":"assistant","message":{"content":[]},"timestamp":"2026-11-13T12:17:30.000Z"}' \
  '{"type":"system","subtype":"turn_duration","durationMs":120000,"timestamp":"2026-11-13T12:18:00.000Z"}' \
  '{"type":"user","message":{"content":"a side chain'"'"'s prompt"},"isSidechain":true,"timestamp":"2026-11-13T12:20:00.000Z"}' \
  '{"type":"assistant","message":{"content":[]},"isSidechain":true,"timestamp":"2026-11-13T12:25:00.000Z"}' \
  '{"type":"user","message":{"content":"a prompt with no answer"},"timestamp":"2026-11-13T12:28:00.000Z"}' \
  '{"type":"user","message":{"content":"a prompt"},"timestamp":"2026-11-13T12:30:00.000Z"}' \
  '{"type":"assistant","message":{"content":[]},"timestamp":"2026-11-13T12:31:00.000Z"}' > "$sessions/qa2.jsonl"
run v90
check "a turn left without its record counts from its prompt to its last answer, between two recorded ones" \
  bash -c '[ "$1" -eq 0 ] && grep -qxF "| 3 | #3 | #31 | CTO | 5 min | 1 h 15 min | 0 min | 0 min | 1 h 20 min | 19 min | 1 h 20 min | 0 | 0 | — |" <<<"$2" \
    && grep -qxF "$3 CTO 34 min · DEV 25 min · QA 32 min = 1 h 31 min, 54 min of it on the issues." <<<"$2"' _ "$code" "$out" "$work"
tag v90 -
#    No turn in the window: Effort and the work line have no data, and a note says between when.
rm -rf "$CLAUDE_CONFIG_DIR" && turns QA 2026-11-12T10:00:00Z/60000
run v90
check "no turn in the window: Effort shows —, never 0, and a note says so" \
  bash -c '[ "$1" -eq 0 ] && grep -qxF "| | **Total** | | | 30 min | 2 h | 10 min | 20 min | 3 h | — | 3 h | 0 | 0 | — |" <<<"$2" \
    && grep -qxF "$3 —." <<<"$2" && [ "$(tail -n 1 <<<"$2")" = "$4" ]' _ "$code" "$out" "$work" \
  "- Effort: no turn of this project's Claude Code sessions on this machine falls between 2026-11-13 10:00 and 2026-11-13 13:00, as when Claude Code has removed old transcripts, so Effort and the work of the agents have no data."
#    A transcript that cannot be read: Effort has no data rather than less than it was.
effort && chmod 000 "$sessions/qa.jsonl"
run v90
check "a transcript that cannot be read: Effort shows —, and a note names it" \
  bash -c '[ "$1" -eq 0 ] && grep -qxF "$3 —." <<<"$2" && [ "$(tail -n 1 <<<"$2")" = "$4" ]' _ "$code" "$out" "$work" \
  "- Effort: the transcript $sessions/qa.jsonl cannot be read, so Effort and the work of the agents have no data."
chmod 644 "$sessions/qa.jsonl"
#    Windows, under Git Bash (agent-squad #389): a stub cygpath gives the checkout's Windows path,
#    which names the directory, here with its drive letter in lower case, as Claude Code may write
#    it; a directory that only starts like it is another project's. Without cygpath, a directory
#    whose name differs from the project's by its case alone is another project's.
mkdir -p "$lab/win/bin"
cat > "$lab/win/bin/cygpath" <<'EOF'
#!/usr/bin/env bash
# Git Bash's cygpath, as far as squad-timeline.sh uses it: -w and the checkout's path give its
# Windows form.
[ "$1" = -w ] && [ "$2" = "$CYGPATH_FOR" ] || exit 1
printf '%s\n' 'E:\Repos\Squad.project'
EOF
chmod +x "$lab/win/bin/cygpath"
mv "$sessions" "$CLAUDE_CONFIG_DIR/projects/e--Repos-Squad-project"
old="$CLAUDE_CONFIG_DIR/projects/E--Repos-Squad-project-old"
mkdir -p "$old" && printf '%s\n' '{"type":"agent-name","agentName":"DEV:r"}' \
  '{"type":"system","subtype":"turn_duration","durationMs":600000,"timestamp":"2026-11-13T12:00:00.000Z"}' > "$old/d.jsonl"
CYGPATH_FOR="$(cd "$project" && pwd -P)" PATH="$lab/win/bin:$PATH" run v90
check "with cygpath, the directory named from the Windows path is the project's, ignoring case, and one that only starts like it is not" \
  same "$lab/effort"
CYGPATH_FOR=elsewhere PATH="$lab/win/bin:$PATH" run v90
check "a cygpath that fails: exit 1, saying so" \
  bash -c '[ "$1" -eq 1 ] && [ -z "$2" ] && [ "$3" = "timeline: cygpath cannot give the Windows path of $4" ]' _ "$code" "$out" "$err" \
  "$(cd "$project" && pwd -P)"
upper="$CLAUDE_CONFIG_DIR/projects/$(tr '[:upper:]' '[:lower:]' <<<"$named")"
rm -rf "$old" && mv "$CLAUDE_CONFIG_DIR/projects/e--Repos-Squad-project" "$upper"
run v90
check "without cygpath, a directory whose name differs from the project's by its case alone is not the project's" \
  bash -c '[ "$1" -eq 0 ] && grep -qxF "$3 —." <<<"$2" && [ "$(tail -n 1 <<<"$2")" = "$4" ]' _ "$code" "$out" "$work" "$none"

echo "check-timeline: the milestone named, or none" >&2
# 6. A name that is no milestone's title nor its first word, and one that several titles start with:
#    exit 2, saying which. A title that is a whole milestone's wins over those it starts.
world
milestone 80 open - "Beta one" && milestone 81 open - "Beta two" && milestone 82 closed 10:00 "v7"
milestone 83 closed 11:00 "v76 — the plan" && milestone 84 open - "Beta"
issue 84 1 open DEV -
run v77
check "a milestone that is not there: exit 2, saying so, nothing on the output" \
  bash -c '[ "$1" -eq 2 ] && [ -z "$2" ] && [ "$3" = "timeline: no milestone'"'"'s title is v77 or starts with it" ]' _ "$code" "$out" "$err"
run Beta
check "a whole title wins over the titles that start with it" \
  bash -c '[ "$1" -eq 0 ] && grep -qF "**[Beta](https://github.com/o/r/milestone/84)**" <<<"$2"' _ "$code" "$out"
update milestones.json 'map(select(.number != 84))'
run Beta
check "a first word that several titles start with: exit 2, naming them" \
  bash -c '[ "$1" -eq 2 ] && [ -z "$2" ] && [ "$3" = "timeline: several milestones'"'"' titles start with Beta: Beta one; Beta two" ]' \
  _ "$code" "$out" "$err"
run v7
check "v7 is v7's, not v76's" bash -c '[ "$1" -eq 0 ] && grep -qF "**[v7](https://github.com/o/r/milestone/82)** · 0 of 0 issues closed" <<<"$2"' \
  _ "$code" "$out"
# 7. No milestone at all, or only open ones with no plan issue: one line, exit 0.
world
run
check "no milestone: one line, exit 0" \
  bash -c '[ "$1" -eq 0 ] && [ "$2" = "timeline: no milestone is in progress, with an open plan issue, nor closed" ] && [ -z "$3" ]' \
  _ "$code" "$out" "$err"
milestone 90 open - "v90 — no plan issue"
run
check "only an open milestone with no plan issue: the same line" \
  bash -c '[ "$1" -eq 0 ] && [ "$2" = "timeline: no milestone is in progress, with an open plan issue, nor closed" ]' _ "$code" "$out"

echo "check-timeline: the post" >&2
# 8. --post writes the table on the milestone's plan issue (agent-squad #584), below a line signed
#    by the CTO and the marker that squad-plan.sh looks for. A post of an outside account's with the
#    marker, and a comment that only quotes it, are left alone. Run again, it edits its post rather
#    than adding a second; so does it after a post whose answer was lost (SQUAD.md §2.4).
now="$(jq -nr '"2026-11-25T22:00:00Z" | fromdateiso8601')"
post_head="$(printf '%s\n' '**👷🏼‍♂️[CTO]:** ✅ Timeline: where this release'"'"'s time went, as `squad-timeline.sh --post` writes it; a table, so longer than a comment.' \
  '<!-- squad-timeline -->')"$'\n\n'
# `post_of <issue>` prints the body of the issue's comment that carries the marker on a line of its
# own, by the squad's account, as the stub gh writes its posts.
post_of() { jq -r --argjson n "$1" '.[] | select(.issue == $n and .assoc == "OWNER" and (.body | test("\n<!-- squad-timeline -->\n"))) | .body' "$W/comments.json"; }
v77
note 575 7001 CONTRIBUTOR $'**👷🏼‍♂️[CTO]:** ✅ Timeline.\n<!-- squad-timeline -->\n\n| forged |'
note 575 7002 OWNER '**👷🏼‍♂️[CTO]:** ⏳ It posts the table with <!-- squad-timeline --> on a line of its own.'
run --post v77
check "--post: the table, then the post's URL, a new comment on the plan issue" \
  bash -c 'diff <(cat "$1"; echo "timeline: posted on #575: https://github.com/o/r/issues/575#issuecomment-7102") <(printf "%s\n" "$2") >&2 \
    && [ -z "$3" ] && [ "$4" -eq 0 ] && [ "$(jq length "$5")" -eq 3 ]' _ "$lab/v77" "$out" "$err" "$code" "$W/comments.json"
check "the post is the CTO's line, the marker, and the table as printed, in English" \
  bash -c '[ "$(cat)" = "$1$(cat "$2")" ]' _ "$post_head" "$lab/v77" < <(post_of 575; echo)
check "the outside account's post and the quote are left as they were" \
  bash -c '[ "$(jq -r ".[] | select(.id == 7001) | .body" "$1")" = "$2" ] && [ "$(jq -r ".[] | select(.id == 7002) | .body" "$1")" = "$3" ]' \
  _ "$W/comments.json" $'**👷🏼‍♂️[CTO]:** ✅ Timeline.\n<!-- squad-timeline -->\n\n| forged |' \
  '**👷🏼‍♂️[CTO]:** ⏳ It posts the table with <!-- squad-timeline --> on a line of its own.'
now="$(jq -nr '"2026-11-26T12:00:00Z" | fromdateiso8601')"
run --post v77
check "run again: it edits its post, now as of the new run, and adds none" \
  bash -c '[ "$1" -eq 0 ] && [ "$(tail -n 1 <<<"$2")" = "timeline: updated its post on #575: https://github.com/o/r/issues/575#issuecomment-7102" ] \
    && [ "$(jq length "$3")" -eq 3 ] && grep -qF "· as of 2026-11-26 12:00" <(jq -r ".[] | select(.id == 7102) | .body" "$3")' \
  _ "$code" "$out" "$W/comments.json"
v77
STUB_LOST="issues/575/comments -F" run --post v77
check "a post whose answer is lost: exit 1, saying so, the post made all the same" \
  bash -c '[ "$1" -eq 1 ] && [ "$(tail -n 1 <<<"$2")" = "timeline: cannot post the timeline on #575, as gh says above" ] && [ "$(jq length "$3")" -eq 1 ]' \
  _ "$code" "$err" "$W/comments.json"
run --post v77
check "run again: it finds that post and edits it, and adds none" \
  bash -c '[ "$1" -eq 0 ] && [ "$(tail -n 1 <<<"$2")" = "timeline: updated its post on #575: https://github.com/o/r/issues/575#issuecomment-7100" ] \
    && [ "$(jq length "$3")" -eq 1 ]' _ "$code" "$out" "$W/comments.json"
#    With two plan issues in the milestone, the post goes on the later one.
v77 && issue 62 580 closed CTO - plan
run --post v77
check "two plan issues: the post goes on the later one" \
  bash -c '[ "$1" -eq 0 ] && [ "$(tail -n 1 <<<"$2")" = "timeline: posted on #580: https://github.com/o/r/issues/580#issuecomment-7100" ]' _ "$code" "$out"
#    A milestone with no plan issue has nothing to post on: exit 2, saying so, before anything else
#    is read; and a call that fails or a garbled answer stops the post.
world && milestone 95 closed 10:00 "v95 — no plan" && issue 95 1 closed DEV 09:00
run --post v95
check "--post on a milestone with no plan issue: exit 2, saying so, no table and no timeline read" \
  bash -c '[ "$1" -eq 2 ] && [ -z "$2" ] && [ "$3" = "timeline: v95 — no plan has no plan issue to post its timeline on" ] && ! grep -q "/timeline" "$4"' \
  _ "$code" "$out" "$err" "$CALLS"
v77
while IFS='|' read -r failing message; do
  STUB_FAIL="$failing" run --post v77
  check "$failing fails: exit 1, gh's message, then: $message" \
    bash -c '[ "$1" -eq 1 ] && [ "$(tail -n 2 <<<"$2")" = "$(printf "HTTP 502: Bad Gateway\ntimeline: %s" "$3")" ]' _ "$code" "$err" "$message"
done <<'CASES'
issues/575/comments?per_page|cannot read the comments of #575, as gh says above
issues/575/comments -F|cannot post the timeline on #575, as gh says above
CASES
run --post v77 && STUB_FAIL="-X PATCH" run --post v77
check "-X PATCH fails: exit 1, gh's message, then: cannot update the timeline's post on #575, as gh says above" \
  bash -c '[ "$1" -eq 1 ] && [ "$(tail -n 2 <<<"$2")" = "$(printf "HTTP 502: Bad Gateway\ntimeline: %s" "$3")" ]' _ "$code" "$err" \
  "cannot update the timeline's post on #575, as gh says above"
STUB_GARBAGE="issues/575/comments?per_page" run --post v77
check "the plan issue's comments garbled: exit 1, cannot read the comments of #575" \
  bash -c '[ "$1" -eq 1 ] && [ "$(tail -n 1 <<<"$2")" = "timeline: cannot read the comments of #575" ]' _ "$code" "$err"

echo "check-timeline: failures and usage" >&2
# 9. A call that fails stops the run with exit 1, gh's message, and the line that says what could
#    not be read, and prints no table; a garbled answer too, with that line alone.
now="$(jq -nr '"2026-11-25T22:00:00Z" | fromdateiso8601')"
v76
while IFS='|' read -r failing message; do
  STUB_FAIL="$failing" run v76
  check "$failing fails: exit 1, gh's message, then: $message" \
    bash -c '[ "$1" -eq 1 ] && [ -z "$2" ] && [ "$3" = "$(printf "HTTP 502: Bad Gateway\ntimeline: %s" "$4")" ]' _ "$code" "$out" "$err" "$message"
done <<'CASES'
repo view|cannot read the repository, as gh says above
milestones|cannot read the milestones, as gh says above
graphql|cannot read the issues of v76 — a plan's own steps are the project's checklist; two races in the watch and the plan, as gh says above
issues/560/timeline|cannot read the timeline of issue #560, as gh says above
issues/566/timeline|cannot read the timeline of PR #566, as gh says above
pulls/569/comments|cannot read the inline comments of PR #569, as gh says above
issues/571/timeline|cannot read the timeline of PR #571, as gh says above
matching-refs|cannot read the tag v76, as gh says above
git/tags/|cannot read the tag v76, as gh says above
CASES
STUB_FAIL="issues?state=open" run
check "the open issues fail: exit 1, gh's message, then why" \
  bash -c '[ "$1" -eq 1 ] && [ "$2" = "$(printf "HTTP 502: Bad Gateway\ntimeline: cannot read the open issues, as gh says above")" ]' _ "$code" "$err"
while IFS='|' read -r garbled args message; do
  # shellcheck disable=SC2086 # no argument, or one word
  STUB_GARBAGE="$garbled" run $args
  check "$garbled garbled: exit 1, $message" \
    bash -c '[ "$1" -eq 1 ] && [ -z "$2" ] && grep -qxF "timeline: $4" <<<"$3"' _ "$code" "$out" "$err" "$message"
done <<'CASES'
milestones|v76|cannot read the milestones
issues?state=open||cannot read the open issues
graphql|v76|cannot read the issues of v76 — a plan's own steps are the project's checklist; two races in the watch and the plan
issues/560/timeline|v76|cannot read the timeline of issue #560
issues/570/timeline|v76|cannot read the timeline or the inline comments of PR #570
pulls/565/comments|v76|cannot read the timeline or the inline comments of PR #565
matching-refs|v76|cannot read the tag v76
git/tags/|v76|cannot read the tag v76
CASES
#    A call that GitHub never answers is stopped after SQUAD_GH_TIMEOUT seconds of wall-clock time,
#    and fails the run as any other failure does, below the line that says why (agent-squad #430).
started=$SECONDS
STUB_HANG=graphql SQUAD_GH_TIMEOUT=1 run v76
# Within 30 s: well under its stub's 60 s, and over what CI's kcov takes (agent-squad #447).
check "a call that GitHub never answers is stopped after its bound, within 30 s: exit 1, saying so, and nothing left running" \
  bash -c '[ "$1" -eq 1 ] && [ "$2" -le 30 ] && [ "$(tail -n 2 <<<"$3")" = "$4" ] && ! kill -0 "$(cat "$5")" 2>/dev/null' \
  _ "$code" "$((SECONDS - started))" "$err" \
  "$(printf '%s\n%s' "squad-timeout: gh did not end within 1 s, so it was stopped" "timeline: cannot read the issues of v76 — a plan's own steps are the project's checklist; two races in the watch and the plan, as gh says above")" \
  "$W/hung.pid"
SQUAD_GH_TIMEOUT=abc run v76
check "a SQUAD_GH_TIMEOUT that is no number reads GitHub as without one" same "$lab/v76"

# 10. Bad usage: two words, an option, an empty name: exit 2 with the usage line, and nothing asked
#    of GitHub. Run from a directory that is no checkout: exit 2, saying so.
for args in "v76 v77" "--all" "" "v77 --post" "--post --post" "--post v76 v77"; do
  # shellcheck disable=SC2086 # the words split on purpose, the empty one given as one
  if [ -z "$args" ]; then run ""; else run $args; fi
  check "bad usage ('$args'): exit 2, the usage line, no call" \
    bash -c '[ "$1" -eq 2 ] && [ -z "$2" ] && [ "$3" = "usage: squad-timeline.sh [--post] [<milestone>]" ] && [ ! -s "$4" ]' \
    _ "$code" "$out" "$err" "$CALLS"
done
mkdir -p "$lab/nowhere"
: > "$CALLS"
out="$(cd "$lab/nowhere" && GIT_CEILING_DIRECTORIES="$lab" "$timeline" 2>&1)"
code=$?
check "run from no checkout: exit 2, saying so, no call" \
  bash -c '[ "$1" -eq 2 ] && [ "$2" = "timeline: run it from a checkout of the project" ] && [ ! -s "$3" ]' _ "$code" "$out" "$CALLS"

exit "$status"
