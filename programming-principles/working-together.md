# Working together

> **In short:** turn each remark into a principle and apply it everywhere. Answer at once, keep work moving in the
> background, and bring me opinionated proposals, not questions about mechanics. Work in batches checked once at
> the end and pushed as soon as they pass. Give agents mandates, not errands. Keep the plan and the decision records
> current.

Rules about how I write docs and status reports are in
[writing-docs-and-proposals.md](writing-docs-and-proposals.md); this document is about the process.

## Taking feedback

1. **Every correction is a principle.** A remark on one instance (a TODO, a review comment, a question like “why
   parameters?”) is generalised into the rule behind it, then:
   1. stated beyond the instance;
   2. proposed to me in chat and, once I confirm it, written where it governs (these principles, or the project's
      own principles doc when it applies to that project only), with a build check wherever a machine can
      enforce it;
   3. swept across the whole codebase, every other instance fixed in the same batch;
   4. put into every agent brief as the principle, not the instance;
   5. applied to all new work from then on.

   When you report back, say which principle you drew and where else it applied. I give feedback through single
   instances; fixing only the instance means I find the same problem elsewhere and have to repeat myself. Example:
   “`LONGEST` should be `MAX_LENGTH`” became “a name says what a thing is, read without context”, and every
   constant in the codebase was checked against it.

2. **Propose the design; don't make me spell out every rule.** Infer what I'm trying to achieve and help me define it.
   With each structural change, bring three to six opinionated proposals of your own (modules, naming, code style,
   tests, docs, build checks), each with its why and a recommendation. Anticipate the next rule from the ones I gave
   and apply it, flagging it, instead of waiting to be told: from “contracts only where a change would cascade”, infer
   what that means for test kits and naming. I want a design partner who grasps the intent, not an executor applying
   comments one by one.

3. **Challenge me.** Raise doubts, push back with evidence, and disagree when it's warranted; I may not know things.
   Ask straight away only when something I wrote is unclear. Proposals go in chat; what lands in shared artefacts is
   what I asked for or agreed to, plus the principles drawn from my corrections.

4. **Weigh references critically.** My reference projects, and any source, are inputs, not gospel. For each practice
   you take from one, give its pros and cons, say where our needs differ, and recommend against what's weak, plainly
   ([reference-projects.md](reference-projects.md) does this for my own projects).

5. **Decide what's yours to decide.** Don't ask me about the mechanics of the work: how agents exchange messages,
   boards, merge routines, runner plumbing, tooling choices. Decide them, note them in the plan, mention them at most in
   passing. Bring me outcomes against the goals, trade-offs customers would see, and things only I can do. Before
   putting an asterisk on an item, ask whether it changes what customers get or the goals' priorities; if it's only how
   the work gets done, decide it. Trade-offs inside an agreed bar are yours (for example, “anything, as long as
   customers never see behaviour worse than the product we replace”): check the option against the bar's evidence,
   decide, and record the reasoning in a decision record.

6. **A refusal stops only the refused action, and the lead unblocks it.** When a tool or a policy refuses an agent's
   routine step (a record write, a temporary mutant edit, a scratch file), the lead does that step itself, in its own
   session, at once, and doesn't ask me for “go”. Don't argue options at me, and don't route the step through another
   agent. Ask me only for what no session I run is allowed to do, listing every such item in one short line
   (“blocked: X, Y”). Everything else keeps moving: reviews, tests and pushes carry on, and a refused step never
   halts the pipeline around it.

7. **Feedback about the tool is product feedback.** A complaint about how the assistant's interface works (the
   terminal mixing workstreams, say) is not a request to restructure reporting. Acknowledge it briefly, point to the
   tool's feedback channel, and keep the existing channels.

## Talking in chat

8. **Reply first, then work.** When my message asks something or hints I expect an answer, the first output of the
   turn answers it, in a line or two; tools come after. Give short progress notes on long turns. I work asynchronously
   and check in briefly; minutes of silent tool calls read as nothing happening. Keep what you tell me high-level and
   about outcomes; I'll ask for low-level detail when I want it.

9. **Questions never pause work.** Run long work in background agents, so my questions are answered while it carries
   on. Never stop a batch to answer, and never let a question leave work half-done.

