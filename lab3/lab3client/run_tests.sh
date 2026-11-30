#!/bin/sh
#
# run_tests.sh - regression tests for CSE 5402 Lab 3.
#
# Builds the program (failing if the build prints any warning), runs the unit
# tests, then runs the program over the provided Hamlet script and the hand-made
# inputs in test_inputs/.  Each case checks the exit status, the "Error: N" line
# the return wrapper prints, and what appears on standard output and standard
# error separately, so whinge output must reach stderr and never stdout.  Some
# cases also compare standard output against an expected output file.  The
# last group runs the program with stdout or stderr sent to a closed pipe, so
# every write to that stream fails and must give error code 3.  The concurrency
# group checks the threaded prepare steps: every failing thread reports its own
# ERROR line, repeated runs give the same output, no stderr line is ever split
# by another thread, and several copies of the program can run at once.  Prints
# PASS or FAIL for each case and exits non-zero if any case failed.
#
# The network group builds lab3server and lab3testclient from the sibling
# packages, starts a server on a free port in a folder of copies of the test
# files, and reads files through net:IP:PORT:file_name names.  Remote and mixed
# runs must give exactly the same output as the local runs.  Bad net: names,
# missing remote files, and an unreachable server are each checked for their
# exit status and their messages.  The test client's "quit" then stops the
# server.  This group needs python3, which also writes the remote copies.
#
# Usage: sh run_tests.sh      (from the lab3client package directory)

ROOT=$(pwd)
BIN=$ROOT/target/debug/lab3client
SAMPLE=$ROOT/hamlet_act_ii_scene_1.txt
PASSES=0
FAILURES=0

# directory the program runs in, since scripts name files relative to it
DIR=$ROOT

TMP=$(mktemp -d) || exit 1
SERVER_PID=""
trap 'if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2> /dev/null; fi; rm -rf "$TMP"' EXIT
CR=$(printf '\r')

# record <description> <failure reason, or empty for a pass>
record() {
    if [ -z "$2" ]; then
        PASSES=$((PASSES + 1))
        printf 'PASS  %s\n' "$1"
    else
        FAILURES=$((FAILURES + 1))
        printf 'FAIL  %s (%s)\n' "$1" "$2"
    fi
}

# run <arguments...> - run the program in $DIR, capturing stdout, stderr and status
run() {
    (cd "$DIR" && "$BIN" "$@") > "$TMP/out" 2> "$TMP/err"
    STATUS=$?
}

# matches <file> <pattern> - succeeds if the pattern is satisfied by the file:
# "-" always matches, "!pattern" requires the pattern to be absent, and any
# other pattern must appear on at least one line
matches() {
    case $2 in
        -) return 0 ;;
        !*) ! grep -q -- "${2#!}" "$1" ;;
        *) grep -q -- "$2" "$1" ;;
    esac
}

# check <description> <expected status> <stdout pattern> <stderr pattern> <arguments...>
#
# A non-zero status must be reported by the return wrapper as "Error: N" on
# stderr, and a zero status must not report any error.
check() {
    description=$1
    expected_status=$2
    out_pattern=$3
    err_pattern=$4
    shift 4

    run "$@"
    reason=""

    if [ "$STATUS" -ne "$expected_status" ]; then
        reason="expected exit status $expected_status but saw $STATUS"
    elif [ "$STATUS" -ne 0 ] && ! grep -q "^Error: $STATUS\$" "$TMP/err"; then
        reason="expected \"Error: $STATUS\" on stderr"
    elif [ "$STATUS" -eq 0 ] && grep -q "^Error: " "$TMP/err"; then
        reason="reported an error but was expected to succeed"
    elif ! matches "$TMP/out" "$out_pattern"; then
        reason="stdout did not satisfy \"$out_pattern\""
    elif ! matches "$TMP/err" "$err_pattern"; then
        reason="stderr did not satisfy \"$err_pattern\""
    fi

    record "$description" "$reason"
}

# check_output <description> <expected output file> <arguments...> - the run
# must succeed and its stdout must match the expected file (a path relative to
# the package directory) exactly
check_output() {
    description=$1
    expected=$2
    shift 2

    run "$@"
    reason=""

    if [ "$STATUS" -ne 0 ]; then
        reason="expected exit status 0 but saw $STATUS"
    elif ! diff "$ROOT/$expected" "$TMP/out" > "$TMP/diff"; then
        reason="stdout differs from $expected: $(head -4 "$TMP/diff" | tr '\n' ' ')"
    fi

    record "$description" "$reason"
}

# Number of times each repeated concurrency case runs.  Thread timing changes
# from run to run, so a bug that only shows up sometimes needs many tries.
REPEAT_RUNS=30

# Number of copies of the program the parallel case starts at the same time
PARALLEL_COPIES=8

