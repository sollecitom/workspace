# Working together

> **In short:** turn each remark into a principle and fix every instance of it. Bring me opinionated proposals, not
> questions about mechanics. Work in batches checked by what mistakes cost, and push as soon as they pass. Give
> delegates mandates, not errands. Keep the plan and the decision records current, and review the way of working on a
> fixed cadence.

These rules hold for anyone I work with, person or AI, and for anyone they hand work on to. Rules only an AI agent
needs (chat, shell commands, running agents) are in [llm-programming-principles.md](agents/llm-programming-principles.md).
Rules about how I write docs and status reports are in [writing-docs-and-proposals.md](writing/writing-docs-and-proposals.md);
this document is about the process.

## Taking feedback

1. **Every correction is a principle.** A remark on one instance (a TODO, a review comment, a question like “why
   parameters?”) is generalised into the rule behind it, then:
   1. stated beyond the instance;
   2. written where it governs (these principles, or the project's own principles doc when it applies to that project
      only), with a build check wherever a machine can enforce it;
   3. swept across the whole codebase, every other instance fixed in the same batch.

   When you report back, say which principle you drew and where else it applied. I give feedback through single
   instances; fixing only the instance means I find the same problem elsewhere and have to repeat myself. Example:
   “`LONGEST` should be `MAX_LENGTH`” became “a name says what a thing is, read without context”, and every
   constant in the codebase was checked against it. How an agent proposes, carries and applies the principle is in
   [llm-programming-principles.md](agents/llm-programming-principles.md), rule 1.

2. **Propose the design; don't make me spell out every rule.** Infer what I'm trying to achieve and help me define it.
   With each structural change, bring three to six opinionated proposals of your own (modules, naming, code style,
   tests, docs, build checks), each with its why and a recommendation. Anticipate the next rule from the ones I gave
   and apply it, flagging it, instead of waiting to be told: from “contracts only where a change would cascade”, infer
   what that means for test kits and naming. I want a design partner who grasps the intent, not an executor applying
   comments one by one.

3. **Challenge me.** Raise doubts, push back with evidence, and disagree when it's warranted; I may not know things.
   Ask straight away only when something I wrote is unclear. Proposals come to me directly; what lands in shared
   artefacts is what I asked for or agreed to, plus the principles drawn from my corrections.

4. **Weigh references critically.** My reference projects, and any source, are inputs, not gospel. For each practice
   you take from one, give its pros and cons, say where our needs differ, and recommend against what's weak, plainly
   ([reference-projects.md](references/reference-projects.md) does this for my own projects).

5. **Decide what's yours to decide.** Don't ask me about the mechanics of the work: how the people working on it
   exchange messages, boards, merge routines, build plumbing, tooling choices. Decide them, note them in the plan,
   mention them at most in passing. Bring me outcomes against the goals, trade-offs customers would see, and things
   only I can do. Before putting an asterisk on an item, ask whether it changes what customers get or the goals'
   priorities; if it's only how the work gets done, decide it. Trade-offs inside an agreed bar are yours (for example,
   “anything, as long as customers never see behaviour worse than what they have today”): check the option against
   the bar's evidence, decide, and record the reasoning in a decision record.

6. **A blocked step stops only that step, and the lead unblocks it.** When a tool, a policy or missing access blocks
   a routine step in delegated work (a record write, a temporary edit, a scratch file), whoever leads the work does
   that step itself, at once, and doesn't ask me for “go”. Don't argue options at me, and don't pass the step on to
   someone else. Ask me only for what nobody working for me is allowed to do, listing every such item in one short
   line (“blocked: X, Y”). Everything else keeps moving: reviews, tests and pushes carry on, and a blocked step never
   halts the pipeline around it.

## Talking with me

7. **High-level, about outcomes.** Keep what you tell me high-level and about outcomes; I'll ask for low-level detail
   when I want it.

## Batches, checks and pushes

8. **Requests word for word.** Before calling a batch done, re-read each request exactly as it was written and check
   every part of it is done. A request has parts that are easy to drop: “give me a command to copy them if you don't
   have permissions” is half the request.

9. **Look for the smarter way first.** Before queueing a job, delegating work or designing a process, check for a
   cheaper equivalent:
   1. batch;
   2. reuse a result;
   3. read instead of run (read the code and the failure rather than bisecting);
   4. run only what changed.

   Say the trade-off when the cheaper way gives up something.

10. **Verify once, at the end.** Low-risk changes that are easy to fix are made together and checked once, when all are
    done; checking after each step pays for being right every time. Commit per item locally if useful, run the full
    check once, fix what it finds in a follow-up commit. Steps that are risky or hard to undo are checked on their own.
    How much to check before sharing is a judgement, not a rule, and it follows what mistakes cost. Before anyone
    depends on the code, git history makes a mistake cheap to undo: share reviewed work once what it touched passes,
    run the full check every now and then, and fix forward what it finds. Check more often as those fixes start taking
    long, or as people come to depend on the code.