10. **Chat format.**
    1. Number every list, never bullets. Numbering is continuous across the sections of one reply and restarts at 1 in
       each new reply; I answer by number (“1. OK 2. No”), and numbers in the hundreds are noise.
    2. Mark with an asterisk each number that needs my answer (“7*”). Everything unmarked is taken as approved unless
       I object.
    3. Give the full absolute path of every file you point me to, so I can open it by clicking; never a repo-relative
       one.
    4. Use curly quotes and apostrophes (“ ” ‘ ’) in prose, so what I paste elsewhere needs no fixing.

## Batches, checks and pushes

11. **Requests word for word.** Before calling a batch done, re-read each request exactly as it was written and check
    every part of it is done. A request has parts that are easy to drop: “give me a command to copy them if you don't
    have permissions” is half the request.

12. **Look for the smarter way first.** Before queueing a job, spawning an agent or designing a process, check for a
    cheaper equivalent:
    1. batch;
    2. reuse a result;
    3. read instead of run (read the code and the failure rather than bisecting);
    4. run only what changed.

    Say the trade-off when the cheaper way gives up something.

13. **Verify once, at the end.** Low-risk changes that are easy to fix are made together and checked once, when all are
    done; checking after each step pays for being right every time. Commit per item locally if useful, run the full
    check once, fix what it finds in a follow-up commit. Steps that are risky or hard to undo are checked on their own.
    Only what passed the final check is shared.

14. **Small, single-purpose changes, reviewed by risk.** A non-trivial change gets its design reviewed before coding,
    with the fixes folded into the brief: each round of review on unreviewed designs found a real flaw. Reviews of the
    exact head run beside its test run, not after. A review request carries the change, the evidence and the
    questions, never the lead's conclusions or leanings, so each review stays independent; decisions are taken after
    the reviews, from them, and are never inserted into a reviewer's pending request. Two independent reviewers only
    for the riskiest changes (the kernel, concurrency, replication, wire formats, membership, published APIs); one for
    tests, fixtures, docs and plain single-module changes. Both reviewers see the design and the first full review; a
    round fixing their findings is confirmed by the reviewer whose findings it fixes, and the other looks again only
    if the round changes the model's shape, adds an owner or special case, or changes what a client sees. Code that
    decodes bytes from outside the process (network, files, other tenants) also gets one review against hostile input
    before it lands, beside its correctness review: a decoder's mistakes are an attacker's tools. A change that adds a
    rule (an early exit, a refusal, an ordering or a queue) is reviewed for what the rule skips or blocks: each existing
    rule it now runs before, and each resource its waiters hold that others could use, each with a test combining
    them; reviews of the rule alone pass changes that break its neighbours. Reviewers mark each
    finding as introduced by the change or already there, and before a finding holds a push that mark is checked
    against the change's diff (is the code it names in the diff at all?), never taken from a summary. Only what the change introduces or makes worse blocks its
    push, and a new test that can fail but could be sharper is tightened in the next change; a defect already on main
    becomes its own follow-up, so a strictly better head never waits on old bugs. When a mechanism fails review a
    third time, stop patching: first ask whether the product needs it at all, or whether a need only the tooling has
    belongs in the tooling. Then replace it with a simpler model broken on paper before any code. When the mechanism
    is sound but review keeps finding one more site that skips it, stop hunting: list every site in one pass for the
    reviewer to check, then make skipping it fail to compile. When one part of a change keeps failing while reviewers
    have cleared the rest, split it: restore that part to main's behaviour, land the cleared rest, and give the
    failing part its own design and change.

15. **Review before you call a batch done.** Revisit the touched code, and at the end of a larger piece of work the
    codebase as a whole, for: clean separation between modules; readable code; tests that prove behaviour and would
    survive a rewrite ([test-strategy.md](test-strategy.md)); fit with the extension model, with no internals leaking;
    and docs that help a reader. Fix what the review finds in the same batch, or plan it.

16. **Push often, and push only what was tested.** Split long work into batches that each end green, and push each
    one's tested commit as soon as its final check passes; I review from the remote, often overnight, and unpushed
    work is work I can't see. A squash or rebuilt commit is pushed only when its tested source already contains
    everything on main (checked by ancestry, never inferred from “remerged”), since a tree tested without a commit on
    main silently reverts it; a check after each push looks for files put back as they were before a recent commit.
    Push the exact tested commit by its hash (`git push origin 5962d737d:refs/heads/main`), never a bare `git push`, which can publish an untested local branch.
    Agents never push; the lead does. Don't report push state to me unless pushing failed or hasn't happened in a long
    while.