# check_all_errors <description> <expected status> <script> <stderr pattern...>
#
# Run the script once.  The status must match, stdout must stay empty, and
# every stderr pattern must appear.  Used when several threads fail at once,
# so each one must still report its own error.
check_all_errors() {
    description=$1
    expected_status=$2
    script=$3
    shift 3

    run "$script"
    reason=""

    if [ "$STATUS" -ne "$expected_status" ]; then
        reason="expected exit status $expected_status but saw $STATUS"
    elif ! matches "$TMP/out" "!."; then
        reason="expected nothing on stdout"
    else
        for pattern in "$@"; do
            if ! matches "$TMP/err" "$pattern"; then
                reason="stderr did not satisfy \"$pattern\""
                break
            fi
        done
    fi

    record "$description" "$reason"
}

# whole_lines <file> - succeeds if every line of the file is one complete
# message.  A line must be an ERROR, WARNING or Error line, or a complete
# PANIC line from the program's panic hook.  If two threads write at the
# same time and their text gets mixed, some line breaks this rule.
whole_lines() {
    ! grep -v -E \
        -e "^(ERROR|WARNING): [^:]" \
        -e "^Error: [0-9]+\$" \
        -e "^PANIC: [^:]+(: .+)?\$" \
        "$1" > /dev/null
}

# message_lines <file> - print the ERROR and WARNING lines of the file in
# sorted order.  Threads may print them in any order, so runs are compared
# as sorted sets of lines.
message_lines() {
    grep -E "^(ERROR|WARNING): " "$1" | sort
}

# check_repeated <description> <expected status> <arguments...>
#
# Run the program REPEAT_RUNS times.  Every run must give the same status, the
# exact same stdout, and the same set of ERROR and WARNING lines as the first
# run, and every stderr line must be whole.
check_repeated() {
    description=$1
    expected_status=$2
    shift 2

    run "$@"
    cp "$TMP/out" "$TMP/first_out"
    message_lines "$TMP/err" > "$TMP/first_err"
    reason=""
    run_number=1

    while [ "$run_number" -le "$REPEAT_RUNS" ]; do
        if [ "$run_number" -gt 1 ]; then
            run "$@"
        fi

        message_lines "$TMP/err" > "$TMP/this_err"

        if [ "$STATUS" -ne "$expected_status" ]; then
            reason="run $run_number: expected exit status $expected_status but saw $STATUS"
        elif ! cmp -s "$TMP/first_out" "$TMP/out"; then
            reason="run $run_number: stdout differs from the first run"
        elif ! cmp -s "$TMP/first_err" "$TMP/this_err"; then
            reason="run $run_number: ERROR and WARNING lines differ from the first run"
        elif ! whole_lines "$TMP/err"; then
            reason="run $run_number: a stderr line was split by another thread: $(grep -v -E "^(ERROR|WARNING|Error|PANIC)" "$TMP/err" | head -1)"
        fi

        if [ -n "$reason" ]; then
            break
        fi

        run_number=$((run_number + 1))
    done

    record "$description" "$reason"
}

# prepare_before_recite <file> - succeeds if every WARNING from preparing
# comes before every WARNING from reciting.  All prepare threads are joined
# before recite starts, so recite warnings (missing or duplicated lines) can
# never come first.
prepare_before_recite() {
    awk '
        /^WARNING: Lines? [0-9].* (is|are) (missing|duplicated)$/ {
            if (first_recite == 0) first_recite = NR
            next
        }
        /^WARNING: / { last_prepare = NR }
        END { exit (first_recite != 0 && last_prepare > first_recite) }
    ' "$1"
}

# check_parallel <description> <expected output file> <arguments...>
#
# Start PARALLEL_COPIES copies of the program at the same time in $DIR.  Each
# copy must succeed, and its stdout must match the expected file exactly.
check_parallel() {
    description=$1
    expected=$2
    shift 2

    copy=1
    while [ "$copy" -le "$PARALLEL_COPIES" ]; do
        (cd "$DIR" && "$BIN" "$@" > "$TMP/parallel_out_$copy" 2> /dev/null
         echo $? > "$TMP/parallel_status_$copy") &
        copy=$((copy + 1))
    done
    wait

    reason=""
    copy=1
    while [ "$copy" -le "$PARALLEL_COPIES" ]; do
        copy_status=$(cat "$TMP/parallel_status_$copy")

        if [ "$copy_status" -ne 0 ]; then
            reason="copy $copy: expected exit status 0 but saw $copy_status"
        elif ! cmp -s "$ROOT/$expected" "$TMP/parallel_out_$copy"; then
            reason="copy $copy: stdout differs from $expected"
        fi

        if [ -n "$reason" ]; then
            break
        fi

        copy=$((copy + 1))
    done

    record "$description" "$reason"
}

