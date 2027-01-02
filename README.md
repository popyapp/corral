<div align="center">

<img src="Assets/icon.svg" width="180" alt="Corral icon">

# Corral

**Activity Monitor for Your Local AI Agents**

A free, open-source, native macOS app that shows you every Claude Code, Codex,
Cursor, Kiro and Antigravity process on your machine — what project it belongs
to, how long it has been sitting there, and how much of your Mac it is holding.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue?style=flat-square)](LICENSE)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black?style=flat-square&logo=apple)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white)

</div>

## Why

Open Activity Monitor while you have a few agent sessions going and you get
this:

```
2.1.228    5,8%   6:46:58.81   39 threads
2.1.231    2,0%   1:18:17.04   39 threads
2.1.228    1,5%   1:48:52.33   39 threads
2.1.228    1,5%   1:23:59.63   39 threads
2.1.232    1,2%   1:13:19.57   39 threads
```

Fifteen identical rows named after a version number. Claude Code installs itself
as `~/.local/share/claude/versions/2.1.228`, so the process name *is* the
version — and nothing on that screen tells you which of them is the session you
abandoned in a repo last Tuesday and which is the one doing your actual work.

So people reach for `pkill -9 -f claude`, kill everything including the session
they were in the middle of, and move on.

Corral shows you the same processes with the one fact that makes them
distinguishable — **the working directory** — plus how long each has really been
idle, what it spawned, and what it is costing you.

## What it shows

- **The project, not the version.** Each agent is identified by its working
  directory, so the list reads `heroshot`, `recall`, `appcleaner` — not
  `2.1.228` five times.
- **Honest idle time.** Not "quiet since this app opened": Corral reads the last
  write to each agent's controlling terminal, which the kernel has been stamping
  all along. An agent you walked away from on Tuesday says `idle 3.1d` the first
  second you open the window.
- **The whole footprint.** Every agent's children — MCP servers, `node` helpers,
  the `caffeinate` that has been quietly stopping your Mac from sleeping — and
  the memory they hold together.
