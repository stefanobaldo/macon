# macon + Claude Code

Optional hooks that end a macon session when the agent's work is actually over,
instead of leaving the Mac awake until the deadline — on any model, because the
model is not what decides.

`install.sh` in the repository root never touches this directory. Installing it
is a separate, deliberate act:

    sh integrations/claude-code/install.sh

It writes three hook entries into `~/.claude/settings.json` and nothing else —
no root, no LaunchDaemon, no change to macon itself. `--remove` takes them out
again. A `macon-sentinel` skill left by an earlier version is removed, since the
hooks replace it.

## How to use it

Start your agent sessions. Then, **while at least one is still running**, arm
macon with the flag and close the lid:

    macon on 8 --await-done

Order does not otherwise matter — arm first, or arm with sessions already
hours in. The hooks read macon's state at every event, not once at session
start. The one case that cannot work: if your only session had already finished
before you armed, nothing will ever fire, and the night runs to its deadline.

Without `--await-done` the hooks are inert. That is the point: a night armed
for a `tmux` job, or for anything that is not an agent, cannot be ended by an
agent session that happens to finish.

## What the hooks do

| event | meaning | runs |
|---|---|---|
| `Stop` | the agent finished a turn | `macon done --auto --grace 600` |
| `UserPromptSubmit` | you sent a prompt | `macon undone --auto` |
| `PreToolUse` | a tool is about to run, in any agent or subagent | `macon undone --auto` |

A stop *proposes* the end, ten minutes out. Any activity — in that session, in
another one, in a subagent — *withdraws* it. The end lands only when a proposal
has stood for the whole ten minutes, which means: **every session on the machine
has been quiet for ten minutes since the last one stopped.** Then macon sees the
sentinel at its next poll, restores your power configuration, and the Mac
sleeps.

Some consequences worth knowing:

- With the lid open and you still typing, every reply proposes and your next
  prompt withdraws. Reply, close the lid, walk away: ten minutes later it sleeps.
- An agent that stops to ask you a question has stopped. With the lid closed
  nobody answers, so the session is over and the machine sleeps. That is the
  right outcome.
- A long tool call — a forty-minute build — is one turn. Nothing fires until it
  ends.
- Two agents: the first to finish proposes; the second's tool calls withdraw;
  the second's stop proposes again. The night ends when both are done.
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

**This is still a hint, not a control.** Ten quiet minutes is a good proxy for
"finished" and not a proof of it. A session that pauses longer than that with
no activity at all will be ended.

That is survivable only because the sentinel is the *weakest* signal in the
poll order, and cannot extend anything:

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
