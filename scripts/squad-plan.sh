#!/usr/bin/env bash
# The plan of each release in progress (agent-squad #370): a table the CEO reads at a glance, on a
# phone too. A release in progress is a milestone with an open plan issue: an issue of that
# milestone, pinned so that the CEO finds it on GitHub (SQUAD.md §3), whose description holds the
# markers <!-- squad-plan:start --> and <!-- squad-plan:end -->, each on a line of its own, the
# start before the end; an issue that quotes them inline is none. Each open plan issue gets its own
# milestone's table, so that a milestone left open by mistake takes none, and a project's milestones
# need no particular name.
#
# A table has one row per issue of the milestone, the plan issues left out, by priority, then
# number: the issue, its owner, where it stands, and the next step and whose it is, from
# squad-steps.jq, which the stall detector shares. Then the plan's own steps (SQUAD.md §3,
# agent-squad #560): each checklist line of the plan issue's description, outside its markers, its
# fenced code and its HTML comments, that starts with the role that takes it, as "- [ ] CEO: read
# the README", is a row of that role's, done once ticked, in any repository, which waits for the
# milestone's open issues. Where the repository tracks SQUAD.md with a Version: line, as the
# method's own repository does, and the milestone's title starts with vN, the version PR comes after
# them, waiting for every step to be ticked, so that a change asked at a step, as at the CEO's read
# of the README, is an issue merged before it, and the version PR stays the release's last
# (agent-squad #649). Then the tag, the Release, the release's timeline posted on the plan issue
# (agent-squad #584) and the install here, the tag waiting for the version PR and the open issues
# (agent-squad #651), then for main's CI on its merge to pass, which its row shows until the Release
# is published, the Release waiting for it too (agent-squad #604). While the version PR is open, its
# row shows it as an issue's row shows its PR: the version PR names the plan issue ("Part of #N")
# and closes no issue (SQUAD.md §3, agent-squad #384). One that GitHub links to an issue all the
# same, through words other than "Closes #N", still shows there, with that issue named (agent-squad
# #461). Everything comes from GitHub, except the install, which comes from .agent-squad/install.log
# of the main checkout: a release is installed once the last install brought it in or a later one
# (agent-squad #462).
#
# --update rewrites what lies between each plan issue's markers, and only when the table changed,
# its time left out. Editing a description notifies nobody, and updates by several agents converge,
# since each rebuilds the table from GitHub as it is. It also keeps the plan issue's sub-issues in
# step with its milestone (agent-squad #391): each issue of the milestone, open or closed, the plan
# issues left out, is one, and a sub-issue that left the milestone is removed. An issue with
# another parent stays under it: GitHub refuses a second parent, and moving it could undo someone's
# structure. GitHub allows 100 sub-issues per issue, so those past that stay out, said on the line.
# Sub-issues are matched by id, and parents by URL, since either may be another repository's. They
# go through gh api, which any gh can call. A sub-issue that cannot be read or written stops no
# other plan: every table is still written, and the run ends with exit status 1. A write that
# GitHub refuses because a run at the same time made it first (an add of an issue already under the
# plan issue, a remove of one already gone from it) is done, and the line leaves it out
# (agent-squad #562). The plan issue is itself in its milestone, so a listing of the milestone
# without it is one GitHub has not caught up on, as it may be for a moment after the milestone
# changes: that plan gets no table, and nothing of it is written, neither its table nor its
# sub-issues, which such a listing would all remove (agent-squad #634). So too, with --update, when
# the listing lacks a sub-issue that GitHub, reading it on its own, still has in the milestone: the
# table is printed, but nothing of that plan is written, and its line names the issue (agent-squad
# #638). A sub-issue that left the milestone is removed, as above.
#
# Usage: squad-plan.sh [--update]
# Output: each table, in Markdown, a blank line between two; with --update, after each table, one
#   line: "plan: #371 updated" or "plan: #371 unchanged", then what changed in its sub-issues, as
#   "; sub-issues added: #12, #13", "; sub-issues removed: #9", "; #30 not added: GitHub allows
#   100 sub-issues", past three issues their count, and "; #14 left under its parent #20" for an
#   issue with another parent. A plan issue with no milestone gets one line that says so, and so
#   does one whose milestone GitHub lists without it, in place of its table, and with --update, one
#   whose listing lacks a sub-issue still in the milestone, after its table; with no open plan
#   issue, one line says so, and nothing else.
# Exit: 0 done; 1 GitHub could not be read, or a plan issue or its sub-issues could not be
#   written, with gh's message; 2 bad usage, or not run from a checkout of a project the squad is
#   installed in.
set -u
# jq on Windows ends each line with CRLF, and the shell keeps the CR in what it reads, as in an id
# sent to GitHub, which then refuses it (agent-squad #405): every jq of this script drops it here.
jq() { command jq "$@" | tr -d '\r'; return "${PIPESTATUS[0]}"; }
usage() { sed -n 's/^# Usage: /usage: /p' "$0" >&2; exit 2; }
die() { echo "plan: $*" >&2; exit 1; }
# Each GitHub call goes through squad-timeout.sh, beside this script, which stops it after
# SQUAD_GH_TIMEOUT seconds of wall-clock time (120 when unset, or not a whole number above 0),
# saying so above the run's own message: a call that GitHub never answers fails, as any other
# failure does (agent-squad #430).
gh_seconds="${SQUAD_GH_TIMEOUT:-120}"
[[ "$gh_seconds" =~ ^[1-9][0-9]*$ ]] || gh_seconds=120
gh() { "$(dirname "$0")/squad-timeout.sh" "$gh_seconds" gh "$@"; }
update=false
case "$*" in
  "") ;;
  --update) update=true ;;
  *) usage ;;
