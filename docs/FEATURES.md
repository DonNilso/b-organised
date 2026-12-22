# Features in detail

Everything b·organised does, page by page. For setup see the [README](../README.md), for the databases
[NOTION.md](NOTION.md), and for the agent [AGENT.md](AGENT.md). Parts marked *with an agent* only show once
an AI agent is set up in Settings.

## Morning check-in and Today

The first time you open the app each day (a new day starts at 5:00), Today is the check-in: the agent's picks come
ticked and numbered (fields **AI pick** and **AI why**, *with an agent*), projects first, then tasks. Untick, tick,
"Start the day". Today then shows only that plan, in that order; the full list is under **All tasks**.
Today's top right has a quiet "Change plan" (P); "Check out" is a pill at the bottom right (O), on the same line
as the add box. Projects look as on All tasks: the project row (square, title, due; click opens its page) with today's
tasks from it under ↳, where the first of them was in the plan. A project picked as a whole shows its next task.
The plan is kept on this Mac and sent to the agent (`type: plan`) if there is one.

Today's plan is also kept in a private Notion **Day plans** database (Day title yyyy-MM-dd, Date, Tasks = one
page id per line in order, Set by), so the agent can set or change it when you ask it to. The app writes it on
"Start the day" and picks up the agent's changes on the next refresh. Set in Settings → Notion → Day plans database.

## Handing tasks to your agent (*with an agent*)

Tick the robot in quick capture (⌘G), or press A (or ⌘G, or the robot) on an open task, and the agent does the
task instead of you. On a task, that first opens a box under it for a comment for the agent: ↩ hands it over
(with or without a comment), Esc cancels. The comment goes in the message and, on your own tasks, on the page.
Either way the task is in Notion before the agent hears about it: a capture handed to the agent is filed by the app
as a new page (AI agent = Queued) and sent as a `handoff` with that page's id, so all of the agent's work shows up.
Notion gets two fields per database: **AI agent** (Queued / On it / Needs you / Done) and **AI agent note**.
The agent's tasks stay out of your lists while it works, show up in Now (robot, AI, its note as a chat bubble)
when it needs you, and are listed on the AI agent page in the sidebar. A note on one of *your* tasks means
the agent helped with it (when and how is up to the agent). What to tell the agent: [AGENT.md](AGENT.md).

## Review page

Day and Week views of what got done and how much focus went in. The app works out every number itself:
done tasks come from Notion (Done, last edited in the range), focus time from `focus.jsonl` in
`~/Library/Application Support/b-organised/` (one line per finished focus session, kept on this Mac).
`g r` opens it, on yesterday. The arrows step a day (or a week) back and forward; the date opens a month
calendar where each day is tinted good, okay or weak: focus time against your usual day (median of days with
any focus in the four weeks before), good from 20% above it, weak below half of it.

The words come from the agent, which writes them to a **private** Notion database (not a team one) at 21:00
every day and on Sunday at 18:00. Set it in Settings → Notion → Reviews database.
Without it the page shows the numbers only. The sidebar shows a dot when there is a review you haven't opened.

| Property | Type | Used for |
|---|---|---|
| (title) | title | Week headline ("Week 50: Hackathon week") |
| Type | select: `Day` / `Week` | Which view it belongs to |
| Date | date | The day, or any day in the week |
| Verdict | text | The big headline (without one, the app writes a plain line from the numbers) |
| Summary | text | Week only: two or three sentences |
| Thoughts | text | Day only: one thought per line, about three |
| Themes | text | Week only: one per line, `Title: detail`, from your reflections |
| Rating | select: `Good` / `Okay` / `Weak` | Day only, optional: colours the day in the calendar, over the app's own grade |

Reflections on team tasks stay in the private review; never write them back to team pages.

## Focus sessions (what you're on now)

