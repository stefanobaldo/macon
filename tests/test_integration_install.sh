#!/bin/sh
# The integration's installer, against a scratch settings file. It must write
# exactly three hooks, leave unrelated content intact, be idempotent, remove
# what it wrote on --remove, and refuse to guess at a JSON edit when python3 is
# not there to do it.
# shellcheck source=tests/helpers.sh
. "$TESTS_DIR/helpers.sh"

INSTALL="$REPO_DIR/integrations/claude-code/install.sh"
T=$(mktemp -d)
SETTINGS="$T/settings.json"
SKILLS="$T/skills"
MACON_CLAUDE_SETTINGS=$SETTINGS
MACON_SKILLS_DIR=$SKILLS
MACON_BIN=/opt/fake/macon
export MACON_CLAUDE_SETTINGS MACON_SKILLS_DIR MACON_BIN

# Reads back a hook command for an event, through the same python the
# installer uses, so the assertion and the write share one JSON parser.
hook_cmd() {
    python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))
for e in d.get("hooks",{}).get(sys.argv[2],[]):
    for h in e.get("hooks",[]):
        if "macon-await-done" in h.get("command",""): print(h["command"])' \
        "$SETTINGS" "$1"
}
count_macon_hooks() {
    python3 -c 'import json,sys
d=json.load(open(sys.argv[1])); n=0
for ev in d.get("hooks",{}).values():
    for e in ev:
        n+=sum(1 for h in e.get("hooks",[]) if "macon-await-done" in h.get("command",""))
print(n)' "$SETTINGS"
}

# No settings file yet.
assert_ok "install creates the settings file" sh "$INSTALL"
assert_ok "the file is valid JSON" python3 -c "import json;json.load(open('$SETTINGS'))"
assert_eq "3" "$(count_macon_hooks)" "three hooks were written"
# The hook lines carry the occupancy protocol: busy on the turn-opening
# events, done on Stop, and a LITERAL $PPID that the hook shell resolves to
# the host process at event time -- an installer that expanded it would bake
# in its own transient pid.
# shellcheck disable=SC2016  # unexpanded is precisely what is asserted
PPID_LITERAL='$PPID'
assert_contains "$(hook_cmd Stop)" \
    "/opt/fake/macon done --auto --grace 600 --host-pid $PPID_LITERAL" \
    "Stop proposes the end with a 600s grace, naming the host session"
assert_contains "$(hook_cmd Stop)" "|| true" "and can never fail the host"
assert_contains "$(hook_cmd UserPromptSubmit)" \
    "/opt/fake/macon busy --auto --host-pid $PPID_LITERAL" \
    "a prompt marks the session mid-turn"
assert_contains "$(hook_cmd PreToolUse)" \
    "/opt/fake/macon busy --auto --host-pid $PPID_LITERAL" \
    "a tool call marks it too"
assert_eq "" "$(hook_cmd SubagentStop)" "SubagentStop is not wired"

case "$(cat "$SETTINGS")" in
    *'undone --auto'*) _assert_fail "the undone hook line is gone" ;;
    *) printf '  ok: the undone hook line is gone\n' ;;
esac

# Idempotent: a second run leaves exactly three.
assert_ok "a second install succeeds" sh "$INSTALL"
assert_eq "3" "$(count_macon_hooks)" "and does not duplicate the hooks"

# A machine that installed the previous hooks gets them replaced, not joined:
# the marker strip is the migration.
python3 - "$SETTINGS" <<'MIGRATE'
import json, sys
d = json.load(open(sys.argv[1]))
d["hooks"]["UserPromptSubmit"].append(
    {"hooks": [{"type": "command",
                "command": "/old/macon undone --auto >/dev/null 2>&1 || true # macon-await-done"}]})
json.dump(d, open(sys.argv[1], "w"))
MIGRATE
assert_ok "a reinstall over the previous hooks succeeds" sh "$INSTALL"
assert_eq "3" "$(count_macon_hooks)" "and still leaves exactly three"
case "$(cat "$SETTINGS")" in
    *'undone --auto'*) _assert_fail "a stale hook line is replaced on reinstall" ;;
    *) printf '  ok: a stale hook line is replaced on reinstall\n' ;;
esac

# Unrelated content survives both a merge and a removal.
python3 -c 'import json
d=json.load(open("'"$SETTINGS"'"))
d["theme"]="dark"
d["hooks"].setdefault("Stop",[]).append({"hooks":[{"type":"command","command":"echo mine"}]})
json.dump(d,open("'"$SETTINGS"'","w"))'
assert_ok "install merges into an existing file" sh "$INSTALL"
assert_eq "3" "$(count_macon_hooks)" "still three macon hooks"
assert_ok "the user's own setting survives" grep -q '"theme"' "$SETTINGS"
assert_ok "the user's own hook survives" grep -q 'echo mine' "$SETTINGS"

assert_ok "--remove succeeds" sh "$INSTALL" --remove
assert_eq "0" "$(count_macon_hooks)" "and removes every macon hook"
assert_ok "the user's own setting still survives" grep -q '"theme"' "$SETTINGS"
assert_ok "the user's own hook still survives" grep -q 'echo mine' "$SETTINGS"

# A stale skill from the previous integration is removed, and said so.
mkdir -p "$SKILLS/macon-sentinel"
: > "$SKILLS/macon-sentinel/SKILL.md"
assert_contains "$(sh "$INSTALL" 2>&1)" "skill" "install reports removing the stale skill"
assert_ok "and it is gone" test ! -e "$SKILLS/macon-sentinel"

# Without python3 the installer prints the snippet and refuses, rather than
# editing someone's settings file with sed.
MACON_PYTHON=/nonexistent/python3
export MACON_PYTHON
assert_fail "install without python3 exits non-zero" sh "$INSTALL"
assert_contains "$(sh "$INSTALL" 2>&1)" "PreToolUse" "and prints the snippet to paste"
unset MACON_PYTHON

# --remove clears the ledger: removing the hooks removes what maintains it.
MACON_STATE="$T/state"
export MACON_STATE
mkdir -p "$MACON_STATE/busy"
: > "$MACON_STATE/busy/stale-entry"
assert_ok "install before the removal" sh "$INSTALL"
assert_ok "--remove succeeds again" sh "$INSTALL" --remove
assert_ok "--remove clears the busy ledger" test ! -d "$MACON_STATE/busy"
unset MACON_STATE

rm -rf "$T"