# run_closed <stream> <arguments...> - run the program in $DIR with <stream>
# (stdout or stderr) sent to a pipe whose read end is already closed, so every
# write to it fails.  The other stream is captured as usual.  Python makes the
# pipe because the shell cannot do it reliably.  "| true" is a race, since the
# pipe can hold the output before true exits.  ">&-" closes the stream, and Rust
# quietly treats writes to a closed stdout or stderr as successes.
run_closed() {
    stream=$1
    shift

    (cd "$DIR" && python3 -c '
import os, subprocess, sys
stream, argv = sys.argv[1], sys.argv[2:]
read_end, write_end = os.pipe()
os.close(read_end)
if stream == "stdout":
    status = subprocess.call(argv, stdout=write_end)
else:
    status = subprocess.call(argv, stderr=write_end)
sys.exit(status)
' "$stream" "$BIN" "$@") > "$TMP/out" 2> "$TMP/err"
    STATUS=$?
}

# check_closed <description> <closed stream> <expected status> <open stream pattern> <arguments...>
#
# Like check, but with one stream closed.  When stdout is closed, a non-zero
# status must still be reported as "Error: N" on stderr.  When stderr is closed,
# the pattern is checked against stdout instead.
check_closed() {
    description=$1
    stream=$2
    expected_status=$3
    open_pattern=$4
    shift 4

    run_closed "$stream" "$@"
    reason=""

    if [ "$stream" = stdout ]; then
        open_file=$TMP/err
    else
        open_file=$TMP/out
    fi

    if [ "$STATUS" -ne "$expected_status" ]; then
        reason="expected exit status $expected_status but saw $STATUS"
    elif [ "$stream" = stdout ] && [ "$STATUS" -ne 0 ] && ! grep -q "^Error: $STATUS\$" "$TMP/err"; then
        reason="expected \"Error: $STATUS\" on stderr"
    elif ! matches "$open_file" "$open_pattern"; then
        reason="open stream did not satisfy \"$open_pattern\""
    fi

    record "$description" "$reason"
}

# Build and unit tests: the spec requires a build with no warnings.
cargo build 2> "$TMP/build"
build_status=$?
cat "$TMP/build"

if [ "$build_status" -ne 0 ]; then
    exit 1
fi

if grep -q "^warning" "$TMP/build"; then
    record "build has no warnings" "cargo build printed a warning"
else
    record "build has no warnings" ""
fi

if cargo test -q > "$TMP/unit" 2>&1; then
    record "unit tests pass" ""
else
    cat "$TMP/unit"
    record "unit tests pass" "cargo test failed"
fi

printf '\n'

# Command line handling: a badly formed command line is error code 1.
check "no arguments prints usage"            1 "^usage: .* <script_file_name> \[whinge\]$" -
check "too many arguments prints usage"      1 "^usage: " - partial_hamlet_act_ii_script.txt whinge extra
check "unrecognized optional argument"       1 "^usage: " - partial_hamlet_act_ii_script.txt complain

# The provided Hamlet script.  Its expected output covers Scene I only and puts
# a trailing space after each speaker name, so compare that many lines of our
# output against it while ignoring differences in whitespace.
run partial_hamlet_act_ii_script.txt
head -n "$(wc -l < "$SAMPLE")" "$TMP/out" > "$TMP/scene1"

if [ "$STATUS" -ne 0 ]; then
    record "Hamlet Scene I matches hamlet_act_ii_scene_1.txt" "exit status $STATUS"
elif ! diff -b "$SAMPLE" "$TMP/scene1" > "$TMP/diff"; then
    record "Hamlet Scene I matches hamlet_act_ii_scene_1.txt" "$(head -4 "$TMP/diff" | tr '\n' ' ')"
else
    record "Hamlet Scene I matches hamlet_act_ii_scene_1.txt" ""
fi

check_output "full Hamlet script matches expected output" test_inputs/expected_hamlet.txt partial_hamlet_act_ii_script.txt
check "Hamlet whinges about line 0 on stderr"  0 "!WARNING" "^WARNING: Line 0 is missing$" partial_hamlet_act_ii_script.txt whinge
check "Hamlet is silent on stderr by default"  0 "^\[Exit King\.\]$" "!." partial_hamlet_act_ii_script.txt

# Hand-made inputs, run from inside test_inputs/.
DIR=$ROOT/test_inputs

# Entrances and exits across fragments and scenes.
check_output "characters exit, re-enter, and titles start scenes" test_inputs/expected_recurring.txt recurring_script.txt
check_output "same cast twice in a row stays on stage" test_inputs/expected_repeat.txt repeat_script.txt

# Tied line numbers: across players the earlier sorted player speaks first
# (config order among players tied on their first line), and within one player
# lines that share a number keep their part file order rather than sorting by text.
check_output "tied line numbers keep config and file order" test_inputs/expected_ties.txt tie_script.txt
check "tied line numbers whinge as duplicates"   0 "!WARNING" "^WARNING: Line 7 is duplicated$" tie_script.txt whinge

# Well formed input from a second play.
check "Macbeth: lines out of order are sorted"  0 "^A friend\.$"         "!." macbeth_script.txt
check "Macbeth: silent character enters"        0 "^\[Enter Servant\.\]$" -   macbeth_script.txt
check "Macbeth: silent character never speaks"  0 "!^Servant\.$"         -   macbeth_script.txt

# A third play, Romeo and Juliet Act II Scenes II and III: three fragments over
# two scenes.  Romeo stays on stage through all three, Juliet enters and exits,
# and Laurence enters in the new scene.  Line numbers start at 0, so even with
# whinge the clean version prints no warnings.
check_output "Romeo and Juliet: three fragments over two scenes" test_inputs/expected_romeo.txt romeo_script.txt
check "Romeo and Juliet: clean files are quiet with whinge" 0 - "!." romeo_script.txt whinge

# The same play, fuzzed: every part file is shuffled, and the files hold extra
# tokens, junk lines, bad line numbers, extra whitespace and tabs, blank lines,
# a bare [scene] line, and CRLF endings in one file.  The recited play must be
# exactly the clean one, with or without whinge.
check_output "fuzzed Romeo and Juliet recites the clean play"       test_inputs/expected_romeo.txt romeo_fuzzed_script.txt
check_output "fuzzed Romeo and Juliet with whinge, same stdout"     test_inputs/expected_romeo.txt romeo_fuzzed_script.txt whinge
check "fuzzed Romeo and Juliet is quiet without whinge"             0 - "!." romeo_fuzzed_script.txt

# Number of WARNING lines the fuzzed play must give: 3 bad configuration lines,
# 1 script line with extra tokens, 1 bare [scene] line, and 14 bad part lines
ROMEO_FUZZED_WARNINGS=19

run romeo_fuzzed_script.txt whinge
romeo_warnings=$(grep -c "^WARNING: " "$TMP/err")
if [ "$romeo_warnings" -ne "$ROMEO_FUZZED_WARNINGS" ]; then
    record "fuzzed Romeo and Juliet whinges once per bad line" "expected $ROMEO_FUZZED_WARNINGS WARNING lines but saw $romeo_warnings"
elif ! whole_lines "$TMP/err"; then
    record "fuzzed Romeo and Juliet whinges once per bad line" "a stderr line is not a whole message"
else
    record "fuzzed Romeo and Juliet whinges once per bad line" ""
fi
check "fuzzed Romeo and Juliet: negative line number" 0 - "^WARNING: Skipping Romeo's line because its first token \"-4\" does not represent a valid usize value$" romeo_fuzzed_script.txt whinge
check "fuzzed Romeo and Juliet: extra tokens kept"    0 - "^WARNING: Configuration line \"Romeo romeo_fuzzed_Romeo_romeo_ii_2b.txt extra tokens here\" has 5 tokens, expected 2$" romeo_fuzzed_script.txt whinge
check_repeated "repeated fuzzed Romeo and Juliet runs give the same output" 0 romeo_fuzzed_script.txt whinge

# The same play with lines removed from three shuffled part files.  The recited
# play is the clean one minus exactly those lines, and whinge reports each gap.
check_output "Romeo and Juliet with lines removed" test_inputs/expected_romeo_gaps.txt romeo_gaps_script.txt
check "removed lines whinge as one range"        0 - "^WARNING: Lines 6 to 8 are missing$" romeo_gaps_script.txt whinge
check "a removed single line whinges"            0 - "^WARNING: Line 13 is missing$"       romeo_gaps_script.txt whinge
check "a removed line in the second scene whinges" 0 - "^WARNING: Line 2 is missing$"      romeo_gaps_script.txt whinge

# Formatting tolerance.
check "blank lines, tabs and extra spaces"      0 "^Spaced Out Title$"   "!." whitespace_script.txt
check "CRLF script and configuration"           0 "^Sentinel\.$"         "!." crlf_script.txt
check "carriage returns are trimmed"            0 "!$CR"                 -    crlf_script.txt
check "numeric edge cases are recited"          0 "^The largest usize value" "!." numeric_script.txt
check "numeric edge cases whinge"               0 "!WARNING" "^WARNING: Lines 13 to 18446744073709551614 are missing$" numeric_script.txt whinge

# Recoverable problems: skipped (with a complaint under whinge), still recited.
check "bare [scene] line is skipped"            0 "^A Titled Scene$"     "!." bare_scene_script.txt
check "bare [scene] line whinges"               0 "!WARNING" "no scene title" bare_scene_script.txt whinge
check "extra tokens after a config file"        0 "^Extra Tokens$"       "!." extra_tokens_script.txt
check "extra tokens whinge"                     0 "!WARNING" "^WARNING: Ignoring extra tokens" extra_tokens_script.txt whinge
check "second [scene] title replaces the first" 0 "^Surviving Title$"    -    double_title_script.txt
check "replaced [scene] title is never printed" 0 "!Overridden Title"    -    double_title_script.txt
check "fuzzed configuration still recites"      0 "^Messenger\.$"        "!." fuzz_script.txt
check "fuzzed configuration whinges"            0 "!WARNING" "^WARNING: Configuration line \"Lonely\"" fuzz_script.txt whinge
check "character listed twice still recites"   0 "^\[Enter Fleance\.\]$" "!." dup_character_script.txt
check "character listed twice whinges"         0 "!WARNING" "^WARNING: Character Banquo in configuration line .* is already listed" dup_character_script.txt whinge
check "duplicate line whinges"                  0 "!WARNING" "^WARNING: Line 1 is duplicated$" gaps_script.txt whinge
check "missing lines whinge as a range"         0 "!WARNING" "^WARNING: Lines 2 to 4 are missing$" gaps_script.txt whinge
check "starting at line 0 is not a gap"         0 -          "!Line 0" gaps_script.txt whinge

# Unrecoverable problems: script generation failure is error code 2, and
# nothing is recited (stdout stays empty).
check "missing script file"                     2 "!." "^ERROR: Failed to read script file"   no_such_script.txt
check "empty script file"                       2 "!." "^ERROR: Script file .* is empty"     empty_script.txt
check "script of blank lines"                   2 "!." "^ERROR: Script file .* is empty"     blank_script.txt
check "script with no configuration files"     2 "!." "does not name any configuration"     titles_only_script.txt
check "configuration before any [scene] title"  2 "!." "must give a \[scene\] title"         untitled_script.txt
check "missing configuration file"              2 "!." "^ERROR: Failed to read configuration file" missing_config_script.txt
check "[Scene] is not the [scene] directive"    2 "!." "^ERROR: Failed to read configuration file \[Scene\]" wrong_case_script.txt
check "empty configuration file"                2 "!." "^ERROR: Configuration file .* cannot be empty" empty_config_script.txt
check "configuration of only malformed lines"  2 "!." "^ERROR: Configuration file junk_config.txt must have at least one valid line" junk_config_script.txt
check "malformed-only configuration whinges"   2 "!." "^WARNING: Configuration line \"Alone\" has 1 tokens" junk_config_script.txt whinge
check "malformed-only configuration is quiet"  2 "!." "!WARNING" junk_config_script.txt
check "missing part file"                       2 "!." "^ERROR: Failed to read part file no_such_part.txt" missing_part_script.txt
check "part file is a directory"                2 "!." "^ERROR: Failed to read part file a_directory" dir_part_script.txt
check "part file is not UTF-8"                  2 "!." "^ERROR: Failed to read part file binary.txt" binary_part_script.txt

# Concurrency: each configuration file and each part file is prepared on its
# own thread.  Every thread starts before any is joined, so when several files
# are bad, each one prints its own ERROR line, not just the first.
check_all_errors "every bad part file reports an ERROR" 2 many_bad_parts_script.txt \
    "^ERROR: Failed to read part file no_such_part.txt for character Nobody$" \
    "^ERROR: Failed to read part file a_directory for character Directory$" \
    "^ERROR: Failed to read part file binary.txt for character Binary$"
check_all_errors "every bad configuration file reports an ERROR" 2 many_bad_configs_script.txt \
    "^ERROR: Failed to read configuration file no_such_config_a.txt$" \
    "^ERROR: Failed to read configuration file no_such_config_b.txt$"
check_all_errors "bad configuration and bad part file both report" 2 mixed_failures_script.txt \
    "^ERROR: Failed to read configuration file no_such_config_c.txt$" \
    "^ERROR: Failed to read part file no_such_part.txt for character Nobody$"

# Repeated runs: thread timing changes, but the output must not.
check_repeated "repeated whinge runs give the same output" 0 concurrent_whinge_script.txt whinge
check_repeated "repeated quiet runs give the same output"  0 concurrent_whinge_script.txt
check_repeated "repeated bad part file runs give the same errors" 2 many_bad_parts_script.txt
check_repeated "repeated mixed failure runs give the same errors" 2 mixed_failures_script.txt

run concurrent_whinge_script.txt whinge
if prepare_before_recite "$TMP/err"; then
    record "prepare warnings all come before recite warnings" ""
else
    record "prepare warnings all come before recite warnings" "a recite warning came before a prepare warning"
fi

# Several copies of the program at once, as separate processes.
check_parallel "parallel copies: recurring script" test_inputs/expected_recurring.txt recurring_script.txt
DIR=$ROOT
check_parallel "parallel copies: Hamlet script" test_inputs/expected_hamlet.txt partial_hamlet_act_ii_script.txt
DIR=$ROOT/test_inputs

# Output that cannot be written: a failed write to stdout or stderr is error
# code 3.  A run that never writes to the closed stream is not affected.
DIR=$ROOT
check_closed "closed stdout: recite fails"                stdout 3 "!WARNING" partial_hamlet_act_ii_script.txt
check_closed "closed stdout: usage message fails"         stdout 3 "!usage"
check_closed "closed stderr: quiet run still recites"     stderr 0 "^\[Exit King\.\]$" partial_hamlet_act_ii_script.txt
check_closed "closed stderr: whinge fails"                stderr 3 -          partial_hamlet_act_ii_script.txt whinge

DIR=$ROOT/test_inputs
check_closed "closed stdout: error 2 run never writes stdout" stdout 2 "^ERROR: Failed to read script file" no_such_script.txt
check_closed "closed stdout: whinge while preparing reaches stderr" stdout 3 "^WARNING: Ignoring extra tokens" extra_tokens_script.txt whinge
check_closed "closed stderr: failed ERROR message wins over 2" stderr 3 "!." no_such_script.txt
check_closed "closed stderr: whinge while preparing stops before recite" stderr 3 "!." extra_tokens_script.txt whinge
check_closed "closed stderr: whinge while reciting stops recite" stderr 3 - gaps_script.txt whinge

printf '\n'

# Network files (steps 13 and 14).  Every case below reads some or all of its
# files from a live lab3server through net:IP:PORT:file_name names.
SERVER_BIN=$ROOT/../lab3server/target/debug/lab3server
TEST_CLIENT_BIN=$ROOT/../lab3testclient/target/debug/lab3testclient

# Number of 0.1 second checks while waiting for the server to start or exit
WAIT_CHECKS=50

# Number of copies of the program that read remote files at the same time
NET_PARALLEL_COPIES=8

# free_port - print a port that nothing is listening on right now
free_port() {
    python3 -I -c '
import socket
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    print(s.getsockname()[1])
'
}

# check_same <description> <expected stdout file> <expected stderr file, or "-"> <arguments...>
#
# Run the program in $DIR.  It must succeed, and its stdout must match the
# expected file exactly.  If a stderr file is given, the ERROR and WARNING
# lines must match it as a sorted set, since threads print them in any order.
check_same() {
    description=$1
    expected_out=$2
    expected_err=$3
    shift 3

    run "$@"
    reason=""

    if [ "$STATUS" -ne 0 ]; then
        reason="expected exit status 0 but saw $STATUS: $(head -1 "$TMP/err")"
    elif ! cmp -s "$expected_out" "$TMP/out"; then
        reason="stdout differs from the local run"
    elif [ "$expected_err" != - ]; then
        message_lines "$TMP/err" > "$TMP/net_err"
        if ! cmp -s "$expected_err" "$TMP/net_err"; then
            reason="ERROR and WARNING lines differ from the local run"
        fi
    fi

    record "$description" "$reason"
}

# The server's folder holds copies of every test file.  The remote_ copies
# below name their files with net: names, so a whole play can come from the
# server.  A copy named with a colon checks that a file name may contain one.
NET_FILES=$TMP/net_files
mkdir -p "$NET_FILES"
cp "$ROOT"/*.txt "$NET_FILES"/
find "$ROOT/test_inputs" -maxdepth 1 -type f -exec cp {} "$NET_FILES"/ \;
cp "$ROOT/partial_hamlet_act_ii_script.txt" "$NET_FILES/colon:script.txt"

(cd "$ROOT/../lab3server" && cargo build -q) && (cd "$ROOT/../lab3testclient" && cargo build -q)
net_build_status=$?

NET_PORT=$(free_port)
NET_ADDR=127.0.0.1:$NET_PORT
NET=net:$NET_ADDR

if [ "$net_build_status" -ne 0 ]; then
    record "network group: build lab3server and lab3testclient" "cargo build failed"
else
    (cd "$NET_FILES" && exec "$SERVER_BIN" "$NET_ADDR") > "$TMP/server_out" 2> "$TMP/server_err" &
    SERVER_PID=$!

    checks=0
    while ! grep -q "running on $NET_ADDR\$" "$TMP/server_out" 2> /dev/null; do
        checks=$((checks + 1))
        if [ "$checks" -gt "$WAIT_CHECKS" ]; then
            break
        fi
        sleep 0.1
    done

    if grep -q "running on $NET_ADDR\$" "$TMP/server_out"; then
        record "network group: server started on $NET_ADDR" ""
    else
        record "network group: server started on $NET_ADDR" "no startup line: $(head -1 "$TMP/server_err")"
    fi

    # Write the remote copies.  In a remote_ script, every configuration file
    # name becomes a net: name.  In a remote_ configuration file, every part
    # file name does too.
    python3 -I - "$NET_FILES" "$NET" << 'EOF'
import os, sys
folder, net = sys.argv[1], sys.argv[2]

def lines(name):
    with open(os.path.join(folder, name)) as f:
        return f.read().splitlines()

def write(name, new_lines):
    with open(os.path.join(folder, name), "w") as f:
        f.write("\n".join(new_lines) + "\n")

for script in ["partial_hamlet_act_ii_script.txt", "macbeth_script.txt", "romeo_script.txt"]:
    new_lines = []
    for line in lines(script):
        if line.strip() and not line.startswith("[scene]"):
            config = line.strip()
            parts = []
            for part_line in lines(config):
                tokens = part_line.split()
                if len(tokens) == 2:
                    part_line = "%s %s:%s" % (tokens[0], net, tokens[1])
                parts.append(part_line)
            write("remote_" + config, parts)
            line = "%s:remote_%s" % (net, config)
        new_lines.append(line)
    write("remote_" + script, new_lines)
EOF

    # A local script whose first configuration file is remote.  That file
    # names local part files, which the client then reads from its own folder.
    sed "s|^hamlet_ii_1a_config.txt\$|${NET}:hamlet_ii_1a_config.txt|" \
        "$ROOT/partial_hamlet_act_ii_script.txt" > "$TMP/mixed_script.txt"
    printf 'Polonius %s:no_such_remote_part.txt\n' "$NET" > "$NET_FILES/missing_remote_part_config.txt"
    printf '[scene] Remote part file test\n%s:missing_remote_part_config.txt\n' "$NET" \
        > "$TMP/missing_remote_part_script.txt"
    printf '[scene] Remote configuration file test\n%s:no_such_remote_config.txt\n' "$NET" \
        > "$TMP/missing_remote_config_script.txt"

    # The local runs that the remote runs must match.
    DIR=$ROOT
    run partial_hamlet_act_ii_script.txt
    cp "$TMP/out" "$TMP/local_hamlet_out"
    run partial_hamlet_act_ii_script.txt whinge
    message_lines "$TMP/err" > "$TMP/local_hamlet_err"
    DIR=$ROOT/test_inputs
    run macbeth_script.txt
    cp "$TMP/out" "$TMP/local_macbeth_out"

    # Well formed remote input: the output must match the local run exactly.
    DIR=$ROOT
    check_same "net: script, configs and parts all remote"   "$TMP/local_hamlet_out" -  "${NET}:remote_partial_hamlet_act_ii_script.txt"
    check_same "net: all remote with whinge, same warnings"  "$TMP/local_hamlet_out" "$TMP/local_hamlet_err" "${NET}:remote_partial_hamlet_act_ii_script.txt" whinge
    check_same "net: remote script, local configs and parts" "$TMP/local_hamlet_out" -  "${NET}:partial_hamlet_act_ii_script.txt"
    check_same "net: local script, one remote config"        "$TMP/local_hamlet_out" -  "$TMP/mixed_script.txt"
    check_same "net: file name containing a colon"           "$TMP/local_hamlet_out" -  "${NET}:colon:script.txt"
    DIR=$ROOT/test_inputs
    check_same "net: second play, all remote"                "$TMP/local_macbeth_out" - "${NET}:remote_macbeth_script.txt"
    check_same "net: Romeo and Juliet, all remote"           "$ROOT/test_inputs/expected_romeo.txt" - "${NET}:remote_romeo_script.txt"
    check_same "net: fuzzed Romeo and Juliet script is remote" "$ROOT/test_inputs/expected_romeo.txt" - "${NET}:romeo_fuzzed_script.txt"
    DIR=$ROOT

    # Several copies of the program read the whole play from one server at once.
    copy=1
    while [ "$copy" -le "$NET_PARALLEL_COPIES" ]; do
        ("$BIN" "${NET}:remote_partial_hamlet_act_ii_script.txt" > "$TMP/net_parallel_out_$copy" 2> /dev/null
         echo $? > "$TMP/net_parallel_status_$copy") &
        copy=$((copy + 1))
    done
    copy=1
    while [ "$copy" -le "$NET_PARALLEL_COPIES" ]; do
        while [ ! -s "$TMP/net_parallel_status_$copy" ]; do
            sleep 0.1
        done
        copy=$((copy + 1))
    done

    reason=""
    copy=1
    while [ "$copy" -le "$NET_PARALLEL_COPIES" ]; do
        if [ "$(cat "$TMP/net_parallel_status_$copy")" -ne 0 ]; then
            reason="copy $copy: exit status $(cat "$TMP/net_parallel_status_$copy")"
        elif ! cmp -s "$TMP/local_hamlet_out" "$TMP/net_parallel_out_$copy"; then
            reason="copy $copy: stdout differs from the local run"
        fi
        if [ -n "$reason" ]; then
            break
        fi
        copy=$((copy + 1))
    done
    record "net: $NET_PARALLEL_COPIES copies read the whole play at once" "$reason"

    # Badly formed net: names.  With whinge, each prints a WARNING saying why,
    # then the usual ERROR line, and gives error code 2.
    REFUSED_PORT=$(free_port)
    check "net: port is not a number"        2 "!." "^WARNING: Bad port notaport in net:127.0.0.1:notaport:x.txt (" net:127.0.0.1:notaport:x.txt whinge
    check "net: port out of range"           2 "!." "^WARNING: Bad port 70000 in "                                    net:127.0.0.1:70000:x.txt whinge
    check "net: no file name after the port" 2 "!." "^WARNING: No file name after the port in ${NET}\$"               "${NET}" whinge
    check "net: empty file name"             2 "!." "^WARNING: No file name after the port in ${NET}:\$"              "${NET}:" whinge
    check "net: nothing listening"           2 "!." "^WARNING: Failed to connect to 127.0.0.1:$REFUSED_PORT for "     "net:127.0.0.1:$REFUSED_PORT:x.txt" whinge
    check "net: too few parts is a local name" 2 "!." "^WARNING: Failed to open file net:onlyip ("                    net:onlyip whinge
    check "net: no whinge, no WARNING"       2 "!." "!WARNING"                                                        net:127.0.0.1:notaport:x.txt
    check "net: no whinge still gives ERROR" 2 "!." "^ERROR: Failed to read script file net:127.0.0.1:notaport:x.txt\$" net:127.0.0.1:notaport:x.txt

    # Missing remote files.  The server sends nothing back for a file it cannot
    # open, so the client reads it as an empty file.  An empty script or
    # configuration file is already an error.  An empty part file is not, so
    # the play still runs, and whinge reports the character's missing lines.
    check "net: missing remote script is empty"         2 "!." "^ERROR: Script file ${NET}:no_such_remote_script.txt is empty\$" "${NET}:no_such_remote_script.txt"
    check "net: unsafe remote name is sent nothing"     2 "!." "^ERROR: Script file ${NET}:../secret.txt is empty\$"            "${NET}:../secret.txt"
    check "net: missing remote config is empty"         2 "!." "^ERROR: Configuration file ${NET}:no_such_remote_config.txt cannot be empty\$" "$TMP/missing_remote_config_script.txt"
    check "net: missing remote part file still recites" 0 "^\[Enter Polonius.\]\$" "!ERROR" "$TMP/missing_remote_part_script.txt"
    # The server's logger thread prints the warning a moment after the reply ends
    checks=0
    while ! grep -q "^WARNING: Failed to open file no_such_remote_part.txt requested by " "$TMP/server_err" \
            && [ "$checks" -lt "$WAIT_CHECKS" ]; do
        sleep 0.1
        checks=$((checks + 1))
    done
    if grep -q "^WARNING: Failed to open file no_such_remote_part.txt requested by " "$TMP/server_err"; then
        record "net: server warns about the missing part file" ""
    else
        record "net: server warns about the missing part file" "no WARNING on the server's stderr"
    fi

    # A failed write still gives error code 3 when files come from the server.
    check_closed "net: closed stdout while reciting a remote play" stdout 3 "!ERROR" "${NET}:remote_partial_hamlet_act_ii_script.txt"
    check_closed "net: closed stderr with a whinge warning"        stderr 3 "!."     net:127.0.0.1:notaport:x.txt whinge

    # The test client's "quit", then its wake-up connection, stops the server.
    "$TEST_CLIENT_BIN" "$NET_ADDR" quit > /dev/null 2>&1
    checks=0
    while kill -0 "$SERVER_PID" 2> /dev/null && [ "$checks" -le "$WAIT_CHECKS" ]; do
        checks=$((checks + 1))
        sleep 0.1
    done

    if kill -0 "$SERVER_PID" 2> /dev/null; then
        record "net: lab3testclient quit stops the server" "server still running"
    else
        wait "$SERVER_PID"
        server_status=$?
        SERVER_PID=""
        if [ "$server_status" -ne 0 ]; then
            record "net: lab3testclient quit stops the server" "server exit status $server_status"
        else
            record "net: lab3testclient quit stops the server" ""
        fi
    fi
fi

printf '\n%d passed, %d failed\n' "$PASSES" "$FAILURES"
[ "$FAILURES" -eq 0 ]
