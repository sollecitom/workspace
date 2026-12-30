# Writing docs and proposals

> **In short:** a doc is only as good as the opinions it changes, and it has to be read first, so readability is a
> requirement. Lead with what and why, make it scannable, cut hard, say what's true now, and tie every rule to the goal
> it serves.

When docs change (with every batch that changes behaviour) is in [working-together.md](../working-together.md), “docs
follow behaviour”.

## Any doc

1. **Lead with what and why.** The first page stands alone: the problem, the idea, why it matters now, and what you ask
   of the reader, explicitly. Keep the how short; mechanics and fine print go in an appendix.

2. **Make it scannable.** A short summary callout at the top, headings that say something, tables for comparisons,
   bullets with a one-line point, short paragraphs, and space around tables and callouts.

3. **Cut hard.** Keep every load-bearing fact, number and link; drop restatement and process narration.

4. **Concrete over abstract.** A worked example or a number beats a paragraph of explanation.

5. **Refer back, never forward.** Point to what the reader has already seen. If a point needs something that comes later,
   state it in place instead of saying “below”.

6. **Plain English, in whole sentences,** as a colleague would say it aloud: no compressed noun phrases, private jargon,
   or phrasing that sounds generated. British spelling.

7. **Current understanding, not a log.** Each doc says what's true now: rewrite and consolidate instead of appending,
   merge overlapping docs, delete what's superseded. No meeting logs or dated “as of” analyses once their content lives
   elsewhere; version control is the log. Verbatim sources and documents someone shared stay as they are. Dated
   measurements are the exception: they record what was true then, and say when.

## Project docs

8. **Rules come with their goals.** In a project's principles docs, each section opens with a short goals callout,
   and each goal names the numbered principles that serve it, so a rule can be traced to its reason and dropped when
   it no longer serves one. A goal is what people can do because of the rules (“developers find where a change
   belongs without knowing the codebase”), never a restatement of a rule or a property of the code.

9. **READMEs carry goals and principles, not inventories.** A README explains how things are organised and why; folders
   and each module's one-sentence description say the rest. No full module trees, no generated per-module docs.
   Docs come in tiers: an overview first, then each area, then the doc comments on the main types.

10. **Everything works by hand:** concise files, clear names, an obvious structure, so a person finds and changes
    anything alone, without help from anyone or anything that already knows the layout.

11. **A product's docs describe it in absolute terms:** how well it performs in a given scenario, say, never how it
    compares with another product. A core's docs never name what runs on it; comparisons live in that adapter's docs
    ([architecture-and-modules.md](../design/architecture-and-modules.md), rule 16).

## Docs for peers

12. **Propose, don't assert.** In anything written for peers, write as thinking and proposing: “I think”, “I'd suggest”,
    “seems”, “could”, “for us to decide together”. No “I want”, no clear-cut claims where the evidence is partial
    (“demand appears to be beyond capacity”), nothing condescending or accusatory. Data never decides: it sheds light
    and tests assumptions; people decide. Review the whole draft for tone before calling it done, not just the line
    flagged. Private notes can stay plain.

## Status reports

13. **A status means progress against the goals.** Structure it by goal: where each stands now, what changed, what's
    left and what blocks it, with numbers. Activity (commits, work queues) appears only where it moves a goal,
    briefly, at the end. An activity list doesn't say whether the goals are closer; the judgement does.

14. **A status report is a standalone, scannable current state.**
    1. A last-updated time at the top, and a time on every point, taken from the clock.
    2. Short numbered points, numbering restarting in each section, with blank space between them.
    3. Plain language only: no bug ids, decision numbers, commit hashes, step numbers or internal names; say what the
       thing is (“a deadlock when two clients disconnect at once”).
    4. No diary: no “tonight”, “fixed today”, “the X above”. Every point reads with no memory of earlier versions or
       of the conversation.
    5. Sections: at a glance; one per goal, holding only what's true and open now (bugs and their fixes are current
       state under the goal they affect); how the work runs; decisions taken (object if you disagree); decisions asked
       of the reader, with asterisks; agreed but not started, with what each waits on; risks, only high-level concerns
       where the work isn't showing progress (missing evidence, slow trends, unstarted blockers, structural doubts).
    6. Recent wins go in their own section at the end, each dated, pruned as they age; nothing finished stays in the
       goal sections.
    7. Rewrite it whenever something moves; never append.
