#!/usr/bin/env bash
# A release's timeline (agent-squad #574, #582): where the time of each issue of a milestone went,
# and what it cost. One row per issue, the plan issues left out, by number:
# - its PR: the merged PR that closed it, or else the open PR that closes it, the latest of several;
# - the PR's author, the role whose signature opens its description, or with no PR the issue's
#   owner;
# - Before the PR: from the issue's first status:in-progress label to the PR's creation;
# - In review, Changes requested, Approved: while the PR carried status:in-review,
#   status:in-progress and status:approved, each spell from its label to its removal, up to the
#   merge, a label added while it is on changing nothing;
# - Total: from the issue's first status:in-progress label to the merge, which counts the spans
#   with no status label too;
# - Effort: the working time of the roles that owned the row's steps, below;
# - Wall-clock: Total on the clock;
# - Rounds: the PR's reviews whose last line is a QA-VERDICT; Sent back: those that ask for
#   changes;
# - Findings: the PR's inline comments, replies left out, and its PR comments, whose first line
#   opens with a priority tag after the signature and status emoji, by priority.
# Only the reviews and comments of the repository's owner, its organization's members and its
# collaborators count, as for the merge gate (SQUAD.md §4.9). A total row follows: each column the
# sum of the values above it.
#
# Times count only while the squad was active on GitHub: the four state columns and Total are each
# their spans' overlap with the active time. Every timestamp of the timelines of the milestone's
# issues, their PRs, its plan issues and the version PRs that name them ("Part of #N"), and of those
# PRs' inline comments, is an event, from 45 min before the first in-progress label to the end of
# the release; two events at most 45 min apart make the time between them active, and a needs-ceo
# spell on any of them is active too. The end of the release is its tag, vN for a milestone whose
# title starts with vN, or else the milestone's closing, or else the time of the run, to which the
# spans of what is still open run too. Times are whole minutes, rounded down.
#
# Effort and the work of the agents come from the transcripts of this project's Claude Code sessions
# on this machine, which Claude Code keeps in a directory named after the main checkout: each turn
# of a session is the role's that the session's name gives, as its turn_duration entry times it, or,
# for a turn that Claude Code left without one, from its start to its last entry (below), cut at the
# window from the first in-progress label to the end of the release. The author owns Before the PR,
# Changes requested and Approved, and the reviewer, QA, or DEV for a PR of QA's, owns In review, on
# the clock; each 10 s of a role's turns goes to the steps it owns then, split evenly between them.
# A line under the table gives each role's turns in the window, and how much of them went to the
# issues. With no turn in the window, Effort and that line show —, and a note says why. A cell with
# no data shows —, and a note under the table says why; a 0 is a span measured as under a minute.
# The transcripts are only read; everything else comes from GitHub: the milestones, the open issues
# for the plan issues, one GraphQL query per milestone for its issues, their labels and the PRs that
# close them, each issue's and each PR's timeline, each PR's inline comments, and the tag.
#
# Usage: squad-timeline.sh [--post] [<milestone>]
#   <milestone> is a milestone's title, or the first word of it, as v76. Without it, the milestone
#   of each open plan issue (SQUAD.md §3), the releases in progress; with none, the milestone
#   closed last. --post also writes each table on its milestone's plan issue, where it stays once
#   the transcripts are gone (SQUAD.md §3, agent-squad #584): as a comment of the CTO's, which it
#   edits when it runs again rather than add a second, as §2.4 asks of a write that is repeated.
# Output: each milestone's table, in Markdown, a blank line between two: a title line, the table,
#   the line on active time, the work of the agents, and the notes; with --post, then a line with
#   the post's URL. With no milestone in progress or closed, one line says so.
# Exit: 0 done; 1 GitHub could not be read or written, with gh's message; 2 bad usage, a milestone
#   that is not there or that several titles start with, with --post one that has no plan issue, or
#   not run from a git checkout.
set -u
# jq on Windows ends each line with CRLF, and the shell keeps the CR in what it reads, as in an id
# sent to GitHub, which then refuses it (agent-squad #405): every jq of this script drops it here.
jq() { command jq "$@" | tr -d '\r'; return "${PIPESTATUS[0]}"; }
usage() { sed -n 's/^# Usage: /usage: /p' "$0" >&2; exit 2; }
die() { echo "timeline: $*" >&2; exit 1; }
# Each GitHub call goes through squad-timeout.sh, beside this script, which stops it after
# SQUAD_GH_TIMEOUT seconds of wall-clock time (120 when unset, or not a whole number above 0),
# saying so above the run's own message (agent-squad #430).
gh_seconds="${SQUAD_GH_TIMEOUT:-120}"
[[ "$gh_seconds" =~ ^[1-9][0-9]*$ ]] || gh_seconds=120
gh() { "$(dirname "$0")/squad-timeout.sh" "$gh_seconds" gh "$@"; }
post=false
if [ "${1:-}" = --post ]; then post=true && shift; fi
case $# in
  0) wanted="" ;;
  1) [ -n "$1" ] && [ "${1#-}" = "$1" ] || usage; wanted="$1" ;;
  *) usage ;;
