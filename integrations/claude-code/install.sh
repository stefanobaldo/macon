#!/bin/sh
# Installs the macon hooks for Claude Code: three entries in the user's
# ~/.claude/settings.json that record which agent sessions are mid-turn and
# propose the end of a session once none is. See README.md beside this file.
#
# Separate from the repository's install.sh on purpose: that one asks for a root
# password, writes to a system prefix and registers a LaunchDaemon. This one
# edits a JSON file in the user's home and needs no privilege at all. Bundling
# them would mean an agent integration rode in on a root install, which nobody
# asked for.
#
# Usage: sh integrations/claude-code/install.sh [--remove] [--settings FILE]
set -u

SETTINGS=${MACON_CLAUDE_SETTINGS:-$HOME/.claude/settings.json}
SKILLS_DIR=${MACON_SKILLS_DIR:-$HOME/.claude/skills}
PYTHON=${MACON_PYTHON:-python3}
MODE=install

while [ $# -gt 0 ]; do
    case $1 in
        --remove) MODE=remove; shift ;;
        --settings)
            if [ $# -lt 2 ]; then
                printf 'macon: --settings needs a file\n' >&2
                exit 1
            fi
            SETTINGS=$2
            shift 2
            ;;
        -h | --help)
            printf 'usage: sh install.sh [--remove] [--settings FILE]\n'
            exit 0
            ;;
        *)
            printf 'macon: unknown argument: %s\n' "$1" >&2
            exit 1
            ;;
    esac
done

# Refused rather than escalated: root's settings file is not the one the
# agent reads, and a root-owned ~/.claude is a mess to undo.
if [ "$(id -u)" -eq 0 ]; then
    printf 'macon: do not run this with sudo -- it edits your own settings.\n' >&2
    exit 1
fi

# The absolute path, resolved now: a hook does not inherit an interactive
# shell's PATH. MACON_BIN exists for the tests.
MACON_BIN=${MACON_BIN:-$(command -v macon 2>/dev/null || :)}
if [ -z "$MACON_BIN" ] && [ "$MODE" = install ]; then
    printf 'macon: macon is not on PATH; install it first (sh install.sh)\n' >&2
    exit 1
fi

# Every command carries the marker, which is how a later run finds its own
# entries and nobody else's. Redirected and `|| true`d because a hook that
# exits non-zero blocks the host's event: a macon that is absent, refusing or
# broken must never stop a tool call or keep an agent from stopping.
#
# $PPID is written into the JSON unexpanded on purpose: it resolves in the hook
# shell, at event time, to the session's own `claude` process -- which is the
# identity the ledger is keyed on when the payload carries no session id.
MARK='# macon-await-done'
CMD_STOP="$MACON_BIN done --auto --grace 600 --host-pid \$PPID >/dev/null 2>&1 || true $MARK"
CMD_BUSY="$MACON_BIN busy --auto --host-pid \$PPID >/dev/null 2>&1 || true $MARK"

SNIPPET=$(cat <<EOF
{
  "hooks": {
    "Stop":             [{"hooks": [{"type": "command", "command": "$CMD_STOP"}]}],
    "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "$CMD_BUSY"}]}],
    "PreToolUse":       [{"hooks": [{"type": "command", "command": "$CMD_BUSY"}]}]
  }
}
EOF
)

if ! command -v "$PYTHON" >/dev/null 2>&1; then
    printf 'macon: python3 is needed to edit %s safely and was not found.\n' "$SETTINGS" >&2
    printf 'macon: merge this into the file by hand:\n%s\n' "$SNIPPET" >&2
    exit 1
fi

# The one JSON edit. Everything that is not a macon entry is carried through
# untouched; macon's own entries are replaced, not appended, so the script is
# idempotent. A settings file that does not exist yet is created; one that does
# not parse is left alone and reported.
if ! "$PYTHON" - "$SETTINGS" "$MODE" "$MARK" "$CMD_STOP" "$CMD_BUSY" <<'PY'
import json, os, sys
path, mode, mark, cmd_stop, cmd_busy = sys.argv[1:6]
try:
    with open(path) as f:
        data = json.load(f)
except FileNotFoundError:
    data = {}
except ValueError as e:
    sys.stderr.write("macon: %s is not valid JSON (%s); not touching it\n" % (path, e))
    sys.exit(1)
hooks = data.setdefault("hooks", {})
def strip(entries):
    out = []
    for entry in entries:
        kept = [h for h in entry.get("hooks", []) if mark not in h.get("command", "")]
        if kept or not entry.get("hooks"):
            entry = dict(entry); entry["hooks"] = kept; out.append(entry)
    return out
for ev in list(hooks):
    hooks[ev] = strip(hooks[ev])
    if not hooks[ev]:
        del hooks[ev]
if mode == "install":
    for ev, cmd in (("Stop", cmd_stop), ("UserPromptSubmit", cmd_busy), ("PreToolUse", cmd_busy)):
        hooks.setdefault(ev, []).append({"hooks": [{"type": "command", "command": cmd}]})
if not hooks:
    del data["hooks"]
os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
tmp = path + ".macon.tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2); f.write("\n")
os.replace(tmp, path)
PY
then
    exit 1
fi

# The skill this integration used to ship. A machine that installed it before
# the hooks would otherwise carry both triggers.
if [ -d "$SKILLS_DIR/macon-sentinel" ]; then
    rm -rf "$SKILLS_DIR/macon-sentinel"
    printf 'removed the old macon-sentinel skill from %s\n' "$SKILLS_DIR"
fi

if [ "$MODE" = remove ]; then
    # Removing the hooks removes what maintains the ledger; clear it rather
    # than leave entries nothing will ever sweep.
    rm -rf "${MACON_STATE:-$HOME/.local/state/macon}/busy"
    printf 'removed the macon hooks from %s\n' "$SETTINGS"
    exit 0
fi

printf 'installed the macon hooks into %s\n' "$SETTINGS"
printf 'arm with: macon on 8 --await-done   (while the agent session is running)\n'