esac

# The main checkout, reached through the git directory every worktree shares, keeps install.log.
common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
  || { echo "plan: run it from a checkout of a project the squad is installed in" >&2; exit 2; }
squad="$(dirname "$common")/.agent-squad"
[ -d "$squad" ] || { echo "plan: $(dirname "$common") has no .agent-squad/: the squad is not installed there" >&2; exit 2; }
here="$(dirname "$0")"
now="${SQUAD_NOW:-$(date +%s)}"
markers="<!-- squad-plan:start --> and <!-- squad-plan:end -->"
# GitHub's limit on an issue's sub-issues (its documentation, "Adding sub-issues").
limit=100

# 1. The open plan issues, each with its milestone: `marked`, from squad-steps.jq, tells a plan
#    issue's description, and `plan_parts` splits it around its table. What GitHub answers goes to
#    jq through files of a work directory.
repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner </dev/null)" || die "cannot read the repository, as gh says above"
work="${TMPDIR:-/tmp}"
work="$(mktemp -d "${work%/}/squad-plan.XXXXXX")" || die "cannot make a work directory"
trap 'rm -rf "$work"' EXIT
gh api --paginate --slurp "repos/$repo/issues?state=open&per_page=100" </dev/null > "$work/open.pages" \
  || die "cannot read the open issues, as gh says above"
jq -c -L "$here" 'include "squad-steps"; add // [] | map(select(.pull_request == null) | .body = (.body // "" | gsub("\r"; "")) | select(.body | marked))
  | sort_by(.number)[] | {number, url, body, labels: [.labels[] | {name}],
    milestone: (.milestone | if . then {number, title, url: .html_url} else null end)}' "$work/open.pages" > "$work/plans.jsonl" \
  || die "cannot read the open issues"
if [ ! -s "$work/plans.jsonl" ]; then
  echo "plan: no open issue is a plan issue, whose description holds $markers; no release is in progress"
  exit 0
fi

# 2. What every table shares: the open PRs, and whether the repository tracks SQUAD.md with a
#    Version: line on its default branch, and which.
gh pr list --state open --limit 1000 --json number,isDraft,headRefOid,body,closingIssuesReferences,reviewRequests,statusCheckRollup \
  </dev/null > "$work/open-prs.json" || die "cannot read the open pull requests, as gh says above"
files="$(gh api "repos/$repo/contents" --jq '.[].name' </dev/null)" || die "cannot read the repository's files, as gh says above"
charter=""
if grep -qxF SQUAD.md <<<"$files"; then
  gh api -H 'Accept: application/vnd.github.raw' "repos/$repo/contents/SQUAD.md" </dev/null > "$work/SQUAD.md" \
    || die "cannot read SQUAD.md, as gh says above"
  charter="$(sed -n 's/^> \*\*Version:\*\* \([0-9][0-9]*\).*/\1/p' "$work/SQUAD.md" | head -1)"
fi

