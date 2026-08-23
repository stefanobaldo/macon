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

unset MACON_FAKE_NOW
teardown_state
printf 'test_busy: all assertions passed\n'