- **Commands left running.** The `flutter run`, dev server or watcher an agent
  sent to the background and never stopped, with how long it has run and what
  it costs. Past three hours the row says so, and a notification does too, with
  a button that stops the command and leaves the agent running. See [Commands
  left running](#commands-left-running).
- **Where it came from.** Executable path, full command line, parent process,
  controlling terminal, start time.
- **What each agent has spent.** Tokens since the agent started, subagents
  included, next to its memory and uptime — the counterpart of CPU time, kept
  from the tool's own logs. Point at it for the last 24 hours, hour by hour,
  and what the whole project has spent. See [What each agent
  spent](#what-each-agent-spent).
- **What is safe to reclaim.** Agents idle for over an hour, totalled, behind one
  button. Anything still working — including an agent waiting on a build it
  started — is never in that total.
- **A menu bar item.** Corral keeps running with its window closed — and
  leaves the Dock while it does, so a monitor in the background is not a tile
  you have to look at. The top right shows the busiest agent's CPU — or just
  how many are running when nothing is working hard. Hover for the summary,
  click for the list, click a row to open the window on that agent, and Quit
  is on the same menu when you want it gone for real.
- **The tool's own icon.** Taken from the copy of Claude, Cursor or ChatGPT
  already installed on your Mac, the same way Finder draws it. Corral ships no
  brand artwork; a tool you do not have installed falls back to a symbol.
- **Where the numbers have been.** One graph in the header, plotting CPU by
  default. Click a figure — agents, memory, projects, cores — to plot that one
  instead; click the graph to switch between 15 minutes, 1 hour and 3 hours.
  "2.92 GB" cannot tell you whether that is the calm after you closed six agents
  or the start of a climb; the graph can. Point at a column to read what it held
  and how far back it sits.

  The axis is fixed: now at the right edge, running back the full range in
  10-second, 30-second or 1-minute slices. Two minutes of history fills two
  minutes of a three-hour graph and leaves the rest empty, rather than being
  stretched across it — and a stretch when Corral was not running stays empty
  too, because it will not draw across a sleep it did not observe.
- **Light or dark.** Corral follows the system, or you can pin it either way
  in **Settings → General** (⌘,) — a window you leave open all day is
  the kind you might want dark on a light desktop.
- **Sorting.** By how long it has been running (the default — the thing you
  forgot about is the thing you came here to find), by memory, by CPU across the
  whole group, or by project name. Each order has an obvious direction, so
  picking one applies it; picking the same one again reverses it. Remembered
  between launches.
- **Tabs.** ⌘1 Agents, ⌘2 Usage, ⌘3 Insights, ⌘4 On disk, ⌘5 Sandboxes,
  ⌘6 Commands — also under View.
- **Search.** ⌘F in either pane. An agent matches on its project, path, tool,
  version, pid, terminal, command line — and on what it spawned, so searching
  for an MCP server finds the agent running it.
- **Every command they ran, searchable.** Turn on the command history and a
  Commands tab keeps what Claude Code and Codex ran — the command, where,
  when and whether it worked, never your prompts or the output — long after
  the tool has deleted its own transcript. See [Command
  history](#command-history).
- **What they left on disk.** A second tab measures every cache, superseded
  version and log the tools have accumulated, sorted by how safe it is to
  remove. On the machine this was written on that came to 14 GB.
- **How you work with them.** An Insights tab reads your Claude Code and Codex
  transcripts and the git history next to them, and turns your habits —
  planning first, testing before trusting, steering, running agents side by
  side — into badges, with a card you can share. See [Insights](#insights).
- **Agents in sandboxes.** An agent run under [brig](https://brig.sh) lives in
  a microVM, where the Mac's process table cannot see it. Corral lists each
  sandbox as a row — its VM, its network, the terminal attached to it — with
  who the agent inside is signed in as, and what is running in the guest. A
  Sandboxes tab has the rest. See [Sandboxes](#sandboxes).

Supported: **Claude Code**, **Claude** (desktop), **Codex**, **Cursor** and its
CLI agent, **Windsurf**, **Kiro CLI**, **Kiro Crew**, **Kiro** (the IDE),
**Antigravity**, and any of them running in a **brig** sandbox.

## What the colours mean

Every row carries a dot. There are five states, and each one is a different
decision:

| | State | Means |
|---|---|---|
| 🟢 | **working** | Using the CPU, or writing to its terminal right now. |
| 🔵 | **waiting** | The agent is parked, but a build, test run or MCP server *it started* is busy. It is waiting on its own work. |
| ⚪ | **idle** | Nothing for under an hour. Normal between prompts. |
| 🟡 | **idle** (amber) | Nothing for an hour to a day. Worth a look. |
| 🔴 | **abandoned** | Nothing for over a day. Almost certainly forgotten. |

The same legend is in the app, behind the **?** next to the search field.

**How it is measured, and what that cannot see.** Corral watches two things: how
much CPU a process has used since the last sample, and the last write to its
controlling terminal. It does not watch the network, so an agent waiting on a
reply from the model is, strictly, doing neither. In practice that gap stays
green: CLI agents animate a thinking indicator while they wait, and that redraw
is a terminal write. Output within the last 30 seconds counts as working.

Two honest limits:

- **`waiting` is inferred from children, not from the agent.** A `swift build`
  burning a core proves its agent is working; an agent thinking quietly with no
  children and no output does not look busy, because nothing observable says it
  is. Before this existed, such a group read as plain `idle` — and was offered
  up to the Reclaim button along with the genuinely forgotten ones.
- **An agent with no controlling terminal has only CPU to go on.** Its idle time
  can then only reach back to when Corral opened, which is why those rows say
  "quiet since Corral opened" rather than "idle", and why they are never
  bulk-stopped. `corral list` makes the same distinction in text.

## Usage

How much have you got left, and how full is each conversation. Two different
questions: an allowance belongs to the account and refills on a clock, a context
window belongs to one conversation and is the only one of the two you can do
something about right now.

They show in three places — a line on the right or left edge of the screen (or a
strip at the top) that opens into a ring per vendor when you go near it, a
**Usage** tab in the window, and
the fullness of each conversation in its own row of the agent list.

Where the figures come from differs by tool, and Corral says so rather than
leaving a gap:

| | Allowance | Context |
|---|---|---|
| **Codex** | from its own rollout logs, unasked | yes |
| **Claude Code** | needs the status line, below | yes |
| **Cursor** | not published anywhere on your Mac | needs the status line |
| **Kiro CLI**, **Kiro Crew** | asked of Kiro's servers, if you turn that on | yes, from its session files |
| **Antigravity** | not published; conversations are encrypted | no |

Codex writes its limits into every session log it keeps, so those are free —
and the plan on the pill comes from its sign-in file rather than from the last
turn, so an upgrade shows the day it happens rather than the next time Codex
runs. The
other two record nothing — but both hand their figures to a status line command
on every update, and Corral can be that command. Turn it on in **Settings → Usage**
(⌘, — or *Settings…* on the menu bar item), or from the Usage tab. It asks first, shows
the exact setting it will add to `~/.claude/settings.json` or
`~/.cursor/cli-config.json`, keeps a timestamped copy of the file, and refuses
to touch a status line you already set up.

The **Usage** tab has a *Reporting* section saying, in a sentence per tool,
whether Corral is being told anything and what to do if it is not — including
when everything is already on. It used to appear only inside a panel that had no
figures, which put it out of sight exactly when someone came looking: a tool
reporting nothing because it has not run looks identical to one reporting
nothing because it was never asked to. Codex is listed there too, with nothing
to press: it writes its limits into its own session logs, and while it does have
hooks — the same seven events Claude Code has — their payload carries session
and tool metadata and no usage at all, so a status line would add nothing. What
refreshes Codex is running Codex.

Kiro is the third kind. Kiro CLI writes every session to
`~/.kiro/sessions/cli/` — the working directory, how full the window is and
what each turn cost, in credits — and a lock file naming the process holding
it. That pid is a descendant of the `kiro-cli` Corral lists, so the match is
exact where every other reader has to reason from paths and times. Kiro Crew's
agents are Kiro CLI engines it starts per session, so they read the same way
and are listed under the Crew app.

What the account has left is not on this Mac at all, and this is one of three
places Corral will use the network (the others are the [update check](#updates)
and the [agent version check](#agent-versions)) —
off until you turn it on, from **Settings → Usage → Ask Kiro for Account Usage** or the
Usage tab. It asks first, in a
dialog that says exactly what happens: every five minutes Corral reads the
sign-in token Kiro CLI keeps in its own store, sends one HTTPS request to the
fixed AWS host the Kiro IDE itself uses (`GetUsageLimits`), and keeps the
numbers that come back — credits used, the plan's limit, when it resets, any
bonus pool. The token is held for one request and never written down or
logged; the request follows no redirects; Corral never refreshes the token, so
when it runs out the panel says to run Kiro CLI, which does. Turning it off
forgets the figures.

Antigravity keeps its conversations encrypted — the bytes are random from the
first one — and fetches its per-model rate limits from Google when the app
asks. What it does leave readable is its own list of conversations, with a
title, a workspace and the time of the last write, and that is what Corral
shows: what the agent last worked on, in which project, and how long ago.

What Corral keeps out of what those tools send is the session id, the working
directory, the context size and any limit percentages. Not the transcript path,
not the branch, not the pull request — the payload describes what you are
working on, and none of that is any of its business.

Every figure carries the date the tool wrote it. They are a by-product of the
last turn an agent took, so a tool you have not run this week reports a
week-old percentage, and one shown bare would read as current.

### Which models

Under the allowance, the same panel says which models did the spending, over
the last five hours and the last seven days. That one is counted rather than
reported: every assistant turn in a session log names the model that produced
it and the tokens it took, so the arithmetic is Corral's own.

It is a share of **output**, and it is labelled as one. Input is mostly cache
reads — 621 million of them against 2.7 million produced tokens, on the machine
this was written on — so a bar drawn on the total would be a bar about caching.

Kiro's is counted in **credits**, because that is what Kiro writes: every turn
carries the metering entries it was billed, and its token fields are zero. The
bars for Kiro are shares of credits and say so. Antigravity's are not counted
at all — there is nothing readable to count — and the panel says that too.

Codex is read from two places. Its rollout logs give a turn-by-turn split and
are used wherever they exist; alongside them it now keeps a SQLite database with
a row per session, and that is read for sessions no rollout file describes. The
database is opened read-only, and only the four columns this needs are named —
the same table holds the first message of every session, its title and its git
branch. It reports one figure per session with no split anywhere in it, so a
breakdown that draws on it is about **tokens** rather than output and says
`Tokens by model` instead. Codex keeps a `rollout_migration_state` table of its
own, which is it saying the JSONL files are on their way out; when that day
comes, this keeps working.

A *limit* per model is a different thing, and mostly it is not available.
Claude Code does track `seven_day_opus` and `seven_day_sonnet`, but writes
neither to disk nor to its status line. Codex can meter a model family on an
allowance of its own — its protocol names each pool with a `limit_id` and a
`limit_name`, and a turn reports the pool the model it ran on draws from — so
Corral keeps the newest reading per pool across recent sessions and shows a
second pool as its own set of bars, named after it. On the machine this was
written on every turn has reported the one default pool, which is what most
accounts will see. The vendors also weight models against each other in ways
nothing local can see, so a model with 40% of the output has not necessarily
taken 40% of the week — and Corral does not say it has.

Still no network. These are files the tools put on your machine.

### What each agent spent

Every row for Claude Code, Codex, Kiro CLI or Kiro Crew carries a **tokens**
figure: what that agent has gone through since its process started. It is the
token counterpart of CPU time — a running total for the life of the process —
except that nothing keeps tokens per process, so Corral keeps it, from the logs
each tool writes turn by turn.

- **Subagents count.** Claude Code gives every subagent its own transcript — a
  Task call, an Explore pass, a teammate in an agent team, a subagent's own
  subagent — in `<session>/subagents/`, and none of their turns appear in the
  main transcript. On one session on the machine this was written on, the
  subagents had done most of the work. Kiro Crew runs several sessions at once,
  one engine each; every session whose lock names one of its engines is its.
- **Counted once.** Claude writes one message many times as it streams; the
  largest copy is kept and the others are not counted. Codex sometimes repeats a
  `token_count` event; Corral differences its running total instead of adding
  up turns, which reproduces Codex's own figure for every rollout to the token.
  A log belongs to one agent at a time, and a session resumed by a new process
  is split at the moment that process started.
- **Hour by hour, on the clock the logs kept.** Point at the figure for the last
  24 hours as bars, one an hour, the same instrument as the header graph — and,
  when other agents or earlier sessions worked in the same folder, what the
  project has spent today, over 7 days and in all. An hour before the agent
  started is an empty slot; an hour it spent waiting is a zero.
- **Kept, and counted in the background.** Corral counts from the menu bar
  with its window closed. Every turn lands in the hour its own timestamp says,
  so a Mac that slept or a Corral that was quit delays the count rather than
  losing it: an agent Corral was following is caught up from its log on the
  next launch. Counts are kept in
  `~/Library/Application Support/Corral/token-ledger.json` — numbers, log paths
  and project paths, nothing that was said — for 180 days after the agent ends.

The figure is the whole total, cache reads included, because that is what the
model went through. The popover splits it into output, input, cache writes and
cache reads, and says what the pile actually **cost**, in the one unit that
compares with it: tokens read at full price. Cache reads cost a tenth of an
input token or less, writes and output more, so on the session this was written
against 5.05 billion tokens cost what 423 million read fresh would have — 8%,
because nearly all of them were the model re-reading its own context.

The 24-hour history draws that twice. First every token, faint, with the cost
on top of it on the same scale, so the part that cost anything is the coloured
part of each bar — in a long session, a sliver. Then the cost alone on a scale
of its own, because the hour that read most and the hour that cost most are
often not the same hour: the first request after a pause long enough for the
cache to expire rewrites the whole context at up to twice the input price, and
on this machine those hours ran at 99% and 196% of full price against a typical
6–12%.

The ratios come from each model's published list prices — Claude's and
OpenAI's, standard tier — and they are ratios, not a bill: nobody on a
subscription pays per token. Corral keeps the table, because it moves: cache
reads are 0.05× on Opus 5.5 and 0.025× on Fable 5.1 where they were 0.1×, and
OpenAI's output multiple runs from 5× to 8×. A model that is not in the table
is counted and drawn but **not priced**, and the popover says how much of the
total that is, rather than borrowing a price from the model's family.

Kiro is counted in credits, which is what it records, and credits are already a
cost. Cursor writes no running total anywhere, Antigravity's conversations are
encrypted and Windsurf writes nothing readable, so their rows have no figure
rather than a zero.

## What it costs to run

A monitor that shows you what is eating your CPU has no business being on that
list. A refresh takes **~8 ms** across ~550 processes — 0.4% of one core at the
two-second refresh rate. Measure it yourself with `Corral --bench`.

That took work. The first version read every process's argument vector every
tick, which allocates a megabyte a time, and cost 17% of a core. The fix is that
almost nothing about a process changes: its path, its arguments, its terminal
and what tool it belongs to are all fixed at birth, so they are asked once and
cached against the pid and its start time. Only memory and CPU are re-read.

Counting a week of transcripts for the per-model figures is a different size of
job — 296 MB of session logs on this machine — and it never runs on that timer
or on that thread. Transcripts nobody has written to in a week are not opened;
the rest are read backwards from the end and abandoned as soon as the week runs
out, which is 82 MB rather than 296 MB; and after the first pass each file is
read from where the last one stopped. That is **~3 s** once, in the background,
and **~30 ms** every refresh after it. Written the obvious way — `Data` split by
`Collection.split`, which walks it a byte at a time through the protocol — the
same pass took over four minutes.

The per-agent token figures are the same kind of job and get the same care. The
first pass after launch reads each running agent's logs back to the moment it
started — **2.8 s** for 13 agents on this machine, 1.7 s of it a single session
of five billion tokens and 70 subagents — on a queue of its own. After that a pass
every five seconds reads only what the agents have written since: **~4 ms**.

## Insights

You write software with agents mostly alone, with no sense of how you do it
compared with last month. The transcripts already know: every prompt, every
test run, every time you stopped the agent and turned it around. Insights reads
them and answers in numbers you can check.

```
  The Verifier — Trusts what passes, not what is promised.
  last 30 days · 34 sessions · 1758 prompts · 105 active hours · 434 commits

  CRAFT
    Locked  Plan First             9%               Bronze at 15%
    Bronze  Proof, Not Promises    43%              Silver at 55%
    Gold    Calm Debugger          1%
    …
```

**Badges.** Nineteen habits in five groups — craft, steering, orchestration,
output, rhythm — each with a bronze, silver and gold bar. Every badge says what
it measured and what the next tier needs; click one to see all three bars with
you placed among them. One with too little behind it (fewer than five sessions
that changed code, say) stays locked and says so, rather than rewarding or
scolding three sessions.

**An archetype** — the Architect, the Verifier, the Conductor, the Navigator,
the Shipper, the Night Owl — is the group of badges you are strongest in,
counting how far each badge is towards its next tier. Calm Debugger stays out of
it: whether a failed command is run again blind says more about the agent than
about you, and nearly everyone's agent earns that one gold. Under
the badges, **Next** picks the measurable habits still below silver and says
one thing to try for each.

**Plates.** Every badge has a picture, and none of them is a photograph or an
image file. Each is a small generative scene — a blueprint with contour lines
for planning, a wall of test results under a check, a heartbeat settling into a
flat line, a contribution grid, a crescent over a ridge — computed cell by cell
and printed through a Bayer 8×8 ordered dither in the badge's metal, like a
one-bit screen. Some are drawn from your own numbers: the conductor has as many
waves as you ran agents at once, the delegator as many spokes as it sent
subagents, the streak's flame grows with the streak. Each is labelled like a
figure in a manual, `FIG.03 · test-first`.

**English and Turkish.** Thanks, pushback and "run the tests" are matched in
both, with accents and the dotless ı folded away, because a pattern written for
English alone reads a Turkish speaker as someone who never thanks the agent and
never pushes back.

**Git.** A commit counts as made with an agent when it landed in the session's
repository while the session was at work, or when the transcript recorded its
hash. Only your commits: the repository's configured email. Corral uses a real
git binary (Homebrew, the command line tools or Xcode) and never `/usr/bin/git`,
which on a Mac without developer tools would pop an install dialog.

**The card.** *Share card* draws a 1200×630 picture — archetype, best five
badges with their plates, active hours, sessions, commits, agents at once, and
the archetype's own plate open in a window from the first Macs, striped title
bar, close box and all — and offers Copy
Image, Save PNG, the system share menu, Post on X and Post on LinkedIn. The last
two open the network's own compose page with the text filled in and the card on
the clipboard to paste. *README Badge* saves a self-contained SVG and copies the
Markdown to show it. No project names and no prompts are on any of them, and
none of them goes anywhere until you send it.

The first look reads every transcript from the last 90 days once — on the
machine this was written on, about ten seconds. After that only files that
changed are read again. Codex support is lighter than Claude Code's: its newest
rollouts run commands from a small script rather than naming them, so Insights
reads prompts, commands, failures and interrupts there, and leaves the rest.

## On disk

```
  20 items · 13,97 GB total
  (skipping versions in use: 2.1.227, 2.1.228, 2.1.231, …)

  SAFE TO CLEAR — 1,44 GB
    554,9 MB    Network cache            ~/Library/Application Support/Claude/Cache
    294,7 MB    Superseded versions      ~/.local/share/claude/versions/2.1.229
    …
  WILL BE DOWNLOADED AGAIN — 11,94 GB
    10,89 GB    Local agent VM image     ~/Library/Application Support/Claude/vm_bundles
     1,05 GB    Plugin cache             ~/.claude/plugins/cache
  YOUR DATA — 591,9 MB
    520,6 MB    Conversation history     ~/.claude/projects
```

Three groups, because "reclaimable" is not one thing:

- **Safe to clear** — caches the app rebuilds by itself. Ticked by default.
- **Will be downloaded again** — big, and fetched again on demand. Your call.
- **Your data** — transcripts, undo history, extensions. **Never** ticked for you.

A version that is currently running is never offered, whatever its number says.
Everything goes to the Trash, never `unlink`.

## Sandboxes

[brig](https://brig.sh) runs a coding agent in a Linux microVM of its own, through
a runtime called hull. On the Mac that leaves three processes, none of which says
`claude` anywhere Activity Monitor looks:

```
  hvi boot … --sandbox-id brig-claude-code            the VM
  hull network-gateway --socket …/sandbox-brig-claude-code.sock   its network
  hull exec -t … brig-claude-code -- claude           your terminal, attached
```

Corral puts them back together. Each names its sandbox in its arguments, so a
running sandbox is one row in the Agents list, named by its ref — the name every
`brig` command takes — with the agent inside on a pill, the machine (`microVM ·
4 vCPU · 4 GB · 198.18.1.2`) underneath, and the account the agent is signed in
to below that. Its memory is the VM's **footprint**, which is what Activity
Monitor shows: guest memory lives there and barely registers as resident size.
Its idle time comes from the attached terminal, the same honest clock every other
CLI agent gets, because that is where the agent inside draws its screen.

Open the row, or the **Sandboxes** tab (⌘5), for what only brig and the guest
can say:

- **Signed in as.** A sandbox has a home of its own, so the agent in it signs in
  on its own, and often as someone else. Corral reads the names (email,
  organisation, plan) from the agent's config in that home, which is a folder on
  your Mac, and says when it is not the account Claude Code on the Mac uses.
- **Inside the sandbox.** The guest's processes (the agent, its MCP servers, the
  build it started) with their memory, CPU and age, and the session file Claude
  Code keeps for each one. Guest pids belong to another kernel. Corral lists
  them and never signals one.
- **Machine, image, network.** vCPUs and RAM, the guest kernel and load, the
  image it booted, whether its network is isolated, whether the way out is
  filtered, the ports it publishes.
- **Policies and credentials.** What is bound, and which secrets the run is
  handed, by name. Corral never opens a secret; it asks `brig plan`, which does
  not either.
- **brig on this Mac.** Versions, the image store, `brig doctor`'s findings,
  and the agents you can run.

From there: **Open Shell** (`brig sh <ref>` in Terminal), **Follow Log**,
**Reveal Home**, and **Stop**, which is `brig stop <ref>`. A sandbox is stopped
through brig and nothing else. Signalling the VM would leave brig's records
saying it still runs, so there is no Force Quit, and **Reclaim never includes a
sandbox** however long it has been quiet.

How it is read: the row needs no subprocess, only the process table and brig's
own `~/.brig/sessions.json`, so `corral --list` shows sandboxes too. The tab adds
brig's read-only verbs (`ls`, `plan`, `network ls`, `agent ls`, `doctor`, all
`--json`) every 15 seconds, and one read-only `ps` in each running guest every 5,
**only while the window is open**. They run with `DO_NOT_TRACK=1`, which brig
and hull honour for that one call without writing anything down, so if you have
turned brig's telemetry on, Corral's polling is not counted as you using brig.

Without brig installed, the tab says what it is and links to
[brig.sh](https://brig.sh).

## Install

Download the latest `Corral-<version>.dmg` from the
[releases page](https://github.com/popyapp/corral/releases), open it and drag
Corral to Applications. Every commit on `main` publishes a build, each one
listing its SHA-256 and the exact commit it came from — `Corral --version`
prints that commit back to you, and **About Corral** shows the same pair as
`Version 0.1.5 (a1b2c3d)`, with the hash linking to that commit on GitHub.

A build made locally with `make app` has no release number, so it takes one
from git instead: the last release tag plus how far past it the tree is, as
`0.1.5+3`. If the tree had uncommitted changes the hash carries a `-dirty`
suffix, and About says the binary matches no commit at all.

Each release says how it was signed. A notarised build opens on a double click;
anything else needs right-click → Open the first time. See
[Signing and notarisation](#signing-and-notarisation).

Or build from source (macOS 13+, Xcode command line tools):

```sh
git clone https://github.com/popyapp/corral.git
cd corral
make app        # builds build/Corral.app
open build      # then drag Corral.app to /Applications
```

Or during development:

```sh
swift run Corral            # the window
swift run Corral --list     # the same inventory, printed
```

### Updates

The first time a downloaded build opens, it asks whether to check for updates.
Say yes and Corral sends one HTTPS request to `api.github.com` for the latest
release when it opens and once a day while it stays open — no identifier, no
version, nothing about your agents; GitHub sees a request from your address, as
it would for any page you open. When there is a newer one it says so, once
per release, with a link to the release page; it never downloads or installs
anything itself. **Settings → Updates** turns it on or off, and **Check for
Updates…** in the Corral menu and the menu bar item asks once, whenever you like,
either way. A build made with `make app` or `swift run` never asks or checks by
itself.

### Agent versions

Each row's version can say where it stands. **Green** is the publisher's latest
release. **Amber** is the newest copy on this Mac when a newer release is out,
so the Mac has not updated yet. A version that a newer copy on this Mac has
already overtaken keeps the tool's own colour: the agent started before the
update landed, and a new session runs the newer one. Point at the version for
which numbers it was measured against.

The newest copy on this Mac comes from where each tool installs itself: the
versions directories of Claude Code and Cursor's CLI agent, the Kiro CLI app
bundle, and for Codex every install it has — the standalone installer's
releases, Homebrew, and npm, bun or pnpm. Codex's running version comes from
the same places; a `codex` found anywhere else keeps no record of its version
and keeps its colour.

The latest release:

- **Codex** checks for itself, every twenty hours while it runs, and writes down
  what it found in `~/.codex/version.json` — against Homebrew's cask for a
  Homebrew copy, GitHub's latest release otherwise. Corral reads that file, so
  Codex needs nothing sent and no yes.
- **Claude Code, Cursor and Kiro** have to be asked, so this is off until you
  say yes. Corral asks once, after the update question, and only when one of
  them is installed. Say yes and Corral sends one HTTPS request per installed
  agent when it opens and every six hours while it stays open:
  `registry.npmjs.org` for Claude Code's release tags (following
  `autoUpdatesChannel` in Claude Code's settings, so `stable` is measured
  against stable), `cursor.com/install` for the build Cursor's installer
  downloads, and the release manifest on
  `desktop-release.q.us-east-1.amazonaws.com`, the host Kiro CLI's own updater
  reads. Nothing about your agents, projects or usage goes with them.

An answer older than two days is not trusted, so a Codex that has not looked
in a while, or a Mac that has been offline, leaves the colours as they were.
Turning the asking off drops what it found. **Settings → Updates** has the
switch. A Kiro CLI on 2.x shows amber while 3.x is out, which is true, even
if the move to 3 is one Kiro's updater makes you take by hand. Gemini CLI is
not recognised by Corral yet.

## Signing and notarisation

Downloaded apps that Apple has not seen get stopped by Gatekeeper, so releases
are signed with a Developer ID certificate and sent to Apple to be notarised.
That is not App Store review — nobody reads it. Apple scans the binary and
usually answers in minutes, and what it buys is an app that opens on a double
click instead of one that has to be right-clicked past a warning.

Usually. The queue belongs to Apple, and it has taken over half an hour for one
small app with the service reporting itself healthy — so the build waits thirty
minutes and then ships the signed build anyway rather than throwing the release
away over weather. A refusal is a different thing: it means something is wrong
with what was sent, and it stops the release. So a download is in one of three
states and the notes say which — notarised, Developer ID signed with no ticket
stapled, or ad-hoc. Only the last one is unsigned in any meaningful sense; the
middle one is checked with Apple over the network at first launch instead.

Corral is **not** on the Mac App Store and cannot be. Two of the calls it is
built on are refused inside the App Sandbox, measured rather than assumed:

- `proc_pid_rusage` returns `EPERM` for every other process, so there is no CPU
  and no memory — which is the header, the graph, the idle detection and the
  whole Reclaim feature.
- `$HOME` is redirected into the app's container, so the logs the agents keep
  for themselves are unreachable, and with them every line about what an agent
  is doing or how full its context is.

Everything else survives the sandbox, including reading the process table,
argument vectors, paths and working directories. It is those two that decide it.

Builds are **universal** — Apple Silicon and Intel — under the **hardened
runtime**, with no entitlements at all. Nothing Corral reads needs one.

A fork needs none of this. With no secrets set the same workflow produces the
same artefacts, ad-hoc signed and unnotarised, and says so in its release notes.
To sign your own, set six repository secrets:

| Secret | What it is |
|---|---|
| `MACOS_CERTIFICATE_P12` | Developer ID Application certificate, exported as `.p12`, base64 |
| `MACOS_CERTIFICATE_PASSWORD` | the password you gave that export |
| `MACOS_SIGNING_IDENTITY` | e.g. `Developer ID Application: Name (TEAMID)` |
| `AC_API_KEY_ID` | App Store Connect API key id |
| `AC_API_ISSUER_ID` | that key's issuer id |
| `AC_API_KEY_P8` | the key's `.p8` file, base64 |

An API key rather than an Apple ID and password: it has no second factor to get
stuck on, and it can be revoked on its own. The workflow imports the certificate
into a keychain that dies with the runner, and deletes both the keychain and the
key file whatever happens.

Locally:

```sh
CODESIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./scripts/make_app.sh
./scripts/notarize.sh build/Corral.app        # skips itself without credentials
```

## Terminal mode

```sh
Corral --list                  # human-readable
Corral --list --json           # machine-readable
Corral --list --search recall  # only agents matching a project, tool or pid
Corral --disk           # what is on disk (read-only; nothing is deleted)
Corral --insights       # habits and badges from the last 30 days
Corral --insights --days 90 --json   # the same figures for a script, or an agent
Corral --bench          # how much a refresh costs
Corral --commands --search '"docker compose"' --days 30 # the command history
Corral --commands --project heroshot --failed --json    # what failed there
```

```
  17 agents · 98 processes · 2,44 GB · 11 projects · 17 idle

  Claude Code 2.1.227  ·  pid 5777
    project   ~/code/heroshot
    up        6.1d    cpu 39.2s    mem 88,5 MB    idle 15.0h
    tty       /dev/ttys016
    children  4 — node (MCP server, pid 5800), node (MCP server, pid 5801), …

  Claude Code 2.1.332  ·  pid 4656
    project   ~/code/web
    up        31.9d    cpu 6.3m    mem 103,2 MB    idle 4m
    tty       /dev/ttys020
    children  2 — zsh (shell, pid 94840), node (child, pid 94841)
    command   node scripts/serve.mjs 8765  ·  3.0d  ·  idle, holding 4,9 MB  ·  pid 94840
```

`--json` gives the same commands under each agent's `commands`, with their
age, process count, memory and CPU.

## Commands left running

An agent runs every command the same way: it starts a shell and hands it the
command. Most are gone in seconds. The ones that are not are the ones it sent
to the background — `flutter run`, `npm run dev`, a test watcher — and nothing
stops them when the task they were for is over. On the Mac this was written
on, an agent had kept a `flutter run`, its Dart VMs and a simulator going for
nearly four days.

Corral treats a shell whose parent is an agent as one command, and everything
under that shell as what the command started. That includes the session a
Claude Code background job runs in under its daemon. A dev server or build
tool the agent starts directly counts too, unless it started with the agent:
that is an MCP server launched through `npm exec`, part of the agent itself.
MCP servers, `caffeinate` and other agents are never commands.

- **In the row**, a pill says how many commands have passed the alert age and
  how long the oldest has run: amber, then red after a day. Point at it for
  each command's CPU and memory.
- **In the details**, *Running commands* lists every command older than half a
  minute: the part of it that is running (`npm start`, not the `cd` and
  `npm ci` before it), its CPU and memory together with everything it started,
  and its age. Point at a command for the whole line the agent wrote. **Stop**
  ends the command and everything under it, children first, and leaves the
  agent running; the agent sees its command end.
- **A notification** arrives when a command passes the age set in **Settings →
  Alerts** (⌘,), three hours unless you change it, and again each time its age doubles:
  three hours, six, twelve, a day, two days. Several at once arrive as one
  notification. A command already days old the first time Corral sees it is
  mentioned once, not once for every step it passed. Click the notification to
  open the agent, or press **Stop Command** on it. The banner carries the
  command's start time as well as its pid, so a pid reused since the banner
  was posted is never stopped.

macOS asks whether Corral may send notifications the first time there is one
to send. Say no, or set the alert age to Never, and the row and the details
still mark these commands.

## Command history

An agent's commands are the part of a session you go looking for later: the
`docker run` with the right flags, the migration it ran against staging, the
`curl` that finally worked. Your shell history never sees them — the agent
runs its own shell — and the transcripts that do hold them cannot be searched
and do not last: Claude Code deletes its transcripts after 30 days.

Turn on the history, in the **Commands** tab (⌘6) or in **Settings → History** (⌘,), and
Corral keeps them:

```
  TODAY
  10:41  curl -s -m 8 -o /dev/null -w '%{http_code}' https://staging…/health   api   18s  exit 28
         Check whether staging is reachable again
  10:37  docker compose -f compose.test.yml up -d postgres                    api    4s
         Start the test database
```

- **What is kept.** The command, the folder it ran in and the project the
  session started in, the git branch, the agent and session, when it started
  and ended, and how it ended: an exit code, interrupted, never run (turned
  down, or stopped by a permission rule or a hook), or sent to the background.
  Claude Code's one-line description of each command comes with it. A command
  longer than 8,000 characters — a heredoc writing a file, usually — keeps its
  first 8,000.
- **What is not.** Your prompts, the agent's replies, and the command's output.
- **Secrets.** Before a command is kept, values that announce themselves are
  replaced with `[REDACTED]`: a variable or flag whose name says token,
  secret, password or key (`API_KEY=…`, `--token …`), an `Authorization`
  header, a password in a URL or after `curl -u`, a private key block, and the
  prefixes the big providers put on their keys (`sk-`, `ghp_`, `AKIA`, `xoxb-`
  and the like). A secret with no name and no prefix looks like any other
  string and is kept as written.
- **Where from.** Claude Code's transcripts, subagents and background jobs
  included, and Codex's. Turning the history on reads every transcript still
  on disk — on the Mac this was written on, 28,000 commands going back four
  months, read in about twenty seconds. After that Corral reads only what has
  been added, every 30 seconds while it runs; a session from while Corral was
  closed is read the next time it opens, if the tool has not deleted it by
  then. Codex compresses a finished session with zstd, which macOS does not
  ship; with Homebrew's `zstd` installed those are read too. Cursor and Kiro
  are not read yet.
- **Finding one.** Search matches every word you type in the command, its
  description, its folder and its branch; words in double quotes
  (`"flutter run"`) are found together, as one phrase. Narrow it to one project, one agent,
  or only the commands that failed or were stopped. Click a command for
  everything kept about it, **Copy Command**, **Copy with cd** — the command
  prefixed with a `cd` to where it ran — and **Show in Finder**.
- **Over time.** A chart above the list counts the commands each five
  minutes, with the same filters, the failed share of each column in red.
  Under the line, each column hangs down as far as the longest of its commands
  ran: a minute reaches the first guide, ten minutes the second, an hour the
  foot. A build that held an agent for twenty minutes is then a deep column,
  not one more tick among the quick ones. Point at a column to read both and
  the command's name; click the chart to look back 3, 6, 12 or 24 hours.
- **Keeping and deleting.** Commands are kept for a year unless you pick 90
  days or forever in **Settings → History**. **Delete History…** there deletes everything
  kept so far; commands still in the transcripts are not read back in, and new
  ones are added while the history is on. Turning the history off stops adding
  commands and keeps what is there until you delete it.

The history is `~/Library/Application Support/Corral/commands.sqlite`, a
SQLite file readable by you alone. `corral --commands` reads it too, after
catching up with the transcripts, so it is current whether or not the window
is open.

## Stopping things

- **Quit** sends `SIGTERM` — the agent gets to exit cleanly — then waits and
  tells you honestly if anything ignored it.
- **Force Quit** sends `SIGKILL`.
- Either way, **children are stopped before the agent**. Kill the agent first
  and its MCP servers get reparented to `launchd`, where they sit forever with
  nobody to talk to — which is exactly the mess this app exists to clean up.
- Corral refuses to signal anything that isn't yours, and never signals `launchd`
  or itself.
- A brig sandbox is stopped with `brig stop`, never with a signal, and is never
  part of Reclaim. See [Sandboxes](#sandboxes).
- One command an agent left running can be stopped on its own, from the
  details or from its notification, with the agent left running. See
  [Commands left running](#commands-left-running).

## Privacy and permissions

Corral needs **no special permissions** — no Full Disk Access, no accessibility,
no entitlements. Every fact it shows is already readable by any process running
as you: `sysctl` for the process table and argument vectors, `proc_pidinfo` for
working directories, `proc_pid_rusage` for CPU and memory.

The one thing macOS asks about is notifications, the first time Corral has a
command that has run too long to tell you about. They are posted on this Mac
and go nowhere else.

It reads the *argument* vector and deliberately stops there — the environment
block sits right after it in the same buffer and is full of API keys, so Corral
never reads that far.

The token ledger holds counts, the paths of the logs they came from and the
project folders they were spent in. Apart from the command history, nothing an
agent said is copied out of a transcript.

The [command history](#command-history) is off until you turn it on. It keeps
the commands agents ran — with secrets that announce themselves masked, and
never your prompts, the replies or any output — in
`~/Library/Application Support/Corral/commands.sqlite`, readable by you alone,
for a year unless you change it. **Settings → History** deletes it in one step. To read
Codex's compressed sessions it runs Homebrew's `zstd`, when that is installed,
on those files alone.

Insights reads transcripts in full, in memory, and keeps what it found in
`~/Library/Application Support/Corral/insights.json`: counts, times, project
folders and commit hashes. The one thing derived from what you typed is a short
hash of each prompt of eight words or fewer, so the same prompt sent forty times
can be recognised without being written down. It runs `git log` and
`git config user.email` in the repositories your sessions ran in, read-only.

Nothing leaves your machine, with three exceptions you have to turn on yourself:

- **Ask Kiro for Account Usage** sends Kiro CLI's own sign-in token to Kiro's
  servers to read the account's credit balance, and nothing else. It is off by
  default, asks before it starts, and is described in full under
  [Usage](#usage).
- **Check for updates automatically** asks GitHub for the latest release, with
  nothing about you in the request. A downloaded build asks before the first
  check; see [Updates](#updates).
- **Ask for the latest agent versions** asks npm, Cursor and Kiro for the latest
  release of the agents installed here, with nothing about you in the request.
  It asks before the first check; see [Agent versions](#agent-versions).
  Codex's own update check is read from its file instead, with nothing sent.

Every other line of the app is file reads, and, for [brig sandboxes](#sandboxes)
while the window is open, brig's own read-only commands on this Mac.

Sharing an Insights card is something you do, not something Corral does: Post
on X and Post on LinkedIn open the network's compose page in your browser with
the text filled in, and you decide whether to send it.

## Something wrong?

[Open an issue](https://github.com/popyapp/corral/issues). The same link is
under **Report a Problem…** in the app's Help menu and in the menu bar item,
and About Corral names the exact commit you are running.

## Tests

```sh
swift test
```

Cursor, Codex and Windsurf have to work on a machine that has never run them, so
most of the suite feeds the catalog the exact executable paths those tools
produce — including `CursorUIViewService`, the macOS text-input helper that a
naive name match would list as Cursor and offer to kill.

The live tests go further: they **compile a small binary named `codex`**, run it
in a temp project directory, and assert Corral finds it, names the project, and
can stop it. Copying `/bin/sleep` and renaming it does not work — macOS SIGKILLs
an Apple-signed binary running from the wrong place — so the test builds its own.

## Building

```sh
make build   # swift build
make test    # swift test
make app     # build/Corral.app
make dmg     # build/Corral-<version>.dmg, mounted and verified
make list    # run the CLI against your own machine
make icon    # regenerate the .icns (needs librsvg)
make clean
```

## License

MIT