Every focus session is a row in the private Notion database **Focus sessions** (Settings →
Notion → Focus sessions database; empty keeps sessions on this Mac only). Starting the timer makes the row
with End empty, so the agent can see what you're focusing on right now; stopping fills in End, Minutes, Paused (min)
and Ended (Done when the task was finished, Switched when another task was started, Stopped otherwise). A
start shorter than a minute leaves no row. The agent also gets `type: "focus"` webhooks (started/stopped). Task
pages still only get the minutes (team databases) or the minutes and a log line (Tasks). `focus.jsonl` stays the local
copy the Review page reads; sessions that couldn't reach Notion are written on the next refresh.

## Evening check-out

Today → Check out (next to Change plan). The day as one timeline from Focus sessions: timer sessions with their
times and length; the agent's guesses for the gaps (from calendar or mail, dashed square, italic, ending in "?")
with Keep ↩ and Drop ⌫; hover a row for Comment for the agent (C), shown under it with ↳. The add panel adds
something you did (a Kept row with no time, which the agent places in the day). Not done lists today's unfinished
plan tasks with → Tomorrow (they come first in tomorrow's check-in). Confirm the day ↩ ticks Confirmed on the Day
plans row and sends the agent the whole day (`type: "checkout"`). The agent's "How it went" (Day plans) shows at the
top; until it writes, the day's figures do.

**Add box** (same on every page that adds things): a small bordered + and an N cap at the bottom of
the window; a click or N (with no task open) opens the lifted panel there, esc closes it. Today: "Add a task for
today" (filed in Tasks for the agent to sort and put into today's plan); All tasks: "Add a task" (to the agent, no
area); area pages: "Add a task or project to <Area>"; project pages: "Add a step" (part of that project); AI agent
page: "Ask the AI agent to…" (filed as Queued and handed over); check-out: "Add something you did" (above the
confirm button).

## Blocked websites while focusing

Settings → Blocked websites: a list of sites (youtube.com, instagram.com, tiktok.com, x.com, reddit.com and
facebook.com to start; add or remove any) that are blocked in every browser while a focus session runs. It works
through /etc/hosts (each site and its www. go to 0.0.0.0), so it needs a one-time **Set up** with the Mac
password. That installs a small root helper (`/Library/PrivilegedHelperTools/app.borganised.siteblock`,
from Resources/siteblock), a sudoers rule that lets only this user run only that helper without a password
(`/etc/sudoers.d/borganised-siteblock`), and a LaunchDaemon (`app.borganised.siteblock`) that runs it
every 5 minutes. The helper only adds or removes its own lines (each ends in `# borganised-focus`) and only
accepts plain domain names.

A block is a 45-minute lease that the app renews every 15 minutes while focusing. Stopping or finishing the
session, or quitting the app, removes it at once; launching the app clears any block left behind (or puts it
back if the session is still running); if the app crashes, the LaunchDaemon lifts it when the lease runs out.
A tab that is already open may keep playing until it reloads.

To remove the helper: `sudo launchctl bootout system/app.borganised.siteblock` and delete the three files
named above.

## Offline: a local copy that syncs with Notion

Notion stays the source of truth; the Mac keeps a copy. After every refresh the task list is saved to
`~/Library/Application Support/b-organised/tasks-cache.json` and shown at launch, so the app opens with tasks without
internet. Every change made here (done, status, waiting on/since, due, title and notes, the agent hand-over, time
spent, page lines) is one `FieldChange` in a queue on disk (`EditQueue`, UserDefaults "pendingEdits"). It shows
at once and stays on screen until written; written right away when Notion answers, else on each refresh. If the
same field changed in Notion after your edit (the agent, the team), the newer one wins and the app says so. Captures,
notes and reflections go through the agent outbox; focus sessions retry on their own. Writes go through the
`TaskBackend` protocol (Notion now), so another backend can sit behind the same queue. Code: LocalSync.swift.

## Quick capture (⌥Space)