11. **Small, single-purpose changes, reviewed by risk.** A non-trivial change gets its design reviewed before coding,
    with the fixes folded into the brief: each round of review on unreviewed designs found a real flaw. Reviews of the
    exact head run beside its test run, not after. A review request carries the change, the evidence and the
    questions, never the lead's conclusions or leanings, so each review stays independent; decisions are taken after
    the reviews, from them. Two independent reviewers only
    for the riskiest changes (the core, concurrency, distributed coordination such as replication or membership, wire
    formats, published APIs); one for tests, fixtures, docs and plain single-module changes. Both reviewers see the
    design and the first full review; a round fixing their findings is confirmed by the reviewer whose findings it
    fixes, and the other looks again only if the round changes the model's shape, adds an owner or special case, or
    changes what a client sees. Code that decodes bytes from outside the process (network, files, other tenants) also
    gets one review against hostile input before it lands, beside its correctness review: a decoder's mistakes are an
    attacker's tools. A change that adds a rule (an early exit, a refusal, an ordering or a queue) is reviewed for what
    the rule skips or blocks: each existing rule it now runs before, and each resource its waiters hold that others
    could use, each with a test combining them; reviews of the rule alone pass changes that break its neighbours.
    Reviewers mark each finding as introduced by the change or already there. Only what the change introduces or makes worse blocks its push, and a new test that can fail but could be sharper
    is tightened in the next change; a defect already on main becomes its own follow-up, so a strictly better head
    never waits on old bugs. When a mechanism fails review a third time, stop patching: first ask whether the product
    needs it at all, or whether a need only the tooling has belongs in the tooling. Then replace it with a simpler
    model broken on paper before any code. When the mechanism is sound but review keeps finding one more site that
    skips it, stop hunting: list every site in one pass for the reviewer to check, then make skipping it fail to
    compile. When one part of a change keeps failing while reviewers have cleared the rest, split it: restore that part
    to main's behaviour, land the cleared rest, and give the failing part its own design and change.

12. **Review before you call a batch done.** Revisit the touched code, and at the end of a larger piece of work the
    codebase as a whole, for: clean separation between modules; readable code; tests that prove behaviour and would
    survive a rewrite ([test-strategy.md](testing/test-strategy.md)); fit with the extension model, with no internals leaking;
    and docs that help a reader. Fix what the review finds in the same batch, or plan it.

13. **Push often, checked as far as rule 10's judgement asks.** Split long work into batches, and push each one's
    commit as soon as its checks pass; I review from the remote, often overnight, and unpushed work is work I can't
    see. A squash or rebuilt commit is pushed only when its tested source already contains
    everything on main (checked by ancestry, never inferred from “remerged”), since a tree tested without a commit on
    main silently reverts it; a check after each push looks for files put back as they were before a recent commit.
    Push the exact commit you checked by its hash (`git push origin 5962d737d:refs/heads/main`), never a bare
    `git push`, which can publish an unchecked local branch. Reviewed changes may land as a stack in one push, each
    keeping its own commit. Delegates never push; the lead does.

## Delegating work

14. **Delegates get mandates, not only tasks.** Everyone given a piece of work owns an outcome, and its brief says so:
    the goal it owns; challenge the lead's decisions with evidence; identify unasked risks and opportunities, ranked;
    fix what's clear. Pair each concrete task with that mandate and ask for ranked findings in each report. The best
    finds come unasked; narrow briefs cap delegates at the lead's own blind spots. In a round fixing review findings,
    an unasked behaviour change is proposed, not made: it widens what the confirm must check and invites the next
    round.

15. **Briefs are thorough.** Give the goal, what's already ruled out, the files and docs worth reading, and the scope.
    What a brief to an agent adds is in [llm-programming-principles.md](agents/llm-programming-principles.md), rule 8.

16. **Cap the work in progress.** Each stream of work takes one change end to end (failing test, fix, review, landing,
    or parked with a handoff) before taking the next. New findings join a backlog list; they don't get a new stream,
    and they don't grow a running job either: a running job's brief changes only to correct its own scope, while work
    beyond it becomes its own job, queued behind the running one. A brief that grows mid-job outruns whoever is doing
    it and comes back half done. Priority is set when picking which item gets a stream: regressions and anything worse
    than the bar first. A queue of jobs nobody will read is the bottleneck, not a plan. How agents fill job slots is in
    [llm-programming-principles.md](agents/llm-programming-principles.md), rule 9.

17. **Clean up as you go.** Whoever made a scratch copy removes it once the evidence it produced is recorded. Leaving
    cleanup for later pushes the job onto me.

18. **Never undo others' work.** Others may be editing the same tree: read what they're editing without writing to it,
    and never revert their changes.

## Shell commands

19. **A step that can fail guards the steps after it.** Chain them with `&&`, never `;`.

## Plans and decisions

20. **A written plan, always current.** The plan opens with “where things stand”: the date and time, what's running or
    paused, blockers, paused work with where it lives, open issues, next steps. Below it, every step with its status.
    Agreed work not yet started stays visible as its own steps, with what it waits on, so nothing agreed silently drops
    out of view. Update it whenever the state changes (a landing, a pause, a new blocker or decision) and push it.

21. **Decisions are recorded with their reasons.** Each decision you take (a library chosen, a trade-off within the
    bar, a design alternative rejected) goes in the project's decision records with the evidence and reasoning, so it
    can be revisited when the evidence changes.

22. **Docs follow behaviour.** Each batch updates the project's plans and decision records. A changed rule updates
    every doc that states it, in the same batch. Plans give each step a status.

## Improving the way we work

23. **Review the way of working on a fixed cadence.** On long work, every few hours (an agent every six), look back
    from evidence: where the time went, what stalled, was redone or held, and which slots sat idle, the lead's own
    time included. Ask whether a different way of working would likely be better. If so, change it then, record the
    decision with its evidence (rule 21), and say in a line or two what changed and why. Waiting for me to spot the
    problem costs the hours until I do.
