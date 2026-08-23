#!/bin/sh
# The occupancy ledger and the verb that maintains it: which host sessions are
# mid-turn right now, who writes that down, and who is allowed to end a night
# because of it.
# shellcheck source=tests/helpers.sh
. "$TESTS_DIR/helpers.sh"
setup_state
MACON_CLI_SOURCED=1
export MACON_CLI_SOURCED
# shellcheck source=lib/common.sh
. "$MACON_LIB/common.sh"
# shellcheck source=tests/fake-platform.sh
. "$TESTS_DIR/fake-platform.sh"
# shellcheck source=lib/decide.sh
. "$MACON_LIB/decide.sh"
# shellcheck source=lib/session.sh
. "$MACON_LIB/session.sh"
# shellcheck source=lib/snapshot.sh
. "$MACON_LIB/snapshot.sh"
# shellcheck source=lib/records.sh
. "$MACON_LIB/records.sh"
# shellcheck source=bin/macon
. "$REPO_DIR/bin/macon"

MACON_FAKE_NOW=1700000000
export MACON_FAKE_NOW

mkdir -p "$(sess_run_dir)"

# --- the busy ledger ---------------------------------------------------------
#
# One file per host session: which agent sessions are mid-turn right now.
# Unconditional -- it describes the host, not the night -- and self-cleaning:
# every reader sweeps entries whose pid is dead or recycled.

_dir=$(cli_busy_dir)
assert_contains "$_dir" "$MACON_STATE" "the ledger lives under MACON_STATE"

# A live process: the fake backend answers with the recorded command line.
fake_set proc_cmd_111 "claude --resume abc"
cli_busy_mark s-alpha 111
assert_ok "mark writes the entry" test -f "$_dir/s-alpha"
assert_contains "$(cat "$_dir/s-alpha")" "pid=111" "the entry records the pid"
assert_contains "$(cat "$_dir/s-alpha")" "cmd=claude --resume abc" \
    "the entry records the command line"

# A pid that is already gone marks nothing: an entry with no liveness anchor
# could never be swept by anything but a guess.
cli_busy_mark s-gone 222
assert_ok "a dead pid marks nothing" test ! -e "$_dir/s-gone"

assert_eq "1" "$(cli_busy_live_count)" "one live entry counts as one"

# Dead: the command line disappears -> swept, not merely ignored.
rm -f "$MACON_STATE/fake/proc_cmd_111"
assert_eq "0" "$(cli_busy_live_count)" "a dead pid counts as zero"
assert_ok "and the corpse was swept" test ! -e "$_dir/s-alpha"

# Recycled: same pid, different command line -> swept.
fake_set proc_cmd_111 "claude --resume abc"
cli_busy_mark s-alpha 111
fake_set proc_cmd_111 "vim notes.txt"
assert_eq "0" "$(cli_busy_live_count)" "a recycled pid counts as zero"
assert_ok "and its entry was swept" test ! -e "$_dir/s-alpha"

# clear removes exactly the named entry.
fake_set proc_cmd_111 "claude a"
fake_set proc_cmd_112 "claude b"
cli_busy_mark s-one 111
cli_busy_mark s-two 112
cli_busy_clear s-one
assert_ok "clear removes the named entry" test ! -e "$_dir/s-one"
assert_eq "1" "$(cli_busy_live_count)" "and leaves the other counted"
cli_busy_clear s-two

# --- reading the host event from stdin ---------------------------------------

_ev='{"session_id":"abc-123","hook_event_name":"Stop","background_tasks":[],"session_crons":[]}'
printf '%s\n' "$_ev" | { cli_host_event_read; printf '%s|%s\n' "$CLI_HOST_KEY" "$CLI_HOST_BG"; } > "$MACON_STATE/ev.out"
assert_eq "abc-123|0" "$(cat "$MACON_STATE/ev.out")" \
    "session_id and an empty background_tasks are read from stdin"

_ev='{"session_id":"abc-123","background_tasks":[{"id":"x","status":"running"}]}'
printf '%s\n' "$_ev" | { cli_host_event_read; printf '%s|%s\n' "$CLI_HOST_KEY" "$CLI_HOST_BG"; } > "$MACON_STATE/ev.out"
assert_eq "abc-123|1" "$(cat "$MACON_STATE/ev.out")" \
    "a running background task reads as occupied"

