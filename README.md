<p align="center"><img src="Resources/AppIcon-1024.png" width="128" alt="b·organised icon"></p>

<h1 align="center">b<sup>organised</sup></h1>

<p align="center">b·organised is one shared context for your tasks and projects.<br>
You always have the overview and can focus on what matters now, while your AI agents always know what's going on.</p>

---

## The problem

Task apps show you everything. A list of 80 open tasks, half of them waiting on someone else and a third of
them blocked by something you haven't done yet, doesn't tell you what to do next. So you scroll, re-sort, and
lose ten minutes before every piece of real work.

At the same time, more of the work is shared with an AI agent. But the agent only helps as much as it knows:
what you planned today, what you're focusing on, what you're waiting for, what you finished and how it went.
Today that context is scattered across apps and in your head.

**b·organised is a context layer between you, your tasks and your agents.** It sits on top of your Notion
tasks and projects and does two things with them:

1. **A clear overview and focus for you.** It works out which tasks are actually doable (not done, not
   waiting on someone, not blocked by another task) and shows only those, in today's order. Start one and
   everything else gets out of the way.
2. **More information and access for your AI agents.** Everything you do in the app (today's plan, what
   you're focusing on right now, notes, reflections, waits, hand-offs) lands in Notion as structured
   context, so your agents always know what's going on and can pick up work, not just answer questions.

## Install and set up

1. **Install** (macOS 14+): download `b-organised.zip` from [Releases](../../releases), move the app to
   Applications, and the first time right-click it and choose **Open** (it isn't notarised by Apple).
   Or build it: `git clone` this repo, then `bash build-app.sh` (needs only `xcode-select --install`).
2. **Connect Notion**: create an integration at [notion.so/profile/integrations](https://www.notion.so/profile/integrations),
   make an empty Notion page and connect the integration to it (••• → Connections).
3. **Create the databases**: in b·organised → Settings → Notion, paste the token and the page link and press
   **Create databases**. Already have a tasks database? Use **Add a database** instead.
4. **AI agent (optional)**: paste its webhook URL and secret in Settings → AI agent, and give it
   [docs/AGENT.md](docs/AGENT.md).

## What it does

- **Today.** A morning check-in where you pick today's tasks (your agent can suggest them), then a calm
  list of just that plan. An evening check-out shows the day as a timeline.
- **Now, Next, Waiting.** Every open task is in exactly one place: ready to start, blocked by one of your
  own tasks, or waiting on someone (with how long you've been waiting).
- **Projects and steps.** Two levels only. Order comes from "Blocked by", so the next step shows up by
  itself when the one before is done.
- **Quick capture, ⌥Space, from anywhere.** One line, optionally dictated. Paste several lines to add
  several tasks. Tick the robot to hand the task to your agent instead.
- **Focus.** Start a task and a small timer hangs from the notch. Distracting sites can be blocked
  while it runs. Time is logged per task.
- **Review.** Day and week views of what got done and how much focus went in.
- **Hand tasks to your agent.** Tasks the agent is working on stay out of your way and come back
  only when it needs you.
- **Works offline.** A local copy shows at launch; edits queue up and sync when Notion is back.
- **Keyboard first.** D for due date, W for waiting, ⌘F for done, ⌘Z to undo, and so on.

## Design choices

**Notion is the source of truth.** No server, no account, no sync service of our own. The app reads and
writes your Notion databases directly through the Notion API, and every number it shows is worked out
from there. If you stop using the app, your data is exactly where it was.

**The app has no AI built in.** AI lives in your agent (Claude, ChatGPT, your own bot), not in the app.
The app's job is to capture context and expose it; the agent's job is to think. They meet in two places:
- **Notion**, which both read and write (the agent sets an "AI agent" field on tasks it's doing and
  leaves a one-line note for you).
- **A webhook**: the app POSTs captures, notes, reflections, plans and focus events as small JSON messages.
  Any agent that can receive a webhook works. See [docs/AGENT.md](docs/AGENT.md) for the contract and
  instructions you can paste into your agent.

The agent is optional. Without one, captures go straight into Notion and the AI parts of the app stay hidden.

**Native and small.** SwiftUI (`MenuBarExtra` + a window), a borderless panel for the notch timer, Carbon
for the global hotkey. No Electron, no dependencies outside Apple's SDK. Builds with the free Xcode Command
Line Tools.

**Local first for what's private.** Your Notion token lives in a file only you can read. Focus logs,
the offline cache and the edit queue stay on your Mac. Notes on tasks in shared team databases never get
written back to the team page.

**Calm by design.** Near-black background, off-white type, no badges, no counts, nothing that looks
"AI-generated". Show only what's needed now; everything else is one key away.

**Opinionated, not configurable for its own sake.** No priorities (due date, then today's plan, decide
the order). No scheduling (your calendar does that). No sub-sub-tasks.

## Docs

- [docs/FEATURES.md](docs/FEATURES.md): every feature in detail
- [docs/AGENT.md](docs/AGENT.md): the webhook contract and what to tell your agent
- [docs/NOTION.md](docs/NOTION.md): the databases and their columns

## License

[MIT](LICENSE). By b².
