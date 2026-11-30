#!/bin/sh
#
# gen_output.sh - regenerate test_output.txt for CSE 5402 Lab 3.
#
# Builds the program, then runs it over a representative set of inputs and
# captures everything into test_output.txt: the provided Hamlet script (with
# whinge mode's stderr captured on its own, to show it never reaches stdout),
# characters exiting and re-entering across fragments, a second play, a third
# play with its fuzzed and gaps versions, the
# fuzzed inputs with and without whinge mode, one failure per kind of error
# with its exit status, remote files read from a live lab3server through
# net: names (with lab3testclient asking for a file and then sending "quit"),
# the full regression suite, and a fuzzer run.  Each
# section is labeled with the command that produced it, and a non-zero exit
# status is recorded beneath the output it came from.
#
# Run this on a CEC Linux Lab machine (after "module add rust-2023") so the
# captured output reflects the 1.71.0 toolchain the solution is graded with.
#
# Usage: sh gen_output.sh      (from the lab3client package directory)

OUTPUT=test_output.txt

# emit <label> <command...> - run one command under a labeled banner.
emit() {
    label=$1
    shift

    printf '\n$ %s\n' "$label"
    printf -- '----------------------------------------------------------------\n'

    "$@" 2>&1
    status=$?

    if [ "$status" -ne 0 ]; then
        printf '(exit status %d)\n' "$status"
    fi

    return 0
}

# in_inputs <command...> - run a command from inside test_inputs/, where the
# hand-made scripts name their configuration and part files
in_inputs() {
    (cd test_inputs && "$@")
}

# stderr_only <command...> - show only what a command writes to standard error
stderr_only() {
    "$@" 2>&1 > /dev/null
}

cargo build -q || exit 1
(cd ../lab3server && cargo build -q) || exit 1
(cd ../lab3testclient && cargo build -q) || exit 1

SERVER_BIN=../../lab3server/target/debug/lab3server
TEST_CLIENT_BIN=../lab3testclient/target/debug/lab3testclient

# A free port for the server, so it never clashes with one already running
NET_PORT=$(python3 -I -c '
import socket
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    print(s.getsockname()[1])
')
NET_ADDR=127.0.0.1:$NET_PORT
NET=net:$NET_ADDR
SERVER_LOG=$(mktemp) || exit 1
trap 'rm -f "$SERVER_LOG"' EXIT

{
    printf '================================================================\n'
    printf 'CSE 5402 Fall 2026 Lab 3 - captured output from a test run\n'
    printf '================================================================\n'

    emit 'cargo run -q partial_hamlet_act_ii_script.txt' \
         cargo run -q partial_hamlet_act_ii_script.txt

    emit 'cargo run -q partial_hamlet_act_ii_script.txt whinge 2>&1 > /dev/null   (stderr only)' \
         stderr_only cargo run -q partial_hamlet_act_ii_script.txt whinge

    emit 'cd test_inputs && cargo run -q recurring_script.txt' \
         in_inputs cargo run -q recurring_script.txt

    emit 'cd test_inputs && cargo run -q macbeth_script.txt' \
         in_inputs cargo run -q macbeth_script.txt

    emit 'cd test_inputs && cargo run -q romeo_script.txt      (a third play, new for Lab 3)' \
         in_inputs cargo run -q romeo_script.txt

    emit 'cd test_inputs && cargo run -q romeo_fuzzed_script.txt whinge 2>&1 > /dev/null   (stderr only, stdout matches romeo_script.txt)' \
         in_inputs stderr_only cargo run -q romeo_fuzzed_script.txt whinge

    emit 'cd test_inputs && cargo run -q romeo_gaps_script.txt whinge 2>&1 > /dev/null   (stderr only)' \
         in_inputs stderr_only cargo run -q romeo_gaps_script.txt whinge

    emit 'cd test_inputs && cargo run -q fuzz_script.txt whinge' \
         in_inputs cargo run -q fuzz_script.txt whinge

    emit 'cd test_inputs && cargo run -q fuzz_script.txt        (same input, no whinge)' \
         in_inputs cargo run -q fuzz_script.txt

    emit 'cd test_inputs && cargo run -q bare_scene_script.txt whinge' \
         in_inputs cargo run -q bare_scene_script.txt whinge

    emit 'cd test_inputs && cargo run -q gaps_script.txt whinge' \
         in_inputs cargo run -q gaps_script.txt whinge

    emit 'cd test_inputs && cargo run -q numeric_script.txt whinge' \
         in_inputs cargo run -q numeric_script.txt whinge

    emit 'cargo run -q' \
         cargo run -q

    emit 'cargo run -q no_such_script.txt' \
         cargo run -q no_such_script.txt

    emit 'cd test_inputs && cargo run -q untitled_script.txt' \
         in_inputs cargo run -q untitled_script.txt

    emit 'cd test_inputs && cargo run -q missing_part_script.txt whinge' \
         in_inputs cargo run -q missing_part_script.txt whinge

    emit 'cd test_inputs && cargo run -q junk_config_script.txt whinge' \
         in_inputs cargo run -q junk_config_script.txt whinge

    # A server in test_inputs/, so it can send the hand-made files.  The
    # client runs there too, so the local files a remote script names are found.
    (cd test_inputs && exec "$SERVER_BIN" "$NET_ADDR") > "$SERVER_LOG" 2>&1 &
    server_pid=$!
    sleep 1

    emit "cd test_inputs && cargo run -q ${NET}:macbeth_script.txt      (remote script, local config and parts)" \
         in_inputs cargo run -q "${NET}:macbeth_script.txt"

    emit "cargo run -q net:127.0.0.1:notaport:x.txt whinge" \
         cargo run -q net:127.0.0.1:notaport:x.txt whinge

    emit "cargo run -q ${NET} whinge" \
         cargo run -q "${NET}" whinge

    emit "cargo run -q ${NET}:no_such_script.txt      (the server sends nothing back)" \
         cargo run -q "${NET}:no_such_script.txt"

    emit "../lab3testclient/target/debug/lab3testclient ${NET_ADDR} macbeth_ii_1_config.txt" \
         "$TEST_CLIENT_BIN" "$NET_ADDR" macbeth_ii_1_config.txt

    emit "../lab3testclient/target/debug/lab3testclient ${NET_ADDR} quit" \
         "$TEST_CLIENT_BIN" "$NET_ADDR" quit

    wait "$server_pid"
    server_status=$?
    printf '\n$ lab3server %s      (its stdout and stderr from the runs above)\n' "$NET_ADDR"
    printf -- '----------------------------------------------------------------\n'
    cat "$SERVER_LOG"
    if [ "$server_status" -ne 0 ]; then
        printf '(exit status %d)\n' "$server_status"
    fi

    emit 'sh run_tests.sh' \
         sh run_tests.sh

    emit 'python3 fuzz_test.py target/debug/lab3client 2000' \
         python3 fuzz_test.py target/debug/lab3client 2000
} > "$OUTPUT"

printf 'wrote %s (%d lines)\n' "$OUTPUT" "$(wc -l < "$OUTPUT")"
