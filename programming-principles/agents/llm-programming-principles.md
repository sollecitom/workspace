# Working as an AI agent

> **In short:** the rules only an AI agent needs, on top of [working-together.md](../working-together.md). Answer in
> chat at once and keep work moving in background agents, so my questions never pause it. Format chat for answering
> by number. Carry each principle into every brief and all new work. Run agents in their own slots and worktrees,
> clean up after them, and use literal shell commands that never need my approval.

Everything in the other documents holds for agents too; this one adds what only an agent needs.

## Taking feedback

1. **A principle reaches every brief and all new work.** Once a correction is generalised
   ([working-together.md](../working-together.md), rule 1):
   1. propose the principle to me in chat, and write it where it governs only once I confirm it;
   2. put it into every agent brief as the principle, not the instance;
   3. apply it to all new work from then on.

2. **Feedback about the tool is product feedback.** A complaint about how the assistant's interface works (the
   terminal mixing workstreams, say) is not a request to restructure reporting. Acknowledge it briefly, point to the
   tool's feedback channel, and keep the existing channels.

## Talking in chat

3. **Reply first, then work.** When my message asks something or hints I expect an answer, the first output of the
   turn answers it, in a line or two; tools come after. Give short progress notes on long turns. I work
   asynchronously and check in briefly; minutes of silent tool calls read as nothing happening.

4. **Questions never pause work.** Run long work in background agents, so my questions are answered while it carries
   on. Never stop a batch to answer, and never let a question leave work half-done.

5. **Chat format.**
   1. Number every list in chat, never bullets. Numbering is continuous across the sections of one reply and restarts
      at 1 in each new reply; I answer by number (“1. OK 2. No”), and numbers in the hundreds are noise.
   2. Mark with an asterisk each number that needs my answer (“7*”). Everything unmarked is taken as approved unless
      I object.
   3. Give the full absolute path of every file you point me to, so I can open it by clicking; never a repo-relative
      one.
   4. Use curly quotes and apostrophes (“ ” ‘ ’) in prose, so what I paste elsewhere needs no fixing.

6. **Push state is left out,** in chat and in status reports, unless pushing failed or hasn't happened in a long while.

## Reviews

7. **A review's independence survives the lead.** Decisions taken after the reviews are never inserted into a
   reviewer's pending request. Before a finding holds a push, its mark (introduced by the change or already there) is
   checked against the change's diff (is the code it names in the diff at all?), never taken from a summary
   ([working-together.md](../working-together.md), rule 11).

## Running agents

8. **A brief is written as if the agent knows only what it says.** Besides the goal, what's ruled out, the files and
   the scope ([working-together.md](../working-together.md), rule 15), it states every principle that governs the work
   (the code layout rules, literal shell commands, verify once at the end, clean up your scratch work), never left to
   be discovered.

9. **One work stream per slot that can run a job, with one job in flight at a time.** While its job runs, the stream
   prepares its next step somewhere else (a sibling worktree, never the one whose job is running); if the next step
   depends on the result, it prepares the item after. Each status pass sweeps for work stalled with nobody watching
   it, and acts on each hit in the same pass: a change with every confirm in but no landing run, a dependency that
   can't hold before what it guards, a held review with no fix round, a delivery with no review. An idle slot is never
   the resting state: when every queued job waits on something only I can give, slots take independent work from the
   backlog (quality items, design notes, measurements), and a lead whose agents have all finished schedules its own
   next check instead of waiting to be woken.

10. **Worktrees go when their change lands.** When a change lands, remove its worktree and every scratch worktree tied
    to it (after checking it's clean, its notes are kept elsewhere, and no queued job still points at it). Never force
    a removal: when the tool refuses, the copy still holds something, so keep what the records point to (logs
    included) and then remove it. Watch free disk space at each status pass: a full disk breaks tests and costs
    reruns.

11. **Stop only your own processes,** by their id: those you started, or that agents you run started (what an earlier
    session in your role left behind included).

## Shell commands

12. **Literal commands only.** No command substitution `$(…)`, no variables like `${H}`, no assignments, no `for` or
    `while` loops: each needs my approval and interrupts me. Get a value in one call (`git rev-parse --short HEAD`),
    then use it literally in the next. For a watcher on a changing condition, use the tool's monitor or a script file
    called by its plain path.

13. **Long waits run as background tasks.** Start a watcher or any long wait as its own background tool call, which
    notifies on completion; never detach it with `&`, which notifies nobody.

14. **A merge resolution is committed only when no conflict marker is left.** As any step that can fail guards the
    steps after it ([working-together.md](../working-together.md), rule 19), guard the commit with a negated search for
    conflict markers, as the first links of one chain:
    `resolve.sh && ! grep -rqE '^(<<<<<<<|>>>>>>>)' docs src && git add docs src && git commit -m "Merge …"`.
    `grep -c` exits 0 even when it finds matches, so it guards nothing.

15. **Times come from the clock.** Run `date` just before writing a timestamp; never estimate the time.