esac
common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
  || { echo "timeline: run it from a checkout of the project" >&2; exit 2; }
here="$(dirname "$0")"
now="${SQUAD_NOW:-$(date +%s)}"

# What GitHub answers goes to jq through files of a work directory. `fetch <file> <gh arguments>`
# writes gh's answer to the file, and shows gh's messages only when it fails: gh prints hints on
# stderr for some of these calls.
work="${TMPDIR:-/tmp}"
work="$(mktemp -d "${work%/}/squad-timeline.XXXXXX")" || die "cannot make a work directory"
trap 'rm -rf "$work"' EXIT
fetch() {
  local file="$1"
  shift
  gh "$@" </dev/null > "$file" 2> "$work/gh.err" && return 0
  cat "$work/gh.err" >&2
  return 1
}

# 1. The milestones to show: the one named, or those of the open plan issues, or else the one
#    closed last.
fetch "$work/repo" repo view --json nameWithOwner --jq .nameWithOwner || die "cannot read the repository, as gh says above"
repo="$(cat "$work/repo")"
fetch "$work/milestones.pages" api --paginate --slurp "repos/$repo/milestones?state=all&per_page=100" \
  || die "cannot read the milestones, as gh says above"
jq -c 'add // [] | map({number, title, state, closed_at, html_url})' "$work/milestones.pages" > "$work/milestones.json" \
  || die "cannot read the milestones"
if [ -n "$wanted" ]; then
  # The milestone of that title, or else those whose title starts with it, as its first word.
  jq -c --arg wanted "$wanted" 'map(select(.title == $wanted)) as $exact
    | if $exact != [] then $exact else map(select(.title | startswith($wanted + " "))) end' \
    "$work/milestones.json" > "$work/chosen.json" || die "cannot read the milestones"
  # Each branch that ends the run exits on its message's line (agent-squad #603): kcov sometimes
  # reads the line's traces as the rest of a quote it holds open, which the message's traced
  # apostrophe ('\'') closes, so that only the exit after it can record the line.
  case "$(jq length "$work/chosen.json")" in
    1) ;;
    0) echo "timeline: no milestone's title is $wanted or starts with it" >&2; exit 2 ;;
    *) echo "timeline: several milestones' titles start with $wanted: $(jq -r 'map(.title) | join("; ")' "$work/chosen.json")" >&2; exit 2 ;;
  esac