# A key that would not survive as a filename is treated as absent -- the id
# becomes a path component, so validation is not optional.
_ev='{"session_id":"../../etc/x","background_tasks":[]}'
printf '%s\n' "$_ev" | { cli_host_event_read; printf '%s|%s\n' "$CLI_HOST_KEY" "$CLI_HOST_BG"; } > "$MACON_STATE/ev.out"
assert_eq "|0" "$(cat "$MACON_STATE/ev.out")" "a hostile session_id yields no key"

# No payload at all: empty key, not-occupied, and -- critically -- no hang.
printf '' | { cli_host_event_read; printf '%s|%s\n' "$CLI_HOST_KEY" "$CLI_HOST_BG"; } > "$MACON_STATE/ev.out"
assert_eq "|0" "$(cat "$MACON_STATE/ev.out")" "an empty stdin yields nothing"

# --- macon busy ---------------------------------------------------------------

# A descriptor the CLI can read back, with the await_done flag set either way:
# the ledger is unconditional, but the withdraw half is not.
_desc_await() {
    _d=$(sess_desc_path)
    mkdir -p "$(dirname "$_d")"
    sess_set "$_d" session_id t-busy
    sess_set "$_d" completion none
    sess_set "$_d" policy restore
    sess_set "$_d" interval 300
    sess_set "$_d" soft_deadline "$(( $(macon_now) + 3600 ))"
    sess_set "$_d" hard_ceiling "$(( $(macon_now) + 7200 ))"
    sess_set "$_d" sentinel_path "$MACON_STATE/t-busy.done"
    sess_set "$_d" await_done "$1"
}

_busy_out=$MACON_STATE/busy.out
_auto_busy() {
    cli_cmd_busy --auto "$@" > "$_busy_out" 2>&1
}

# The hook form: marks the calling session and withdraws a pending done.
# Silent and exit 0 in every state -- it is a hook command.
fake_set proc_cmd_333 "claude --continue"
_ev='{"session_id":"s-hook","hook_event_name":"PreToolUse"}'
printf '%s\n' "$_ev" | _auto_busy --host-pid 333
assert_eq "0" "$?" "busy --auto exits 0"
assert_eq "" "$(cat "$_busy_out")" "and says nothing"
assert_ok "and marks the session" test -f "$(cli_busy_dir)/s-hook"

# No session_id on stdin: the pid is the key.
printf '{}\n' | _auto_busy --host-pid 333
assert_ok "the pid is the fallback key" test -f "$(cli_busy_dir)/333"

