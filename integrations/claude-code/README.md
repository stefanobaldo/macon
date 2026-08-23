# macon + Claude Code

Optional hooks that end a macon session when the agent's work is actually over,
instead of leaving the Mac awake until the deadline — on any model, because the
model is not what decides.

`install.sh` in the repository root never touches this directory. Installing it
is a separate, deliberate act:

    sh integrations/claude-code/install.sh

It writes three hook entries into `~/.claude/settings.json` and nothing else —
no root, no LaunchDaemon, no change to macon itself. `--remove` takes them out
again, and clears the occupancy ledger described below: removing the hooks
removes what maintains it. A `macon-sentinel` skill left by an earlier version
is removed, since the hooks replace it.

## How to use it

Start your agent sessions. Then, **while at least one is still running**, arm
macon with the flag and close the lid:

    macon on 8 --await-done

Order does not otherwise matter — arm first, or arm with sessions already
hours in. The hooks read macon's state at every event, not once at session
start, and they track which sessions are working whether or not a night is
armed — so arming in the middle of a forty-minute build finds that build already
recorded. The one case that cannot work: if your only session had already
finished before you armed, nothing will ever fire, and the night runs to its
deadline.

Without `--await-done` the hooks are inert. That is the point: a night armed
for a `tmux` job, or for anything that is not an agent, cannot be ended by an
agent session that happens to finish.

## What the hooks do

| event | meaning | runs |
|---|---|---|
| `Stop` | the agent finished a turn | `macon done --auto --grace 600 --host-pid $PPID` |
| `UserPromptSubmit` | you sent a prompt | `macon busy --auto --host-pid $PPID` |
| `PreToolUse` | a tool is about to run, in any agent or subagent | `macon busy --auto --host-pid $PPID` |

The two `busy` hooks maintain a **ledger of occupancy**: one small file per
session, under your own state directory, saying that session is mid-turn right
now. `Stop` clears the session's own entry. Every entry records the process it
belongs to, so an entry whose session is gone — or whose process id has been
recycled by something else — is swept by the next reader rather than left to
hold a night open forever.

The ledger is kept for **every** session, armed night or not. That is what lets
you arm macon with work already running: occupancy is a fact about the host, not
about the night, and a session that has been building for forty minutes is
already in the ledger by the time you type `macon on`.

A `Stop` then does three things in order: clear its own entry, ask the ledger
whether anyone else is still mid-turn, and — only if nobody is — *propose* the
end, ten minutes out. While the proposal is counting down, any new prompt or
tool call marks its session busy again and withdraws it; and when the countdown
matures it asks the ledger a second time, landing the end only if the machine is
still quiet. So the end lands when **every** agent session on the machine has
finished its turn, and stayed finished for the grace.

`macon status` says so directly: while a night is armed, its `awaiting:` row
names how many sessions are holding the end open.

Some consequences worth knowing:

- A long tool call — a forty-minute build — is one turn, and it holds the end
  for its whole length without emitting anything. Silence is not quiet.
- An agent that stops to ask you a question has stopped. With the lid closed
  nobody answers, so the session is over and the machine sleeps. That is the
  right outcome.
- A `Stop` fired while background tasks are still running is not the end of the
  turn: the session stays marked and nothing is proposed.
- Two agents: the first to finish clears its own entry, sees the second still
  working, and proposes nothing. The night ends after the second one's turn
  ends and the grace runs out.
- The ten-minute grace now covers only one thing: you, with the lid open,
  between prompts. The long silences that used to need a generous grace are
  covered by occupancy instead.
- `--auto` is silent and exits 0 whatever it finds. A hook that fails blocks the
  host's event, so macon never fails from inside one — not even when it is not
  installed.

## What the agent should still know

The hooks decide *when*; the agent decides *what is left*. Everything durable
happens before the last stop: write any handoff to a file, not only to the
terminal; make the commits and the pushes; produce whatever report was asked
for. Ten minutes covers a closing message. It does not cover work the agent
meant to do "after".

## The trade-off, stated plainly

**This is still a hint, not a control.** Occupancy closes the case that used to
matter — a session working silently inside one long tool call — but it is built
on the events the host emits, and one path emits none.

Press `Esc` and the turn is aborted without a `Stop`. The session's ledger entry
stays, and it stays live for as long as the `claude` process does. If you then
walk away and close the lid on that session — interrupted by hand, never
resumed, never quit — every proposal is held, and the night runs to its soft
deadline exactly as it would have without this integration. It requires walking
away from a session you had just interrupted at the keyboard, and it fails in
the direction of a longer night rather than a shorter one.

That direction is what makes the rest survivable, because the sentinel is the
*weakest* signal in the poll order and cannot extend anything:

- Ended early, you lose the rest of the night's work. Nothing is left in a
  dangerous state — the machine restores and sleeps, which is the safe direction.
- Never ended, the session runs to its soft deadline exactly as it would have
  without this integration. You have lost nothing.
- Whatever a hook does, the **hard ceiling** is evaluated before every other
  signal. No file an agent can write extends a session.

So the worst case is a night that ends sooner than you wanted. If that is a bad
trade for your work, do not arm with `--await-done` — use `--busy-check` with a
predicate you trust, or just a deadline.

## Uninstall

    sh integrations/claude-code/install.sh --remove