# `table <plan issue>` prints the table of the plan issue's milestone, given as its JSON.
table() {
  local plan="$1" number version release=null tagged installed
  number="$(jq -r .milestone.number <<<"$plan")"
  # Its issues, open and closed, each with its id and its parent's URL, if it has one, for the
  # sub-issues; and the PR that closed each closed one, from its closing event: the PR itself,
  # or the PR of the commit that closed it, as a squash merge's commit (QA's finding on PR #377).
  # The closed issues come by pages of 100, as the issues do.
  gh api --paginate --slurp "repos/$repo/issues?milestone=$number&state=all&per_page=100" </dev/null > "$work/issues.pages" \
    || die "cannot read the issues of the milestone, as gh says above"
  jq -c 'add // [] | map(select(.pull_request == null)
    | {number, id, title, state, body: (.body // "" | gsub("\r"; "")), labels: [.labels[] | {name}],
       parent: .parent_issue_url})' \
    "$work/issues.pages" > "$work/issues.json" || die "cannot read the issues of the milestone"
  # A listing without the plan issue itself is one GitHub has not caught up on (agent-squad #634):
  # status 3, for the caller to leave this plan as it is.
  jq -e --argjson plan "$(jq .number <<<"$plan")" 'any(.number == $plan)' "$work/issues.json" >/dev/null || return 3
  # shellcheck disable=SC2016 # the $ are GraphQL's variables
  gh api graphql --paginate --slurp -F owner="${repo%%/*}" -F name="${repo#*/}" -F milestone="$number" -f query='
    query($owner: String!, $name: String!, $milestone: Int!, $endCursor: String) {
      repository(owner: $owner, name: $name) { milestone(number: $milestone) {
        issues(first: 100, states: CLOSED, after: $endCursor) { pageInfo { hasNextPage endCursor } nodes {
          number timelineItems(itemTypes: [CLOSED_EVENT], last: 1) { nodes { ... on ClosedEvent { closer {
            ... on PullRequest { number } ... on Commit { associatedPullRequests(first: 1) { nodes { number } } } } } } }
      } } } } }' \
    </dev/null > "$work/closers.pages" || die "cannot read the PRs that closed the milestone's issues, as gh says above"
  jq -c '[.[].data.repository.milestone.issues.nodes[] | {key: (.number | tostring),
      value: (.timelineItems.nodes[0].closer // {} | .number // .associatedPullRequests.nodes[0].number)}] | from_entries' \
    "$work/closers.pages" > "$work/closers.json" || die "cannot read the PRs that closed the milestone's issues"

  # The open PRs that close one of its issues; the release's version PR, the open PR that names the
  # plan issue ("Part of #N") and closes no issue, the highest-numbered of several, as a list of one
  # or none (agent-squad #384), or that closes none on purpose though GitHub links it to one
  # (agent-squad #461); and the latest verdict on each.
  jq -c -L "$here" --slurpfile issues "$work/issues.json" 'include "squad-steps";
    [$issues[0][].number] as $ours | map(select(any(closes[]; IN($ours[]))))' "$work/open-prs.json" > "$work/prs.json" \
    || die "cannot read the open pull requests"
  jq -c -L "$here" --argjson plan_issue "$(jq .number <<<"$plan")" 'include "squad-steps";
    map(select(version_pr_of($plan_issue))) | sort_by(.number) | .[-1:]' "$work/open-prs.json" > "$work/version-pr.json" \
    || die "cannot read the open pull requests"
  : > "$work/verdicts.jsonl"
  for pr in $(jq -r '.[] | select(.isDraft | not) | .number' "$work/prs.json" "$work/version-pr.json"); do
    gh api --paginate --slurp "repos/$repo/pulls/$pr/reviews" </dev/null > "$work/reviews.json" \
      || die "cannot read the reviews of PR #$pr, as gh says above"
    jq -c -L "$here" --arg n "$pr" 'include "squad-steps"; {($n): latest_verdict}' "$work/reviews.json" >> "$work/verdicts.jsonl" \
      || die "cannot read the reviews of PR #$pr"
  done
  jq -sc 'add // {}' "$work/verdicts.jsonl" > "$work/verdicts.json" || die "cannot read the reviews"

  # The release's own steps, where SQUAD.md has a version and the milestone's title starts with vN:
  # whether the tag and its Release exist, whether the release's timeline is posted on the plan
  # issue, and whether the last install here installed it.
  version="$(jq -r '.milestone.title | capture("^v(?<n>[0-9]+)").n // empty' <<<"$plan")"
  if [ -n "$charter" ] && [ -n "$version" ]; then
    tagged="$(gh api "repos/$repo/git/matching-refs/tags/v$version" --jq "any(.[]; .ref == \"refs/tags/v$version\")" </dev/null)" \
      || die "cannot read the tags, as gh says above"
    gh api --paginate --slurp "repos/$repo/releases?per_page=100" </dev/null > "$work/releases.json" \
      || die "cannot read the Releases, as gh says above"
    # The release that the last install here brought in, from install.log's last line, "<time>
    # <from> -> vN": a release is installed once that one is it, or a later one, which brings it in
    # (agent-squad #462).
    installed="$(tail -1 "$squad/install.log" 2>/dev/null | sed -n 's/.* -> v\([0-9][0-9]*\)$/\1/p')"
    # The timeline's post, once the release is tagged (agent-squad #584): its URL, or null.
    posted=null
    if [ "$tagged" = true ]; then
      gh api --paginate --slurp "repos/$repo/issues/$(jq .number <<<"$plan")/comments?per_page=100" </dev/null > "$work/comments.json" \
        || die "cannot read the comments of the plan issue, as gh says above"
      posted="$(jq -c -L "$here" 'include "squad-steps"; add // [] | timeline_post | .html_url // null' "$work/comments.json")" \
        || die "cannot read the comments of the plan issue"
    fi
    published="$(jq --arg tag "v$version" 'add // [] | any(.[]; .tag_name == $tag)' "$work/releases.json")" \
      || die "cannot read the Releases"
    # The version PR once merged, with the CI of the branch it merged into on its merge, the
    # commit the tag names (agent-squad #604), from its version on main until the Release is
    # published: among the PRs of this repository that reference the plan issue, the merged one
    # that is its version PR, as an open one is, the highest-numbered of several; null when none
    # is. Its CI is branch_ci's, from squad-steps.jq, which release.sh shares.
    merged=null
    if [ "$charter" -ge "$version" ] && [ "$published" = false ]; then
      # shellcheck disable=SC2016 # the $ are GraphQL's variables
      gh api graphql --paginate --slurp -F owner="${repo%%/*}" -F name="${repo#*/}" -F number="$(jq .number <<<"$plan")" -f query='
        query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
          repository(owner: $owner, name: $name) { issue(number: $number) {
            timelineItems(itemTypes: [CROSS_REFERENCED_EVENT], first: 100, after: $endCursor) { pageInfo { hasNextPage endCursor }
              nodes { ... on CrossReferencedEvent { isCrossRepository source { ... on PullRequest {
                number merged body baseRefName closingIssuesReferences(first: 10) { nodes { number } } mergeCommit { oid } } } } } } } } }' \
        </dev/null > "$work/references.pages" || die "cannot read the PRs that reference the plan issue, as gh says above"
      merged="$(jq -c -L "$here" --argjson plan_issue "$(jq .number <<<"$plan")" 'include "squad-steps";
        [.[].data.repository.issue.timelineItems.nodes[] | select(.isCrossRepository == false and .source.merged == true) | .source
          | {number, body, base: .baseRefName, closingIssuesReferences: .closingIssuesReferences.nodes, merge: .mergeCommit.oid}
          | select(version_pr_of($plan_issue))] | sort_by(.number) | last' "$work/references.pages")" \
        || die "cannot read the PRs that reference the plan issue"
      if [ "$merged" != null ]; then
        gh api --paginate --slurp "repos/$repo/actions/runs?head_sha=$(jq -r .merge <<<"$merged")&branch=$(jq -r .base <<<"$merged")&per_page=100" \
          </dev/null > "$work/runs.pages" || die "cannot read the CI on the version PR's merge, as gh says above"
        merged="$(jq -c -L "$here" --argjson merged "$merged" 'include "squad-steps"; $merged + {ci: ([.[].workflow_runs[]] | branch_ci)}' \
          "$work/runs.pages")" || die "cannot read the CI on the version PR's merge"
      fi
    fi
    release="$(jq -nc --argjson charter "$charter" --argjson version "$version" --argjson tagged "$tagged" --argjson by "${installed:-null}" \
      --argjson published "$published" --argjson posted "$posted" --argjson merged "$merged" \
      '{charter: $charter, version: $version, tagged: $tagged, published: $published, merged: $merged,
        posted: $posted, installed: ($by != null and $by >= $version), installed_by: $by}')" || die "cannot read the Releases"
  fi

  # The table, in the CEO's format (agent-squad #370): a title line, then one row per issue, then
  # the release's own steps, all in English; the CTO translates the cells in its terminal.
  jq -nr -L "$here" --slurpfile issues "$work/issues.json" --slurpfile prs "$work/prs.json" \
    --slurpfile version_prs "$work/version-pr.json" --slurpfile verdicts "$work/verdicts.json" \
    --slurpfile closers "$work/closers.json" --argjson plan "$plan" --argjson release "$release" --argjson now "$now" '
    include "squad-steps";
    $issues[0] as $issues | $prs[0] as $prs | $version_prs[0][0] as $version_pr | $verdicts[0] as $verdicts
    | $closers[0] as $closers
    | def labelled($end): any(.labels[].name; endswith($end));
    def plan_issue: .body | marked;
    def priority: if labelled("P1") then 1 elif labelled("P2") then 2 elif labelled("P3") then 3 else 4 end;
    # A title short enough for a phone, cut at a word, and safe in a table cell.
    def short: (if length > 48 then (.[0:47] | sub(" [^ ]*$"; "")) + "…" else . end) | gsub("\\|"; "\\|");
    # A PR'"'"'s CI, from its checks: failed, running, passed, or none.
    def ci: [(.statusCheckRollup // [])[] | if .__typename == "StatusContext" then .state
               elif .status == "COMPLETED" then .conclusion else "PENDING" end] as $results
      | if $results == [] then "no CI"
        elif any($results[]; IN("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE")) then "CI ❌"
        elif any($results[]; IN("PENDING", "EXPECTED")) then "CI ⏳"
        else "CI ✅" end;
    # An open PR: where it stands, with its head and its CI, and its next step and whose it is, the
    # step the stall detector gives a PR.
    def pr_cells:
      $verdicts[.number | tostring] as $v | pr_step($verdicts) as $step
      | {state: ("👀 PR #\(.number) "
          + (if .isDraft then "draft" elif $v == null or $v.commit != .headRefOid then "in review"
             elif $v.verdict == "APPROVED" then "approved" else "changes requested" end)
          + " (`\(.headRefOid[0:7])`), \(ci)"),
         next: (if $step.owner == "requested" then $step.short else "\($step.owner): \($step.short)" end)};
    # The version PR: as any open PR, and with each issue that GitHub links it to, which its merge
    # would close, named, and its author'"'"'s next step: to close on purpose, as "Closes #N", what it
    # means to close, and to unlink the rest (agent-squad #461, #475).
    def version_cells:
      pr_cells as $cells | (stray_links | map("#\(.)") | join(", ")) as $stray
      | if $stray == "" then $cells
        else {state: "\($cells.state), ⚠️ GitHub links it to \($stray), which its merge would close",
              next: "\(author // "CTO"): Closes #N if meant, else unlink \($stray)"} end;
    # An issue: where it stands, and its next step and whose it is. Its open PR, the latest that
    # closes it, stands for it.
    def row:
      . as $issue | owner as $owner
      | ([$prs[] | select(any(closes[]; . == $issue.number))] | sort_by(.number) | last) as $pr
      | (if .state == "closed" then
           {state: ("✅ closed" + ($closers[.number | tostring] // null | if . then " by PR #\(.)" else "" end)), next: "—"}
         elif labelled("needs-ceo") then {state: "👨🏻‍💼 waits for the CEO", next: "CEO: decide"}
         elif labelled("status:blocked") then {state: "⛔ blocked", next: "\($owner // "CTO"): unblock it"}
         elif $pr != null then $pr | pr_cells
         elif labelled("status:in-progress") then issue_step as $step | {state: "🚧 in progress", next: "\($step.owner): \($step.short)"}
         elif labelled("status:in-review") then issue_step as $step | {state: "👀 in review, no open PR", next: "\($step.owner): \($step.short)"}
         elif $owner == null then {state: "⚪ not started", next: "CTO: give it an owner"}
         else {state: "⚪ not started", next: "\($owner): start it"} end)
      | {step: "#\($issue.number) \($issue.title | short)", who: ($owner // "—")} + .;
    ($issues | map(select(plan_issue | not))) as $items
    # What a step that cannot start yet waits for: the open issues, by number, or how many, past three.
    | ($items | map(select(.state == "open")) | sort_by(.number) | map("#\(.number)")) as $open
    | (if $open == [] then null elif ($open | length) > 3 then "waits for \($open | length) issues"
       else "waits for \($open | join(", "))" end) as $waits
    | ($plan | labelled("needs-ceo")) as $asked
    # The plan'"'"'s own steps (SQUAD.md §3, agent-squad #560): each checklist line of the plan
    # issue'"'"'s description, outside its markers, its fenced code and its HTML comments, that starts
    # with the role that takes it, as "- [ ] CEO: read the README", done once ticked. A fence closes
    # only on a line of its own character, at least as long, as Markdown has it (QA'"'"'s finding on
    # PR #570).
    | def checklist: reduce splits("\n") as $line ({in: null, steps: []};
        if .in == "comment" then (if $line | test("-->") then .in = null else . end)
        elif .in != null then .in as $fence | (if $line | test("^\\s*" + $fence + "+\\s*$") then .in = null else . end)
        elif $line | test("^\\s*(```|~~~)") then .in = ($line | capture("^\\s*(?<fence>`{3,}|~{3,})").fence)
        elif ($line | test("<!--")) and ($line | test("<!--.*-->") | not) then .in = "comment"
        else .steps += [$line | capture("^\\s*[-*+]\\s+\\[(?<tick>[ xX])\\]\\s+(?<who>CEO|CTO|DEV|QA):\\s*(?<what>\\S.*?)\\s*$")] end)
      | .steps | map({who, what, done: (.tick != " ")});
    ($plan.body | plan_parts | .before + .after | checklist) as $checklist
    # A role as a cell names it: the CEO, the CTO, DEV, QA.
    | def role: if IN("CEO", "CTO") then "the \(.)" else . end;
    # A step'"'"'s row: done once ticked; else waiting for the open issues, then for its role: a CEO
    # step is asked with needs-ceo on the plan issue. It waits for no version PR, which waits for it
    # (agent-squad #649).
    def step_row:
      {step: (.what | short), who}
      + (if .done then {state: "✅ done", next: "—"}
         elif $waits then {state: "⚪ \($waits)", next: "—"}
         elif .who != "CEO" then {state: "⏳ waits for \(.who | role)", next: "\(.who): \(.what | short)"}
         elif $asked then {state: "⏳ waits for the CEO", next: "CEO: \(.what | short)"}
         else {state: "⚪ not asked yet", next: "CTO: ask the CEO"} end);
    # The release'"'"'s own steps where the repository tracks SQUAD.md with a Version: line: the plan'"'"'s
    # steps, the version PR, then the tag, the Release, the timeline'"'"'s post, linked once it is
    # there, and the install. The version PR waits for the open issues, then for each step not
    # ticked, named by its row (agent-squad #649); while it is open, it shows as an issue'"'"'s PR
    # does. The tag waits for the version PR, then for the open issues, as one opened after the
    # version PR'"'"'s merge would be missing from it (agent-squad #651), then for main'"'"'s CI on its
    # merge to pass, and so does the Release (agent-squad #604). Elsewhere, the plan'"'"'s steps alone.
    (if $release == null then [$checklist[] | step_row]
       else
         ($release.charter >= $release.version) as $versioned
         | [$checklist | to_entries[] | select(.value.done | not) | .key + ($items | length) + 1] as $unticked
         | ($unticked | if length > 3 then "\(length) steps" elif length > 1 then "steps \(map(tostring) | join(", "))"
                        else "step \(.[0])" end) as $unticked_names
         | [$checklist[] | step_row]
           + [{step: "Version PR", who: "CTO"}
            + (if $versioned then {state: "✅ done", next: "—"}
               elif $version_pr != null then $version_pr | version_cells
               elif $waits then {state: "⚪ \($waits)", next: "—"}
               elif $unticked != [] then {state: "⚪ waits for \($unticked_names)", next: "—"}
               else {state: "⚪ not started", next: "CTO: open it"} end)]
           # main'"'"'s CI on the version PR'"'"'s merge, the commit the tag names
           # (agent-squad #604): ✅ passed, ⏳ running, ❌ failed, ⚪ not run, or not run as far
           # as the plan can tell, when no merged PR is the version PR; and the CTO'"'"'s step
           # until it has passed.
           + [{passed: "✅", running: "⏳", failed: "❌", none: "⚪"}[$release.merged.ci.state // "none"] as $ci
            | ($release.merged | if . == null then "main'"'"'s CI ⚪, no merged version PR"
               else "main'"'"'s CI \($ci) on `\(.merge[0:7])`" end) as $main_ci
            | {"✅": null, "⏳": "—", "❌": "CTO: make main'"'"'s CI pass", "⚪": "CTO: check main'"'"'s CI"}[$ci] as $ci_next
           # An install by a later release names it.
            | (if $release.installed and $release.installed_by > $release.version then " by v\($release.installed_by)" else "" end) as $by_later
            | ($release.tagged and $release.published and $release.posted != null and $release.installed) as $done
            | {step: "Tag, Release, install here", who: "CTO",
             state: (if $done then "✅ done, [timeline](\($release.posted))\(if $by_later == "" then "" else ", installed\($by_later)" end)"
                     elif ($release.tagged | not) and ($versioned | not) then "⚪ waits for the version PR"
                     elif ($release.tagged | not) and $waits != null then "⚪ \($waits)"
                     elif ($release.tagged | not) and $unticked != [] then "⚪ waits for \($unticked_names)"
                     elif ($release.tagged | not) and $ci == "✅" then "⚪ not tagged yet, \($main_ci)"
                     elif $release.tagged | not then "\(if $ci == "⏳" then "⏳" else "⚠️" end) not tagged yet, \($main_ci)"
                     else "⏳ tag ✅, \(if $release.published then "" else "CI \($ci), " end)Release \(if $release.published then "✅" else "⚪" end), timeline \(if $release.posted then "[✅](\($release.posted))" else "⚪" end), install \(if $release.installed then "✅\($by_later)" else "⚪" end)" end),
             next: (if $done then "—"
                    elif ($release.tagged | not) and (($versioned | not) or $waits != null or $unticked != []) then "—"
                    elif ($release.published | not) and $ci_next != null then $ci_next
                    elif $release.tagged | not then "CTO: tag it"
                    elif $release.published | not then "CTO: publish the Release"
                    elif $release.posted == null then "CTO: post the timeline" else "CTO: install it here" end)}]
       end) as $steps
    | ($items | sort_by(priority, .number) | map(row)) + $steps
    | "🗺️ **[\($plan.milestone.title)](\($plan.milestone.url))** · \($items | map(select(.state == "closed")) | length) of \($items | length) issues closed · updated \($now | strflocaltime("%Y-%m-%d %H:%M"))",
      "",
      "| | 📌 Step | 👤 Who | 🚦 State | ⏭️ Next |",
      "|---|---|---|---|---|",
      (to_entries[] | "| \(.key + 1) | \(.value.step) | \(.value.who) | \(.value.state) | \(.value.next) |")' \
    || die "cannot build the table"
}

# `rewrite <plan issue> <table>` writes the table between the plan issue's markers, when it changed
# with its time left out, and says which: "updated" or "unchanged". The rest of the description is
# written as it was, but for the blank lines at its end, which it drops, whitespace-only ones
# included, keeping the newline of the last line that is not blank; and it adds no newline of its
# own, which jq -r would (agent-squad #615).
rewrite() {
  local number
  number="$(jq -r .number <<<"$1")"
  jq -j -L "$here" --arg table "$2" 'include "squad-steps"; .body | plan_parts as $parts
    | def timeless: gsub(" · updated [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}"; "") | ltrimstr("\n") | rtrimstr("\n");
    if ($parts.table | timeless) == ($table | timeless) then empty
    else $parts.before + "<!-- squad-plan:start -->\n" + $table + "\n<!-- squad-plan:end -->\n" + $parts.after | .[1:-1]
      | sub("\n[ \t\n]*\\z"; "\n") end' \
    <<<"$1" > "$work/body.md"
  if [ ! -s "$work/body.md" ]; then
    echo unchanged
  else
    gh issue edit "$number" --body-file "$work/body.md" </dev/null >/dev/null || die "cannot write the plan issue #$number, as gh says above"
    echo updated
  fi
}

# `sub_issue_now <plan issue> <id>` prints "yes" when the issue of that id is, as GitHub reads now,
# a sub-issue of the plan issue, and "no" when it is not; when GitHub cannot be read, nothing.
sub_issue_now() {
  gh api --paginate --slurp "repos/$repo/issues/$1/sub_issues?per_page=100" </dev/null 2>/dev/null > "$work/now.pages" || return 1
  jq -r --argjson id "$2" 'if add // [] | any(.id == $id) then "yes" else "no" end' "$work/now.pages"
}

# `lagging <plan issue>` prints the plan issue's sub-issues of this repository that the milestone's
# listing, as table() last read it, leaves out while GitHub, reading each on its own, still has
# them in the milestone: a listing that has not caught up (agent-squad #638). A sub-issue that left
# the milestone prints nothing, and adopt() removes it. Sub-issues that cannot be read print
# nothing either: adopt() reads them again, says so, and writes none. An issue that cannot be read
# on its own stops the run, as the table's other reads do.
lagging() {
  local number milestone sub
  number="$(jq -r .number <<<"$1")" milestone="$(jq -r .milestone.number <<<"$1")"
  gh api --paginate --slurp "repos/$repo/issues/$number/sub_issues?per_page=100" </dev/null > "$work/lag.pages" 2>/dev/null \
    || return 0
  for sub in $(jq -r --arg repo "$repo" --slurpfile listed "$work/issues.json" 'add // [] | .[]
      | select((.repository_url // "") | endswith("/repos/" + $repo)) | select(.id | IN($listed[0][].id) | not) | .number' \
      "$work/lag.pages"); do
    gh api "repos/$repo/issues/$sub" </dev/null > "$work/lag.json" || die "cannot read #$sub, as gh says above"
    if jq -e --argjson milestone "$milestone" '.milestone.number == $milestone' "$work/lag.json" >/dev/null; then echo "#$sub"; fi
  done
}

# `adopt <plan issue>` makes the plan issue's sub-issues its milestone's issues, as table() last
# read them (agent-squad #391), and says what changed, as the end of the plan issue's line: the
# issues it added, the sub-issues it removed, the issues GitHub's limit keeps out, and each issue
# left under another parent. A sub-issue or a parent of another repository is named with it.
adopt() {
  local number pair
  number="$(jq -r .number <<<"$1")"
  gh api --paginate --slurp "repos/$repo/issues/$number/sub_issues?per_page=100" </dev/null > "$work/subs.pages" \
    || die "cannot read the sub-issues of #$number, as gh says above"
  jq -c --arg plan "$(jq -r .url <<<"$1")" --arg repo "$repo" --argjson limit "$limit" --slurpfile subs "$work/subs.pages" -L "$here" 'include "squad-steps";
    # An issue as the line names it, from its repository and number: "#12", or "owner/name#12".
    def named($r; $n): if $r == $repo then "#\($n)" else "\($r)#\($n)" end;
    ($subs[0] | add // [] | map({id, number, name: named(.repository_url // "" | sub("^.*/repos/"; ""); .number)})) as $subs
    | map(select(.body | marked | not) | {id, number, name: "#\(.number)", parent}) | sort_by(.number) as $items
    | [$subs[] | select(.id | IN($items[].id) | not)] as $remove
    | [$items[] | select(.parent == null and (.id | IN($subs[].id) | not))] as $missing
    | ([$limit - ($subs | length) + ($remove | length), 0] | max) as $room
    | {add: $missing[:$room], full: $missing[$room:], remove: ($remove | sort_by(.name)),
       others: [$items[] | select(.parent != null and .parent != $plan)
         | .parent |= (capture("/repos/(?<r>[^/]+/[^/]+)/issues/(?<n>[0-9]+)$") | named(.r; .n))]}' \
    "$work/issues.json" > "$work/adopt.json" || die "cannot read the sub-issues of #$number"
  # A run at the same time as this one, such as a stall-watch pass and another agent's
  # squad-set-status.sh, may make the same write first, and GitHub then refuses this one
  # (agent-squad #562). A refused write whose sub-issue is already where it would have put it is
  # done: gh's message is dropped, and the line leaves it out, since another run made it. Any other
  # refusal stops the run with gh's message.
  done_by_another=""
  for pair in $(jq -r '.remove[] | "\(.name):\(.id)"' "$work/adopt.json"); do
    gh api -X DELETE "repos/$repo/issues/$number/sub_issue" -F sub_issue_id="${pair##*:}" </dev/null >/dev/null 2>"$work/gh.err" \
      && continue
    if [ "$(sub_issue_now "$number" "${pair##*:}")" = no ]; then done_by_another+=" ${pair##*:}"; continue; fi
    cat "$work/gh.err" >&2
    die "cannot remove ${pair%:*} from the sub-issues of #$number, as gh says above"
  done
  for pair in $(jq -r '.add[] | "\(.number):\(.id)"' "$work/adopt.json"); do
    gh api -X POST "repos/$repo/issues/$number/sub_issues" -F sub_issue_id="${pair#*:}" </dev/null >/dev/null 2>"$work/gh.err" \
      && continue
    if [ "$(sub_issue_now "$number" "${pair#*:}")" = yes ]; then done_by_another+=" ${pair#*:}"; continue; fi
    cat "$work/gh.err" >&2
    die "cannot add #${pair%%:*} to the sub-issues of #$number, as gh says above"
  done
  jq -r --argjson limit "$limit" --arg others "$done_by_another" '# The issues a line names: each, or past three, how many.
    def names: if length > 3 then "\(length) issues" else map(.name) | join(", ") end;
    # The writes another run made first are left out.
    ($others | [splits(" +") | select(. != "") | tonumber]) as $others
    | .add |= map(select(.id | IN($others[]) | not)) | .remove |= map(select(.id | IN($others[]) | not))
    | [(if .add != [] then "sub-issues added: \(.add | names)" else empty end),
     (if .remove != [] then "sub-issues removed: \(.remove | names)" else empty end),
     (if .full != [] then "\(.full | names) not added: GitHub allows \($limit) sub-issues" else empty end),
     (.others[] | "\(.name) left under its parent \(.parent)")] | map("; " + .) | join("")' "$work/adopt.json"
}

# 3. Each plan issue's table, and with --update, the table written into it and its sub-issues kept
#    in step, on one line. Sub-issues that cannot be read or written leave the other plans to be
#    written, and the run exits 1 at its end.
first=true failed=false
while IFS= read -r plan; do
  $first || echo
  first=false
  if [ "$(jq -r .milestone <<<"$plan")" = null ]; then
    echo "plan: #$(jq -r .number <<<"$plan") is a plan issue with no milestone, so it has no table"
    continue
  fi
  text="$(table "$plan")"
  status=$?
  if [ "$status" -eq 3 ]; then
    echo "plan: #$(jq -r .number <<<"$plan") left as it is: GitHub listed its milestone without the plan issue itself, as it may for a moment after the milestone changes; the next run reads it again"
    continue
  fi
  [ "$status" -eq 0 ] || exit 1
  echo "$text"
  if $update; then
    lagged="$(lagging "$plan")" || exit 1
    if [ -n "$lagged" ]; then
      echo "plan: #$(jq -r .number <<<"$plan") left as it is: GitHub listed its milestone without $(paste -sd, - <<<"$lagged" | sed 's/,/, /g'), which it still has there when read on its own; the next run reads it again"
      continue
    fi
    written="$(rewrite "$plan" "$text")" || exit 1
    related="$(adopt "$plan")" || failed=true
    echo "plan: #$(jq -r .number <<<"$plan") $written$related"
  fi
done < "$work/plans.jsonl"
! $failed || exit 1
