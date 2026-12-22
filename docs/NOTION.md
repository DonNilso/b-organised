# Notion setup

Notion is where everything lives; the app keeps only a cache. **Settings → Notion → Create databases** makes
all of these under one page. You can also use a tasks database you already have (Settings → Notion → Add a
database): its columns are matched by name and type, and you can fix the matches under **Columns**.

## Tasks

| Column | Type | Meaning |
| --- | --- | --- |
| Name | title | The task |
| Status | select or status | Not started / In progress / Waiting / Done. With a status column, options in the Complete group count as done |
| Area | select | Your areas (Work, Personal, …). The options are the app's areas, in this order |
| Due | date | Optional deadline. No scheduling: your calendar does that |
| Waiting on | text | Who you're waiting for, when Status is Waiting |
| Waiting since | date | Set by the app when a task goes to Waiting |
| Parent task | relation (to Tasks) | Makes this task a step of a project |
| Blocked by | relation (to Tasks) | Steps that must be done first |
| Time spent (min) | number | Focus time, added by the app |
| Notes | text | What to do |
| AI agent | select | Queued / On it / Needs you / Done, when your agent does the task |
| AI agent note | text | One line from your agent |
| AI pick, AI why | number, text | Your agent's suggestions for today's plan |
| Follow-up for | relation (to Tasks) | A follow-up task for a wait that went too long |

Only Name, Status and Done are required. The rest light up features when they're there.

How tasks are sorted:

- **Now**: not done, not waiting, no open blocker. For a project, only its ready steps show.
- **Next**: at least one Blocked by task is not done.
- **Waiting**: Status is Waiting.
- Two levels only: a project and its steps. Order comes from Blocked by.

### Shared (team) databases

Add a team database too. Under **Columns**, set "Assigned to" to its people column, and pick yourself under
**Me in Notion**: the app then loads only tasks assigned to you. Focus logs, comments and reflections on these
tasks stay on your Mac or in your private databases, never on the team's pages. A database without an area
column counts as one area, named after the database.

## Optional databases

| Database | Columns | Used for |
| --- | --- | --- |
| Day plans | Day (title, `yyyy-MM-dd`), Date, Tasks (text, one page id per line), Set by (select), How it went (text), Confirmed (checkbox) | Today's plan, so your agent can see and set it; the evening check-out |
| Focus sessions | Session (title), Task ID (text), Task (url), Start, End (date), Minutes, Paused (min) (number), Area, Source, Ended, Check-out, From (select), Comment (text) | Every focus session, live; the check-out timeline |
| Reflections | Reflection (title), Raw, Tidy, Learnings (text), Task (url), Area (select), Date | What you write when a task is done |
| Reviews | title, Type (Day / Week), Date, Verdict, Summary, Thoughts, Themes (text), Rating (Good / Okay / Weak) | Your agent's daily and weekly reviews |

Leave one empty in Settings and that feature keeps its data on your Mac or stays hidden.

## The integration

Create an internal integration at notion.so/profile/integrations with read content, update content and
insert content. "Read user information" is only needed for shared databases (to pick yourself). Then connect
it to the page that holds the databases (••• → Connections).