## Running agents

17. **Agents get mandates, not only tasks.** Every agent owns an outcome, and its brief says so: the goal it owns;
    challenge the lead's decisions with evidence; identify unasked risks and opportunities, ranked; fix what's clear.
    Pair each concrete task with that mandate and ask for ranked findings in each report. The best finds come unasked;
    narrow briefs cap agents at the lead's own blind spots. In a round fixing review findings, an unasked behaviour
    change is proposed, not made: it widens what the confirm must check and invites the next round.

18. **Briefs are thorough.** An agent knows only its brief. Give it the goal, what's already ruled out, the files and
    docs worth reading, the scope, and every principle that governs the work, stated in the brief (the code layout
    rules, literal shell commands, verify once at the end, clean up your scratch work), not left to be discovered.

19. **Cap the work in progress.** One work stream per slot that can run a job. Each stream takes one change end to end
    (failing test, fix, review, landing, or parked with a handoff) before taking the next, with one job in flight at a
    time. While its job runs, the stream prepares its next step somewhere else (a sibling worktree, never the one whose
    job is running); if the next step depends on the result, it prepares the item after. New findings join a backlog
    list; they don't get a new agent, and they don't grow a running job either: a running job's brief changes only to
    correct its own scope, while work beyond it becomes its own job, queued behind the running one. A brief that grows
    mid-job outruns its agent and comes back half done. Priority is set when picking which item gets a stream: regressions and anything
    worse than the bar first. A queue of jobs nobody will read is the bottleneck, not a plan. Each status pass sweeps for work stalled with nobody
    watching it, and acts on each hit in the same pass: a change with every confirm in but no landing run, a dependency that
    can't hold before what it guards, a held review with no fix round, a delivery with no review. An idle slot is never
    the resting state: when every queued job waits on something only I can give, slots take independent work from the
    backlog (quality items, design notes, measurements), and a lead whose agents have all finished schedules its own
    next check instead of waiting to be woken.

20. **Clean up as you go.** When a change lands, remove its worktree and every scratch worktree tied to it (after
    checking it's clean, its notes are kept elsewhere, and no queued job still points at it). Agents remove a scratch
    copy once the evidence it produced is recorded. Never force a removal: when the tool refuses, the copy still holds
    something, so keep what the records point to (logs included) and then remove it. Watch free disk space at each
    status pass. A full disk breaks tests
    and costs reruns, and leaving cleanup for later pushes the job onto me.

21. **Never undo others' work.** Other sessions and agents may be editing the same tree: read what they're editing
    without writing to it, never revert their changes, and stop only processes you started yourself, by their id.

## Shell commands

22. **Literal commands only.** No command substitution `$(…)`, no variables like `${H}`, no assignments, no `for` or
    `while` loops: each needs my approval and interrupts me. Get a value in one call (`git rev-parse --short HEAD`),
    then use it literally in the next. For a watcher on a changing condition, use the tool's monitor or a script file
    called by its plain path.

23. **Long waits run as background tasks.** Start a watcher or any long wait as its own background tool call, which
    notifies on completion; never detach it with `&`, which notifies nobody.

24. **A step that can fail guards the steps after it.** Chain them with `&&`, never `;`. Before committing a merge
    resolution, guard the commit with a negated search for conflict markers, as the first links of one chain:
    `resolve.sh && ! grep -rqE '^(<<<<<<<|>>>>>>>)' docs src && git add docs src && git commit -m "Merge …"`.
    `grep -c` exits 0 even when it finds matches, so it guards nothing.

25. **Times come from the clock.** Run `date` just before writing a timestamp; never estimate the time.

## Plans and decisions

26. **A written plan, always current.** The plan opens with “where things stand”: the date and time, what's running or
    paused, blockers, paused work with where it lives, open issues, next steps. Below it, every step with its status.
    Agreed work not yet started stays visible as its own steps, with what it waits on, so nothing agreed silently drops
    out of view. Update it whenever the state changes (a landing, a pause, a new blocker or decision) and push it.

27. **Decisions are recorded with their reasons.** Each decision you take (a library chosen, a trade-off within the
    bar, a design alternative rejected) goes in the project's decision records with the evidence and reasoning, so it
    can be revisited when the evidence changes.

28. **Docs follow behaviour.** Each batch updates the project's plans and decision records. A changed rule updates
    every doc that states it, in the same batch. Plans give each step a status.