# No pid at all: nothing recorded, still silent, still 0.
rm -f "$(cli_busy_dir)"/*
printf '%s\n' "$_ev" | _auto_busy
assert_eq "0" "$?" "busy --auto without a pid exits 0"
assert_eq "0" "$(cli_busy_live_count)" "and records nothing"

# The withdraw half: with an armed session that asked, a pending done goes.
_desc_await 1
_bpend=$MACON_STATE/t-busy.pending
printf '%s\n' "$(( $(macon_now) + 600 ))" > "$_bpend"
printf '%s\n' "$_ev" | _auto_busy --host-pid 333
assert_ok "busy --auto withdraws a pending done" test ! -e "$_bpend"

# Without the flag, the pending stands: ambient signals need permission.
_desc_await 0
printf '%s\n' "$(( $(macon_now) + 600 ))" > "$_bpend"
printf '%s\n' "$_ev" | _auto_busy --host-pid 333
assert_ok "but not on a session that did not ask" test -f "$_bpend"
rm -f "$_bpend" "$(sess_desc_path)"

# Root: silent no-op, like every --auto form.
# shellcheck disable=SC2317,SC2329
cli_uid() { printf '0\n'; }
rm -f "$(cli_busy_dir)"/*
printf '%s\n' "$_ev" | _auto_busy --host-pid 333
assert_eq "0" "$?" "busy --auto exits 0 as root"
assert_eq "0" "$(cli_busy_live_count)" "and records nothing"
# shellcheck disable=SC2317,SC2329
cli_uid() { id -u; }

# An argument salad from a settings file must not turn a hook loud: under
# --auto every refusal is a silent exit 0.
printf '%s\n' "$_ev" | _auto_busy --host-pid
assert_eq "0" "$?" "busy --auto tolerates --host-pid with no value"
assert_eq "" "$(cat "$_busy_out")" "and says nothing about it"
printf '%s\n' "$_ev" | _auto_busy --nonsense
assert_eq "0" "$?" "busy --auto tolerates an unknown argument"
assert_eq "" "$(cat "$_busy_out")" "and says nothing about that either"

# --- macon busy --probe -------------------------------------------------------

rm -f "$(cli_busy_dir)"/*
assert_ok "probe exits 0 on an empty ledger" cli_cmd_busy --probe
fake_set proc_cmd_444 "claude x"
cli_busy_mark s-p 444
assert_fail "probe exits 1 with a live entry" cli_cmd_busy --probe
rm -f "$MACON_STATE/fake/proc_cmd_444"
assert_ok "probe exits 0 after sweeping a corpse" cli_cmd_busy --probe
assert_ok "and swept it" test ! -e "$(cli_busy_dir)/s-p"

# Bare `macon busy` is a usage error, not a silent success.
assert_fail "bare busy refuses" cli_cmd_busy

# --- done --auto against the ledger -------------------------------------------
#
# A Stop is where the two halves meet: it clears its own entry, and it proposes
# an end only if what is left is quiet. Proposing an end that is known to be
# premature is the defect the ledger exists to remove.

MACON_DONE_CMD="printf 'stub %s %s\n' \"\$MACON_DONE_AUTO\" \"\$MACON_DONE_SELF\" > \"\$MACON_STATE/spawned\""
_dsent=$MACON_STATE/t-busy.done
_dpend=$MACON_STATE/t-busy.pending
_done_out=$MACON_STATE/done.out
_auto_done() { cli_cmd_done --auto "$@" > "$_done_out" 2>&1; }

# Occupied: another session is mid-turn, so a Stop proposes nothing.
_desc_await 1
fake_set proc_cmd_555 "claude other"
cli_busy_mark s-other 555
rm -f "$_dsent" "$_dpend"
printf '{"session_id":"s-self","background_tasks":[]}\n' | _auto_done --grace 60
assert_eq "0" "$?" "done --auto exits 0 against an occupied ledger"
assert_eq "" "$(cat "$_done_out")" "and says nothing"
assert_ok "and proposes nothing" test ! -e "$_dpend"
assert_ok "and writes no sentinel" test ! -e "$_dsent"

# The Stop clears its own entry even when it cannot propose.
fake_set proc_cmd_666 "claude self"
cli_busy_mark s-self 666
printf '{"session_id":"s-self","background_tasks":[]}\n' | _auto_done --grace 60
assert_ok "a Stop clears its own ledger entry" test ! -e "$(cli_busy_dir)/s-self"

# Quiet: the proposal lands, marked as ambient.
cli_busy_clear s-other
rm -f "$_dpend"
printf '{"session_id":"s-self","background_tasks":[]}\n' | _auto_done --grace 60
assert_ok "done --auto proposes against a quiet ledger" test -f "$_dpend"
assert_contains "$(cat "$_dpend")" "auto=1" "and the pending is marked ambient"

# Background work still running: keep the entry, propose nothing.
rm -f "$_dpend" "$(cli_busy_dir)"/*
printf '{"session_id":"s-self","background_tasks":[{"id":"b","status":"running"}]}\n' \
    | _auto_done --grace 60 --host-pid 666
assert_ok "background work keeps the session marked" test -f "$(cli_busy_dir)/s-self"
assert_ok "and proposes nothing" test ! -e "$_dpend"
rm -f "$(cli_busy_dir)"/*

# An explicit done ignores the ledger entirely: a human outranks it.
fake_set proc_cmd_555 "claude other"
cli_busy_mark s-other 555
rm -f "$_dsent" "$_dpend"
assert_ok "an explicit done ignores an occupied ledger" cli_cmd_done --grace 60
assert_ok "and its pending lands" test -f "$_dpend"
assert_contains "$(cat "$_dpend")" "auto=0" "unmarked: the child must not veto it"

# The child is handed the provenance and macon's own path, which is how it
# asks the question again at maturity.
assert_contains "$(cat "$MACON_STATE/spawned")" "stub 0 " "the child is told this one is explicit"
rm -f "$_dsent" "$_dpend" "$(cli_busy_dir)"/* "$(sess_desc_path)"
unset MACON_DONE_CMD

# --- the child re-checks occupancy at maturity --------------------------------
#
# The proposal-time probe has a milliseconds-wide race: a PreToolUse can mark
# the ledger between the Stop's probe and its write. So the check runs at both
# ends -- and only for ambient proposals: an explicit done must not be vetoed
# by a ledger of agent sessions.

_desc_await 1

# A fake `macon` for the child to probe: quiet, or occupied by a flag file.
cat > "$MACON_STATE/fake-macon" <<'EOF'
#!/bin/sh
[ -e "${MACON_STATE}/fake-occupied" ] && exit 1
exit 0
EOF
chmod +x "$MACON_STATE/fake-macon"

# Not a copy of the production child: MACON_DONE_CHILD is the very string
# cli_cmd_done hands to `sh -c`, so a child that drifts from this cannot pass
# here. Run in the foreground with a grace of 0 -- the suite never sleeps.
_child_run() {
    sh -c "$MACON_DONE_CHILD" sh 0 "$_dpend" "$_dsent" "$1" "$2" "$3"
}

# Quiet: an ambient pending matures.
rm -f "$_dsent" "$_dpend" "$MACON_STATE/fake-occupied"
_t=$(( $(macon_now) + 60 ))
printf '%s\nauto=1\n' "$_t" > "$_dpend"
_child_run "$_t" 1 "$MACON_STATE/fake-macon"
assert_ok "quiet: the ambient pending matured" test -f "$_dsent"
assert_ok "and the pending is gone" test ! -e "$_dpend"

# Occupied: decline AND withdraw -- no corpse for status to mourn.
rm -f "$_dsent"
printf '%s\nauto=1\n' "$_t" > "$_dpend"
touch "$MACON_STATE/fake-occupied"
_child_run "$_t" 1 "$MACON_STATE/fake-macon"
assert_ok "occupied: no sentinel" test ! -e "$_dsent"
assert_ok "occupied: the pending was withdrawn" test ! -e "$_dpend"

# Unrunnable probe (macon since uninstalled): same as occupied -- absence of
# evidence of quiet never ends a night.
rm -f "$MACON_STATE/fake-occupied"
printf '%s\nauto=1\n' "$_t" > "$_dpend"
_child_run "$_t" 1 "$MACON_STATE/no-such-macon"
assert_ok "unrunnable probe: no sentinel" test ! -e "$_dsent"
assert_ok "unrunnable probe: the pending was withdrawn" test ! -e "$_dpend"

# Explicit (auto=0): the ledger cannot veto a human.
touch "$MACON_STATE/fake-occupied"
printf '%s\nauto=0\n' "$_t" > "$_dpend"
_child_run "$_t" 0 "$MACON_STATE/fake-macon"
assert_ok "an explicit pending matures against an occupied ledger" test -f "$_dsent"
assert_ok "and its pending is gone" test ! -e "$_dpend"

# The target check still guards both: a pending rewritten by a later done is
# left for that done's own child, probe or no probe.
rm -f "$_dsent" "$MACON_STATE/fake-occupied"
printf '%s\nauto=1\n' "$_t" > "$_dpend"
_child_run "$(( _t - 100 ))" 1 "$MACON_STATE/fake-macon"
assert_ok "a stale target renames nothing" test ! -e "$_dsent"
assert_ok "and leaves the pending file alone" test -f "$_dpend"
rm -f "$_dsent" "$_dpend" "$MACON_STATE/fake-occupied" "$(sess_desc_path)"

# --- status reports the ledger on an awaiting session -------------------------
#
# The row exists so that a night that is being held reads as held rather than
# as one that simply has not ended yet.

# The rows live in the armed-session branch, so a live helper has to be there
# for any of this to be reached. The fake's process table is scripted, so it
# is retired by hand afterwards.
STUB_PID=4242
printf '%s\n' "$STUB_PID" > "$(sess_pid_path)"
printf 'macon-helper start x\n' > "$MACON_STATE/fake/proc_$STUB_PID"

_desc_await 1
rm -f "$(cli_busy_dir)"/*
assert_contains "$(cli_cmd_status)" "awaiting:" "the awaiting row survives"
fake_set proc_cmd_777 "claude w"
cli_busy_mark s-w 777
assert_contains "$(cli_cmd_status)" "mid-turn" \
    "an occupied ledger is named on the awaiting row"
cli_busy_clear s-w
case "$(cli_cmd_status)" in
    *mid-turn*) _assert_fail "a quiet ledger adds nothing to the row" ;;
    *) printf '  ok: a quiet ledger adds nothing to the row\n' ;;
esac
rm -f "$MACON_STATE/fake/proc_$STUB_PID" "$(sess_desc_path)"

unset MACON_FAKE_NOW
teardown_state
printf 'test_busy: all assertions passed\n'
