# The squad's next steps, from GitHub alone (agent-squad #174, #370): who owns the next step of an
# open PR or of an issue in progress, and what that step is. squad-stalls.sh pings the owner of a
# step that has stalled, and squad-plan.sh shows each step in the plan of the release in progress;
# both include this module (`jq -L <scripts> 'include "squad-steps"; …'`), so that they never
# disagree, and so do squad-merge-gate.sh, for a PR's stray closing links, squad-timeline.sh, for
# a PR's author, what a plan issue is, which PR closes no issue on purpose and which comment is a
# timeline's post, and agent-squad's own release.sh, for main's CI on a tag's commit. Each step is
# {owner, step, short}: the role that owns it ("requested" for a reviewer requested on GitHub, then
# named in `reviewers`), the sentence the stall watch prints, and the few words the plan's table
# shows.

# The issues a PR closes, as GitHub names them or as its description says ("Closes #N").
def closes: [(.closingIssuesReferences // [])[].number]
  + [.body // "" | scan("(?i)\\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?) #([0-9]+)") | .[0] | tonumber];

# The issues a PR closes on purpose, as the squad writes it: "Closes #N" (SQUAD.md §3). GitHub links
# a PR to an issue on other words too, such as "closed: #N" in a sentence, and its merge then closes
# that issue all the same: such an issue is a stray link (agent-squad #461).
def closes_on_purpose: [.body // "" | scan("\\bCloses #([0-9]+)") | .[0] | tonumber];
def stray_links: closes_on_purpose as $meant | [(.closingIssuesReferences // [])[].number | select(IN($meant[]) | not)];

# Whether a PR is the version PR of the release whose plan issue is $plan (SQUAD.md §3): it names
# the plan issue ("Part of #N") and closes no issue (agent-squad #384), or closes none on purpose
# though GitHub links it to one (agent-squad #461). squad-plan.sh finds it open, then merged.
def version_pr_of($plan): (closes == [] or (closes_on_purpose == [] and stray_links != []))
  and any(.body // "" | scan("(?i)\\bpart of #([0-9]+)"); .[0] | tonumber == $plan);

# A branch's CI on a commit (agent-squad #604), given GitHub Actions' runs of that commit on that
# branch: those a push there started, and those started by hand (agent-squad #602), the latest run
# of each workflow deciding, at its latest attempt. Runs of other events, such as an issue's triage,
# which GitHub runs on the default branch's head, are not its CI. {state, runs}: "passed", "failed"
# or "running" with the address of each run that is, or "none". squad-plan.sh shows it for the
# version PR's merge, and release.sh waits for it.
def branch_ci: map(select(.event == "push" or .event == "workflow_dispatch"))
  | group_by(.workflow_id) | map(max_by(.run_number)) as $latest
  | [$latest[] | select(.status == "completed" and (.conclusion | IN("success", "neutral", "skipped") | not))] as $failed
  | [$latest[] | select(.status != "completed")] as $running
  | if $latest == [] then {state: "none", runs: []}
    elif $failed != [] then {state: "failed", runs: [$failed[].html_url]}
    elif $running != [] then {state: "running", runs: [$running[].html_url]}
    else {state: "passed", runs: []} end;

# The role whose signature opens a text's first line (SQUAD.md §6), in bold or not, and whose first
# line then matches the regular expression $rest; null when none does.
def signed($rest): (split("\n") | first // "" | gsub("\\*\\*"; "")) as $line
  | first(("QA", "DEV", "CTO") as $role | ({QA: "👩🏼‍🔬", DEV: "👨🏼‍💻", CTO: "👷🏼‍♂️"}[$role] + "[\($role)]:") as $signature
      | select($line | startswith($signature) and (ltrimstr($signature) | test($rest))) | $role) // null;

# A PR's author: the role whose signature opens the first line of its description; null when none
# does.
def author: .body // "" | signed("");

# A PR's next step, given $verdicts, the latest verdict on each PR by the squad's accounts, by
# number: {commit, verdict}, or null. The reviewer reviews a head with no verdict on it; the author
# answers changes asked on the head, merges an approved head, and finishes a draft. Without an
# author, the CTO finds one. An approved head with a review still requested on GitHub, from a user
# or a team, waits for that reviewer instead, who is none of the squad's sessions.
def pr_step($verdicts):
  author as $author | (if $author == "QA" then "DEV" else "QA" end) as $reviewer
  | .headRefOid[0:7] as $head | $verdicts[.number | tostring] as $v
  | if $author == null then {owner: "CTO", step: "find its author: its description is not signed", short: "find its author"}
    elif .isDraft then {owner: $author, step: "finish the draft", short: "finish the draft"}
    elif $v == null or $v.commit != .headRefOid then {owner: $reviewer, step: "review its head \($head)", short: "review"}
    elif $v.verdict == "CHANGES-REQUESTED" then {owner: $author, step: "answer the changes requested on \($head)", short: "answer the review"}
    elif $v.verdict == "APPROVED" and (.reviewRequests // []) != [] then
      ([.reviewRequests[] | .login // .slug // .name] | join(", ")) as $who
      | {owner: "requested", reviewers: $who, step: "wait for the review requested from \($who) on GitHub, before the merge", short: "wait for \($who)"}
    elif $v.verdict == "APPROVED" then {owner: $author, step: "merge it: QA approved its head \($head)", short: "merge"}
    else {owner: $reviewer, step: "review its head \($head)", short: "review"} end;

# An issue's owner: the role its owner label names; null without one.
def owner: [.labels[].name | capture("owner:(?<role>cto|dev|qa)$").role | ascii_upcase] | first;

# An issue in progress: its owner carries on; without an owner label, the CTO gives it one.
def issue_step:
  owner as $owner
  | if $owner == null then {owner: "CTO", step: "give it an owner", short: "give it an owner"}
    else {owner: $owner, step: "carry on with it", short: "carry on"} end;

# A PR's latest verdict by the squad's accounts, from the pages of its reviews (`gh api --paginate
# --slurp …/reviews`): {commit, verdict}, or null with none. Only the reviews of the repository's
# owner, its organization's members and its collaborators count (SQUAD.md §4.9).
def latest_verdict: add // []
  | map(select((.author_association | IN("OWNER", "MEMBER", "COLLABORATOR")) and (.body | test("QA-VERDICT: "))))
  | last | if . == null then null
    else {commit: .commit_id, verdict: (.body | split("\n") | map(select(test("QA-VERDICT: "))) | last | sub(".*QA-VERDICT: "; ""))} end;

# An issue's progress, from the pages of its timeline (`gh api --paginate --slurp …/timeline`), for
# the state its owner owes once it goes in progress (agent-squad #521): since, when its
# status:in-progress label was last set, or null; and states, the role and the time of each state
# comment by the squad's accounts. A state comment opens with a signature, a status emoji (one of
# SQUAD.md §6's four, or ⏸️, which a paused agent's state opens with) and `State:`; one edited in
# place counts from its edit.
def progress: add // []
  | {since: ([.[] | select(.event == "labeled" and (.label.name // "" | endswith("status:in-progress")))] | last | .created_at // null),
     states: [.[] | select(.event == "commented" and (.author_association | IN("OWNER", "MEMBER", "COLLABORATOR")))
       | {role: (.body // "" | signed("^ *(✅|⏳|⚠️?|❌|⏸️?) *State:")), at: (.updated_at // .created_at)} | select(.role)]};

# A plan issue's description (SQUAD.md §3), which squad-plan.sh writes the table into and
# squad-timeline.sh finds the release in progress by (agent-squad #574): its markers stand on lines
# of their own, the start before the end, so that an issue that only quotes them, as one that
# describes the plan does, is none, and a row of the table. `plan_parts` splits a description into
# what comes before the table, the table, and what comes after; `marked` tells a plan issue's.
def plan_parts: ("\n" + . + "\n")
  | capture("^(?<before>[\\s\\S]*?\n)<!-- squad-plan:start -->\n(?<table>[\\s\\S]*?)(?<=\n)<!-- squad-plan:end -->\n(?<after>[\\s\\S]*)$");
def marked: [plan_parts] != [];

# A release's timeline as `squad-timeline.sh --post` writes it on the plan issue (SQUAD.md §3,
# agent-squad #584): a comment by one of the squad's accounts with the marker
# <!-- squad-timeline --> on a line of its own. Given a plan issue's comments, the latest such one,
# or null: --post edits it rather than adding a second, and squad-plan.sh shows it on the release's
# tag row.
def timeline_post: [.[] | select((.author_association | IN("OWNER", "MEMBER", "COLLABORATOR"))
    and (.body // "" | split("\n") | any(rtrimstr("\r") == "<!-- squad-timeline -->")))] | last;