↩ adds the task and closes the box. ⌘↩ adds it, clears the line and keeps the box open for the next one, with a
short "Added: …" line under the box; Area, Part of and AI stay as set until the box closes. The box shows no hint for ⌘↩ (no room). Esc closes. Pasting
several lines (⌘V) lists them above the line, one task each (list markers like "- ", "• ", "1." are dropped; click
a line to leave it out); ↩ or ⌘↩ adds them all.

## Window design ("Big type")

Code: BigType.swift plus TodayPage/CheckInView (Plan.swift), ProjectPage (MainWindow.swift),
AgentPage (AIViews.swift) and TaskDetail's `big` layout (TaskViews.swift).

- Sidebar: Today, All tasks, Review, AI agent (with an agent), no counts; AREAS on their highlighter marks with toggles; projects by name only; Settings (gear) and the
  flying bee at the bottom. Shown by default; ⌘S or the button top left, under the window buttons (no tooltip),
  hides it. Top bar (right): search and the dark mode switch.
- Step bars only on the project page. Elsewhere a project's due date shows only within 7 days or when overdue.
- Today, a project's steps, the check-in and the AI agent page are big plain text with an area dot. Clicking a task
  grows it and opens it in place; the others fade almost to the background. Esc or a click on the title closes it.
- Open task: area · project with the pencil, due date at the right, notes, the agent's bubble, then Start and icon
  toolbars (Done ⌘F, Due D, Note N | Waiting W, Hand to the agent A or ⌘G). Hover an icon for its name and keys.
- All tasks (grouped by project: NOW lists each
  project with its due date and only its next task under ↳, "Show N more" for the rest; single tasks
  as rows; today's in ink; then WAITING · N, folded until clicked, with who and how long, or after which task), area
  pages (projects as on All tasks, "Show N more" for all their open tasks, then the area's tasks) and Review (Day/Week, "‹ date ›", the verdict, one
  figures sentence where the comparison changes on click, Done list or week bars and By area, the agent's thought).
- Area colours: pick one of eight (Blue, Amber, Coral, Violet, Green, Teal, Rose, Grey) in Settings → Areas, or
  right-click / double-click an area in the sidebar. Kept on this Mac (UserDefaults "areaColors"); Notion is not
  changed. Names stay Notion's: its API can't rename a select option, so rename an area in Notion itself.
- Every task row has a filled 10pt square in its area colour (3pt corners).

## Task card and quick edits

No priority in the app: lists sort by due date, then name, and today's order comes from the plan.

On an open card, or on the row under the keyboard cursor: D due date ("fri", "tomorrow", "12 jan", "12.1.", "+3", "none"), W waiting on someone (again: ready), E edit title and description (⌘↩ saves), ⌘↩ start, ⌘F done. ⌘Z undoes the last change made in the app (due, waiting, edits, done, hand to AI; up to 30 back, written back to Notion), ⌘⇧Z redoes it, in the window and the dropdown. In a text field ⌘Z is the usual text undo. Quick edits are written straight to Notion, never through the agent.

## Notch dropdown

The menu bar icon opens a black panel that hangs from the notch (under the icon on screens without one): today's plan, or "Plan your day first" before the check-in, and a Today / All switch (All lists every open task, soonest due first: five, then "See N more"). Typing filters all open tasks; ↑ ↓ move, ↩ opens the task in the window, ⌘↩ starts it, Tab switches, Esc clears or closes. While a timer runs it shows only the task and the time. Settings and Quit are in the window and the Dock.

## Waiting too long and open too long

Task databases have **Waiting since** (the app sets it on Waiting, clears it on Ready again) and **Follow-up for** (the agent sets it on a follow-up task). A waiting card shows a deep red strip, "Waiting for Sam for 6 days"; waiting rows show a clock chip with the days, filled past the limit (Settings → Waiting, 3 days by default). The agent adds one "Follow up with …" task per wait past the limit, shown with a red Follow-up badge. Your own tasks with no progress for 2 weeks (no focus time, note or status change made in the app, counted from when the page was created) go in an "Open too long" box at the top of the check-in and All tasks; Snooze hides one for a week (kept on this Mac). Both show under Stuck in the weekly review.