else
  fetch "$work/open.pages" api --paginate --slurp "repos/$repo/issues?state=open&per_page=100" \
    || die "cannot read the open issues, as gh says above"
  jq -c -L "$here" --slurpfile milestones "$work/milestones.json" 'include "squad-steps";
    [add // [] | .[] | select(.pull_request == null and .milestone != null and (.body // "" | gsub("\r"; "") | marked))
     | .milestone.number] as $planned
    | $milestones[0] as $all
    | [$all[] | select(.number | IN($planned[]))] | sort_by(.number)
    | if . == [] then [$all | map(select(.state == "closed")) | sort_by(.closed_at) | last // empty] else . end' \
    "$work/open.pages" > "$work/chosen.json" || die "cannot read the open issues"
  if [ "$(jq length "$work/chosen.json")" = 0 ]; then
    echo "timeline: no milestone is in progress, with an open plan issue, nor closed"
    exit 0
  fi
fi

# 2. The turns of this project's Claude Code sessions, from their transcripts on this machine.
#    Claude Code names a project's directory after the directory its sessions were launched from,
#    the main checkout, every character other than a letter or a digit replaced by "-"; on Windows
#    it names it from the Windows path, which Git Bash's cygpath gives, in a case that varies, so
#    that there a name is the project's ignoring case, as squad-tokens.sh reads it (agent-squad
#    #389). A turn starts at a user entry that is no tool's result: a prompt, another session's
#    message, a task's notification. Claude Code records most turns with a turn_duration entry at
#    their end, which gives their length; a turn it left without one, as one cut short can be, runs
#    from its start to its last user or assistant entry before the next turn starts, less the time a
#    recorded turn covers, so that a recorded turn counts once whatever entries surround it
#    (agent-squad #589). Only the lines that may be a session's name or a turn's are parsed, and a
#    line that is not JSON, as the last one while a session writes it, is left out. A transcript
#    that cannot be read leaves the effort with no data, rather than with less than it was.
projects="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
checkout="$(cd "$common/.." && pwd -P)" fold=false
launched="$checkout"
if command -v cygpath >/dev/null 2>&1; then
  launched="$(cygpath -w "$checkout" </dev/null)" || die "cygpath cannot give the Windows path of $checkout"
  fold=true
fi
named="${launched//[^A-Za-z0-9]/-}"
lower() { tr '[:upper:]' '[:lower:]' <<<"$1"; }
transcripts=0 unreadable=""
: > "$work/turns.jsonl"
for dir in "$projects"/*/; do
  name="${dir%/}" && name="${name##*/}"
  [ "$name" = "$named" ] || { $fold && [ "$(lower "$name")" = "$(lower "$named")" ]; } || continue
  for file in "$dir"*.jsonl; do
    [ -e "$file" ] || continue
    transcripts=$((transcripts + 1))
    # grep exits 1 when no line matches, and 2 when it cannot read the file.
    grep -E -e '"type":"(agent-name|custom-title|user|assistant)"' -e '"subtype":"turn_duration"' "$file" > "$work/lines" 2>/dev/null
    [ $? -lt 2 ] || { unreadable="${unreadable:-$file}"; continue; }
    jq -Rnc '
      def ms: capture("^(?<s>[0-9-]+T[0-9:]+)(?<f>\\.[0-9]+)?Z$") | (.s + "Z" | fromdateiso8601) * 1000 + ("0\(.f // "")" | tonumber * 1000 | round);
      def starts: .type == "user" and (.message.content | if type == "string" then true
        elif type == "array" then all(.[]; type != "object" or .type != "tool_result") else false end);
      # The turn in hand, closed: kept as a turn with no record unless one came in it.
      def close: if .turn != null and (.turn.recorded | not) and .turn.last > .turn.from then .loose += [[.turn.from, .turn.last]] else . end;
      # A span less the spans that $cuts covers.
      def less($cuts): reduce ($cuts | sort)[] as $c ([.];
        [.[] | if $c[1] <= .[0] or $c[0] >= .[1] then . else ([.[0], $c[0]] | select(.[1] > .[0])), ([$c[1], .[1]] | select(.[1] > .[0])) end]);
      reduce (inputs | fromjson? | objects) as $e ({names: [], turn: null, recorded: [], loose: []};
        if $e.type == "agent-name" or $e.type == "custom-title" then .names += [$e.agentName // $e.customTitle | strings]
        elif $e.isSidechain == true then .
        else (($e.timestamp | strings | ms) // null) as $t
          | if $t == null then .
            elif $e.type == "system" and $e.subtype == "turn_duration" and ($e.durationMs | type) == "number" then
              .recorded += [[$t - $e.durationMs, $t]] | if .turn then .turn.recorded = true else . end
            elif $e | starts then close | .turn = {from: $t, last: $t, recorded: false}
            elif .turn != null and ($e.type == "user" or $e.type == "assistant") then .turn.last = ([.turn.last, $t] | max)
            else . end end)
      | close
      | (.names | last // "" | capture("^(?<a>CTO|DEV|QA):|:(?<b>CTO|DEV|QA)$") | .a // .b) as $role
      | .recorded as $recorded
      | ($recorded[], (.loose[] | less($recorded)[])) | {role: $role, from: .[0], to: .[1]}' \
      "$work/lines" >> "$work/turns.jsonl" || die "cannot read the transcript $file"
  done
done
jq -sc 'unique_by([.role, .from, .to])' "$work/turns.jsonl" > "$work/turns.json" || die "cannot read the transcripts"

# `timeline <milestone>` prints the milestone's table, given its REST JSON.
timeline() {
  local number title version sha pr plan id end=null
  number="$(jq -r .number <<<"$1")"
  title="$(jq -r .title <<<"$1")"
  # Its issues, with their labels, when each was labelled, and the PRs of this repository that
  # close them, merged, open or closed, by pages of 100.
  # shellcheck disable=SC2016 # the $ are GraphQL's variables
  fetch "$work/issues.pages" api graphql --paginate --slurp -F owner="${repo%%/*}" -F name="${repo#*/}" -F milestone="$number" -f query='
    query($owner: String!, $name: String!, $milestone: Int!, $endCursor: String) {
      repository(owner: $owner, name: $name) { milestone(number: $milestone) {
        issues(first: 100, after: $endCursor) { pageInfo { hasNextPage endCursor } nodes {
          number state body labels(first: 100) { nodes { name } }
          timelineItems(itemTypes: [LABELED_EVENT], first: 100) { nodes { ... on LabeledEvent { createdAt label { name } } } }
          closedByPullRequestsReferences(first: 25, includeClosedPrs: true) { nodes {
            number state body createdAt mergedAt repository { nameWithOwner } } }
      } } } } }' \
    || die "cannot read the issues of $title, as gh says above"
  # Each issue, the plan issues aside: when it first went in progress, its owner, and its PR.
  jq -c -L "$here" --arg repo "$repo" 'include "squad-steps";
    [.[].data.repository.milestone.issues.nodes[] | .body = (.body // "" | gsub("\r"; ""))
     | {number, plan: (.body | marked), open: (.state == "OPEN"), labels: .labels.nodes,
        start: ([.timelineItems.nodes[] | select(.label.name // "" | endswith("status:in-progress")) | .createdAt] | first),
        pr: ([.closedByPullRequestsReferences.nodes[] | select(.repository.nameWithOwner == $repo)] as $prs
             | ($prs | map(select(.state == "MERGED")) | sort_by(.mergedAt) | last)
               // ($prs | map(select(.state == "OPEN")) | sort_by(.number) | last))}]
    | sort_by(.number)' "$work/issues.pages" > "$work/issues.json" \
    || die "cannot read the issues of $title"
  # With --post, the plan issue to post on, the latest of several, before anything else is read.
  plan="$(jq -r '[.[] | select(.plan) | .number] | max // empty' "$work/issues.json")"
  if $post && [ -z "$plan" ]; then echo "timeline: $title has no plan issue to post its timeline on" >&2; exit 2; fi

  # Each item's labels, events and version PRs, and each PR's verdicts and findings, from its
  # timeline and, for a PR, its inline comments: the issues, their PRs and the plan issues, then the
  # version PRs that the plan issues' timelines name, one object per item, merged into one.
  : > "$work/items.jsonl"
  # `item <number> <issue|PR>` reads one item.
  item() {
    local n="$1" kind="$2" what
    fetch "$work/timeline.pages" api --paginate --slurp "repos/$repo/issues/$n/timeline?per_page=100" \
      || die "cannot read the timeline of $kind #$n, as gh says above"
    what="the timeline of $kind #$n"
    echo '[]' > "$work/inline.pages"
    if [ "$kind" = PR ]; then
      fetch "$work/inline.pages" api --paginate --slurp "repos/$repo/pulls/$n/comments?per_page=100" \
        || die "cannot read the inline comments of PR #$n, as gh says above"
      what="the timeline or the inline comments of PR #$n"
    fi
    jq -c -L "$here" --arg n "$n" --arg repo "$repo" --slurpfile inline "$work/inline.pages" 'include "squad-steps";
      def inside: .author_association | IN("OWNER", "MEMBER", "COLLABORATOR");
      def text: .body // "" | gsub("\r"; "");
      # A finding opens with a priority tag after its signature and status emoji (SQUAD.md §4.6,
      # §4.8).
      def priority: text | select(signed("^ *(✅|⏳|⚠️?|❌)? *\\[P[123]\\]")) | split("\n")[0] | capture("\\[P(?<p>[123])\\]").p;
      ($inline[0] | add // []) as $inline
      | add // [] | {($n): {
        labels: [.[] | select(.event == "labeled" or .event == "unlabeled")
                 | {name: .label.name, on: (.event == "labeled"), at: (.created_at | fromdateiso8601)}] | sort_by(.at),
        events: [(.[] | .created_at // .submitted_at // .committer.date), ($inline[] | .created_at) | strings | fromdateiso8601],
        versions: [.[] | select(.event == "cross-referenced") | .source.issue // {}
                   | select(.pull_request != null and .repository.full_name == $repo and closes_on_purpose == []
                            and any(.body // "" | scan("(?i)\\bpart of #([0-9]+)"); .[0] == $n))
                   | .number],
        verdicts: [.[] | select(.event == "reviewed" and inside)
                   | text | split("\n") | map(select(test("\\S"))) | last // ""
                   | capture("^QA-VERDICT: (?<v>APPROVED|CHANGES-REQUESTED)\\s*$").v],
        findings: ([.[] | select(.event == "commented" and inside) | priority]
                   + [$inline[] | select(.in_reply_to_id == null and inside) | priority])}}' \
      "$work/timeline.pages" >> "$work/items.jsonl" || die "cannot read $what"
  }
  for n in $(jq -r '.[].number' "$work/issues.json"); do item "$n" issue; done
  for pr in $(jq -r '.[].pr.number // empty' "$work/issues.json"); do item "$pr" PR; done
  for pr in $(jq -rs --slurpfile issues "$work/issues.json" '[$issues[0][] | select(.plan) | .number | tostring] as $plans
      | add | [to_entries[] | select(.key | IN($plans[])) | .value.versions[]] | unique[]' "$work/items.jsonl"); do
    item "$pr" PR
  done
  jq -sc 'add // {}' "$work/items.jsonl" > "$work/items.json" || die "cannot read the items of $title"

  # The end of the release: the time of its tag, for a milestone whose title starts with vN; a tag
  # that is no annotated tag has no time of its own, and leaves the milestone's.
  version="$(jq -r '.title | capture("^(?<v>v[0-9]+)(\\s|$)").v // empty' <<<"$1")"
  if [ -n "$version" ]; then
    fetch "$work/tags" api "repos/$repo/git/matching-refs/tags/$version" || die "cannot read the tag $version, as gh says above"
    sha="$(jq -r --arg ref "refs/tags/$version" '.[] | select(.ref == $ref and .object.type == "tag") | .object.sha' "$work/tags")" \
      || die "cannot read the tag $version"
    if [ -n "$sha" ]; then
      fetch "$work/tag" api "repos/$repo/git/tags/$sha" || die "cannot read the tag $version, as gh says above"
      end="$(jq '.tagger.date | fromdateiso8601' "$work/tag")" || die "cannot read the tag $version"
    fi
  fi

  # The table, its lines on active time and on the work of the agents, and its notes.
  jq -nr -L "$here" --argjson milestone "$1" --slurpfile issues "$work/issues.json" --slurpfile items "$work/items.json" \
    --slurpfile turns "$work/turns.json" --argjson tag "$end" --argjson transcripts "$transcripts" --arg unreadable "$unreadable" \
    --argjson now "$now" 'include "squad-steps";
    $issues[0] as $all | [$all[] | select(.plan | not)] as $issues | $items[0] as $items
    | def local: strflocaltime("%Y-%m-%d %H:%M");
    ($now | local) as $at
    # Minutes as a cell shows them: "—" for no data, "N min", or "H h M min" from an hour on, "H h"
    # on the hour.
    | def shown: if . == null then "—" elif . >= 60 then "\(. / 60 | floor) h\(if . % 60 > 0 then " \(. % 60) min" else "" end)"
        else "\(.) min" end;
    def minutes: if . == null then null else . / 60 | floor end;
    # A label'"'"'s spells, from a list of label events in order: from each label to its removal,
    # cut at $end, a label added while it is on changing nothing.
    def spells($name; $end): reduce (.[] | select(.name | endswith($name))) as $e ({open: null, spells: []};
        if $e.on then .open //= $e.at
        elif .open == null then .
        else .spells += [[.open, ([$e.at, $end] | min)]] | .open = null end)
      | .spells + (if .open == null then [] else [[.open, $end]] end) | map(select(.[1] > .[0]));
    # Spans merged, so that two that overlap count once.
    def merged: sort | reduce .[] as $s ([]; if . != [] and $s[0] <= .[-1][1] then .[-1][1] = ([.[-1][1], $s[1]] | max) else . + [$s] end);
    def findings: group_by(.) | map("P\(.[0]) \(length)") | if . == [] then "—" else join(" · ") end;
    # The end of the release, and its window: from the first in-progress label of its issues, and
    # 45 min before it for the events.
    ($tag // ($milestone.closed_at | if . then fromdateiso8601 else null end) // $now) as $end
    | ([$issues[].start | values | fromdateiso8601] | min) as $first
    | (if $first == null then 0 else $first - 2700 end) as $since
    # The active time: two events at most 45 min apart, and each needs-ceo spell.
    | ([$items[].events[] | select(. >= $since and . <= $end)] | sort) as $events
    | ([range(1; $events | length) as $i | [$events[$i - 1], $events[$i]] | select(.[1] - .[0] <= 2700)]
       + [$items[].labels | spells("needs-ceo"; $end)[]] | merged) as $active
    | def active: if . == null then null else [.[] as $s | $active[] | ([$s[1], .[1]] | min) - ([$s[0], .[0]] | max) | select(. > 0)]
        | add // 0 | minutes end;
    # A row: its cells as numbers, null for no data, the steps that its roles own, in milliseconds,
    # and the notes on why.
    def row:
      . as $issue | (.start | if . then fromdateiso8601 else null end) as $start
      | .pr as $pr | ($pr.number // null) as $n | ($items[$n | tostring] // null) as $events
      | ($pr.createdAt // null | if . then fromdateiso8601 else null end) as $created
      | (if $pr == null then (if $issue.open then $now else null end)
         else ($pr.mergedAt // null | if . then fromdateiso8601 else $now end) end) as $close
      | ($events.labels // [] | map(select(.name | test("status:")))) as $labels
      | (($pr | if . then author else null end) // owner // "—") as $author
      | (if $start == null then null
         elif $pr == null then (if $issue.open then [[$start, $now]] else null end)
         elif $created < $start then null else [[$start, $created]] end) as $before
      | (if $labels == [] then null else $labels | spells("status:in-review"; $close) end) as $review
      | (if $labels == [] then null else $labels | spells("status:in-progress"; $close) end) as $fixing
      | (if $labels == [] then null else $labels | spells("status:approved"; $close) end) as $approved
      | {issue: "#\(.number)", pr: (if $n then "#\($n)" else "—" end), author: $author,
         before: ($before | active), review: ($review | active), fixing: ($fixing | active), approved: ($approved | active),
         total: (if $start == null or $close == null then null else [[$start, $close]] | active end),
         wall: (if $start == null or $close == null then null else $close - $start | minutes end),
         rounds: ($events.verdicts // null | if . then length else null end),
         sent: ($events.verdicts // null | if . then map(select(. == "CHANGES-REQUESTED")) | length else null end),
         findings: ($events.findings // null),
         steps: ([(($before // []) + ($fixing // []) + ($approved // []))[] | {role: $author, from: (.[0] * 1000), to: (.[1] * 1000)}]
           + [$review // [] | .[] | {role: (if $author == "QA" then "DEV" else "QA" end), from: (.[0] * 1000), to: (.[1] * 1000)}]),
         notes: [
           (if $start == null and $pr == null and $issue.open then "not started yet"
            elif $start == null then "never labelled in progress, so Before the PR, Total and Wall-clock have no start"
            elif $pr != null and $created < $start then "labelled in progress only after PR #\($n) was opened, so Before the PR has no span"
            else empty end),
           (if $pr == null then
              (if ($issue.open | not) then "closed with no merged PR, so the PR'"'"'s columns have no data"
               elif $start != null then "no open PR yet: its times run to \($at)" else empty end)
            elif $pr.mergedAt == null then "PR #\($n) is not merged yet: its times run to \($at)"
            else empty end),
           (if $pr != null and $labels == [] then "PR #\($n) never carried a status label, so its three label columns have no data"
            else empty end)]};
    ($issues | map(row)) as $rows
    # The turns in the window, and each role'"'"'s working time: each 10 s of a turn goes to the
    # steps that its role owns then, split evenly. With no turn in the window, there is no effort
    # to show.
    | ([$turns[0][] | .from = ([.from, ($first // 0) * 1000] | max) | .to = ([.to, $end * 1000] | min)
        | select($first != null and $unreadable == "" and .to > .from)]) as $worked
    | (if $worked == [] then null
       else reduce ($worked[] as $turn | range($turn.from; $turn.to; 10000) as $t
                    | [$rows | to_entries[] | .key as $i | .value.steps[] | select(.role == $turn.role and .from <= $t and $t < .to) | $i]
                    | select(length > 0) as $owners | $owners[] | {row: ., share: (10 / ($owners | length))})
              as $s ({}; .[$s.row | tostring] += $s.share) end) as $seconds
    | ($rows | to_entries | map(.value + {effort: (if $seconds == null then null else $seconds[.key | tostring] // 0 | minutes end)}))
      as $rows
    # The sum of a column, null when no row has data.
    | def sum($key): [$rows[][$key] | numbers] | if . == [] then null else add end;
    def work($role): [$worked[] | select(.role == $role) | .to - .from] | add // 0 | . / 1000 | minutes;
    "**[\($milestone.title)](\($milestone.html_url))** · \($issues | map(select(.open | not)) | length) of \($issues | length) issues closed · as of \($at)",
    "",
    "| | Issue | PR | Author | Before the PR | In review | Changes requested | Approved | Total | Effort | Wall-clock | Rounds | Sent back | Findings |",
    "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|",
    ($rows | to_entries[] | .value as $r
     | "| \(.key + 1) | \($r.issue) | \($r.pr) | \($r.author) | \($r.before | shown) | \($r.review | shown) | \($r.fixing | shown) | \($r.approved | shown) | \($r.total | shown) | \($r.effort | shown) | \($r.wall | shown) | \($r.rounds // "—") | \($r.sent // "—") | \($r.findings // [] | findings) |"),
    "| | **Total** | | | \(sum("before") | shown) | \(sum("review") | shown) | \(sum("fixing") | shown) | \(sum("approved") | shown) | \(sum("total") | shown) | \(sum("effort") | shown) | \(sum("wall") | shown) | \(sum("rounds") // "—") | \(sum("sent") // "—") | \([$rows[].findings // [] | .[]] | findings) |",
    "",
    "Times count only while the squad was active on GitHub: a gap of more than 45 min with no activity is left out, and a wait for the CEO counts. Effort is the working time of whoever owned each step. Wall-clock is the clock from start to end.",
    "Work of the agents (Claude Code'"'"'s turns on this machine): \(if $seconds == null then "—"
      else "CTO \(work("CTO") | shown) · DEV \(work("DEV") | shown) · QA \(work("QA") | shown) = \(work("CTO") + work("DEV") + work("QA") | shown), \(sum("effort") | shown) of it on the issues" end).",
    ($rows[] | .issue as $issue | .notes[] | "- \($issue): \(.)."),
    (if $seconds != null then empty
     elif $unreadable != "" then "- Effort: the transcript \($unreadable) cannot be read, so Effort and the work of the agents have no data."
     elif $transcripts == 0 then "- Effort: no transcript of this project'"'"'s Claude Code sessions is on this machine, so Effort and the work of the agents have no data."
     elif $first == null then "- Effort: no issue went in progress, so the work of the agents has no window, and Effort no data."
     else "- Effort: no turn of this project'"'"'s Claude Code sessions on this machine falls between \($first | local) and \($end | local), as when Claude Code has removed old transcripts, so Effort and the work of the agents have no data." end)' \
    > "$work/table.md" || die "cannot build the table of $title"
  cat "$work/table.md"

  # With --post, the table on the plan issue, as a comment of the CTO's that carries the marker
  # squad-plan.sh looks for: its earlier post, found by that marker, is edited rather than a second
  # one added.
  $post || return 0
  fetch "$work/comments.pages" api --paginate --slurp "repos/$repo/issues/$plan/comments?per_page=100" \
    || die "cannot read the comments of #$plan, as gh says above"
  id="$(jq -r -L "$here" 'include "squad-steps"; add // [] | timeline_post | .id // empty' "$work/comments.pages")" \
    || die "cannot read the comments of #$plan"
  { printf '%s\n' "**👷🏼‍♂️[CTO]:** ✅ Timeline: where this release's time went, as \`squad-timeline.sh --post\` writes it; a table, so longer than a comment." \
      "<!-- squad-timeline -->" ""
    cat "$work/table.md"; } > "$work/post.md"
  if [ -n "$id" ]; then
    fetch "$work/posted" api -X PATCH "repos/$repo/issues/comments/$id" -F "body=@$work/post.md" --jq .html_url \
      || die "cannot update the timeline's post on #$plan, as gh says above"
    echo "timeline: updated its post on #$plan: $(cat "$work/posted")"
  else
    fetch "$work/posted" api "repos/$repo/issues/$plan/comments" -F "body=@$work/post.md" --jq .html_url \
      || die "cannot post the timeline on #$plan, as gh says above"
    echo "timeline: posted on #$plan: $(cat "$work/posted")"
  fi
}

# 3. Each milestone's table, a blank line between two.
first=true
while IFS= read -r milestone; do
  $first || echo
  first=false
  timeline "$milestone" || exit 1
done < <(jq -c '.[]' "$work/chosen.json")
