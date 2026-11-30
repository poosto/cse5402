#!/bin/sh
#
# run_tests.sh - regression tests for the CSE 5402 Lab 3 server.
#
# Builds the server (failing if the build prints any warning) and runs the unit
# tests.  Then it checks the command line: a bad argument count gives the usage
# message and code 1, an address that cannot be bound gives an ERROR line and
# code 2, and a failed write to stdout or stderr gives code 3.
#
# Next it starts a real server on a free port, in a folder of test files, and
# sends it requests with a small Python client.  Each request checks the exact
# bytes that come back and the WARNING lines the server prints on stderr.  This
# covers good file names, binary and large files, trimmed names, missing files,
# folders, unsafe names, empty requests, clients that hang up early, and many
# clients at once.  Last, it sends "quit" plus the wake-up connection and checks
# that the server exits with code 0.
#
# A third server is driven by the real lab3testclient: its command line, its
# exit codes, the replies it prints, and its "quit".  A fuzzer then sends many
# random tokens, and the server must stay up, send back either nothing or a
# whole file, and print only whole WARNING lines.  Prints PASS or FAIL for each
# case and exits non-zero if any case failed.
#
# Needs python3 for the test client.
#
# Usage: sh run_tests.sh      (from the lab3server package directory)

ROOT=$(pwd)
BIN=$ROOT/target/debug/lab3server
TEST_CLIENT_BIN=$ROOT/../lab3testclient/target/debug/lab3testclient
PASSES=0
FAILURES=0

TMP=$(mktemp -d) || exit 1
SERVER_PID=""
trap 'if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2> /dev/null; fi; rm -rf "$TMP"' EXIT

# The folder the live server runs in.  Every file name a client sends is
# relative to it.
FILES=$TMP/files

# A file just outside $FILES.  An unsafe name like ../secret.txt would reach it
# if the server did not reject the name.
SECRET=$TMP/secret.txt

# Seconds a one-shot run of the server may take before it counts as hung
RUN_TIMEOUT=10

# Seconds the test client waits on a socket before it gives up
CLIENT_TIMEOUT=10

# Number of 0.1 second checks while waiting for the server to start or exit
WAIT_CHECKS=50

# Number of random tokens the fuzzer sends, and the seed that makes the run
# repeatable
FUZZ_REQUESTS=500
FUZZ_SEED=5402

# Seconds the "quit" client waits before the wake-up connection, the same as
# the spec's test client
QUIT_DELAY=1

# Number of clients the concurrency cases start at the same time
PARALLEL_CLIENTS=20

# Number of clients the sequential case sends one after another
SEQUENTIAL_CLIENTS=50

# Size of the large test file.  It is much bigger than a socket buffer, so the
# server must send it in many pieces.
LARGE_FILE_BYTES=4194304

# Size of the file that many clients ask for at once.  It is still many socket
# buffers long.  It is smaller than the large file because macOS can run out of
# network buffer space with 20 copies of 4 MB in flight.  The server then warns
# "No buffer space available" and closes that one connection, which is correct
# behavior, but it is a limit of the test machine and not a server bug.
MEDIUM_FILE_BYTES=1048576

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

# The Python runner for one-shot runs.  It runs the server with a time limit, so
# a server that should exit but does not cannot hang the tests (status 124).  It
# can also send stdout or stderr to a pipe whose read end is already closed, so
# every write to that stream fails.  The shell cannot do that reliably: "| true"
# is a race, and ">&-" closes the stream, which Rust treats as a quiet success.
cat > "$TMP/runner.py" << 'EOF'
import os, subprocess, sys
stream, timeout, argv = sys.argv[1], float(sys.argv[2]), sys.argv[3:]
redirect = {}
if stream != "none":
    read_end, write_end = os.pipe()
    os.close(read_end)
    redirect[stream] = write_end
try:
    sys.exit(subprocess.call(argv, timeout=timeout, **redirect))
except subprocess.TimeoutExpired:
    sys.exit(124)
EOF

# The test client.  Payloads use Python escapes, so 'small.txt\r\n' sends a
# carriage return and a newline.  Exits with 2 if the connection fails or times out.
#
#   client.py <port> send <payload> <reply file>
#       Send the payload, close the write side, and save everything that comes back.
#   client.py <port> drop <payload>
#       Send the payload and hang up without reading the reply.
#   client.py <port> parallel <count> <payload> <expected file>
#       Send the same request from <count> clients at once.  Exits with 1 if any
#       reply differs from the expected file.
#   client.py <port> sequential <count> <payload> <expected file>
#       Like parallel, but one client after another.
#   client.py <port> fuzz <count> <seed> <files folder>
#       Send <count> random tokens, built from real file names, unsafe
#       characters, whitespace, and bytes that are not UTF-8.  Every reply must
#       be empty or exactly one of the files in the folder.  Exits with 1 if not.
cat > "$TMP/client.py" << 'EOF'
import os, socket, sys, threading

HOST = "127.0.0.1"
port, mode = int(sys.argv[1]), sys.argv[2]
CLIENT_TIMEOUT = float(os.environ["CLIENT_TIMEOUT"])

def payload_bytes(text):
    return text.encode("latin-1").decode("unicode_escape").encode("latin-1")

def request(payload, read=True):
    with socket.create_connection((HOST, port), timeout=CLIENT_TIMEOUT) as sock:
        if payload:
            sock.sendall(payload)
        if not read:
            return b""
        sock.shutdown(socket.SHUT_WR)
        chunks = []
        while True:
            chunk = sock.recv(65536)
            if not chunk:
                return b"".join(chunks)
            chunks.append(chunk)

def many(count, payload, expected, together):
    problems = []
    def one(number):
        try:
            reply = request(payload)
            if reply != expected:
                problems.append("client %d got a different reply, %d bytes instead of %d"
                                % (number, len(reply), len(expected)))
        except OSError as e:
            problems.append("client %d failed (%s)" % (number, e))
    if together:
        threads = [threading.Thread(target=one, args=(n,)) for n in range(count)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
    else:
        for n in range(count):
            one(n)
    if problems:
        print(problems[0], file=sys.stderr)
        sys.exit(1)

try:
    if mode == "send":
        reply = request(payload_bytes(sys.argv[3]))
        with open(sys.argv[4], "wb") as f:
            f.write(reply)
    elif mode == "drop":
        request(payload_bytes(sys.argv[3]), read=False)
    elif mode == "fuzz":
        import random
        count, seed, folder = int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
        rng = random.Random(seed)
        files = {}
        for name in os.listdir(folder):
            path = os.path.join(folder, name)
            if os.path.isfile(path):
                with open(path, "rb") as f:
                    files[name] = f.read()
        pieces = [n.encode() for n in files] + [
            b"/", b"\\", b"..", b"$", b".", b" ", b"\t", b"\r", b"\n", b"quit.txt",
            b"QUIT", b"sub", b"\xff\xfe", b"\x00", b"\xe2\x82", b"~", b"*", b"%s"]
        for number in range(count):
            token = b"".join(rng.choice(pieces) for _ in range(rng.randint(0, 4)))
            # The real quit token would stop the server, so it is never sent
            if token.strip() == b"quit":
                continue
            reply = request(token)
            if reply and reply not in files.values():
                print("token %r got %d bytes that match no file" % (token, len(reply)),
                      file=sys.stderr)
                sys.exit(1)
    else:
        count, payload = int(sys.argv[3]), payload_bytes(sys.argv[4])
        with open(sys.argv[5], "rb") as f:
            expected = f.read()
        many(count, payload, expected, mode == "parallel")
except OSError as e:
    print("client failed: %s" % e, file=sys.stderr)
    sys.exit(2)
EOF
export CLIENT_TIMEOUT

# run_server <closed stream: none, stdout or stderr> <arguments...> - run the
# server once with a time limit, capturing stdout, stderr and status
run_server() {
    stream=$1
    shift
    (cd "$FILES" && python3 -I "$TMP/runner.py" "$stream" "$RUN_TIMEOUT" "$BIN" "$@") \
        > "$TMP/out" 2> "$TMP/err"
    STATUS=$?
}

# check <description> <expected status> <stdout pattern> <stderr pattern> <arguments...>
#
# Run the server once.  A non-zero status must be reported by the return wrapper
# as "Error: N" on stderr.
check() {
    description=$1
    expected_status=$2
    out_pattern=$3
    err_pattern=$4
    shift 4

    run_server none "$@"
    reason=""

    if [ "$STATUS" -eq 124 ]; then
        reason="server did not exit within $RUN_TIMEOUT seconds"
    elif [ "$STATUS" -ne "$expected_status" ]; then
        reason="expected exit status $expected_status but saw $STATUS"
    elif [ "$STATUS" -ne 0 ] && ! grep -q "^Error: $STATUS\$" "$TMP/err"; then
        reason="expected \"Error: $STATUS\" on stderr"
    elif ! matches "$TMP/out" "$out_pattern"; then
        reason="stdout did not satisfy \"$out_pattern\""
    elif ! matches "$TMP/err" "$err_pattern"; then
        reason="stderr did not satisfy \"$err_pattern\""
    fi

    record "$description" "$reason"
}

# check_closed <description> <closed stream> <expected status> <open stream pattern> <arguments...>
#
# Like check, but with one stream sent to a closed pipe.  The pattern is checked
# against the stream that is still open.
check_closed() {
    description=$1
    stream=$2
    expected_status=$3
    open_pattern=$4
    shift 4

    run_server "$stream" "$@"
    reason=""

    if [ "$stream" = stdout ]; then
        open_file=$TMP/err
    else
        open_file=$TMP/out
    fi

    if [ "$STATUS" -eq 124 ]; then
        reason="server did not exit within $RUN_TIMEOUT seconds"
    elif [ "$STATUS" -ne "$expected_status" ]; then
        reason="expected exit status $expected_status but saw $STATUS"
    elif [ "$stream" = stdout ] && ! grep -q "^Error: $STATUS\$" "$TMP/err"; then
        reason="expected \"Error: $STATUS\" on stderr"
    elif ! matches "$open_file" "$open_pattern"; then
        reason="open stream did not satisfy \"$open_pattern\""
    fi

    record "$description" "$reason"
}

# free_port - print a port that nothing is listening on right now
free_port() {
    python3 -I -c '
import socket
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    print(s.getsockname()[1])
'
}

# start_server - start the server in the background on a new free port, and
# wait until it prints its startup line.  Sets PORT, ADDR and SERVER_PID.
start_server() {
    PORT=$(free_port)
    ADDR=127.0.0.1:$PORT
    (cd "$FILES" && exec "$BIN" "$ADDR") > "$TMP/server_out" 2> "$TMP/server_err" &
    SERVER_PID=$!

    checks=0
    while ! grep -q "running on $ADDR\$" "$TMP/server_out" 2> /dev/null; do
        checks=$((checks + 1))
        if [ "$checks" -gt "$WAIT_CHECKS" ] || ! kill -0 "$SERVER_PID" 2> /dev/null; then
            cat "$TMP/server_err"
            printf 'FAIL  server did not start on %s\n' "$ADDR"
            exit 1
        fi
        sleep 0.1
    done
}

# wait_for_exit - wait for the background server to exit.  Sets SERVER_STATUS
# to its exit status, or to "hung" if it is still running after the wait.
wait_for_exit() {
    checks=0
    while kill -0 "$SERVER_PID" 2> /dev/null; do
        checks=$((checks + 1))
        if [ "$checks" -gt "$WAIT_CHECKS" ]; then
            kill "$SERVER_PID" 2> /dev/null
            wait "$SERVER_PID" 2> /dev/null
            SERVER_PID=""
            SERVER_STATUS=hung
            return
        fi
        sleep 0.1
    done

    wait "$SERVER_PID"
    SERVER_STATUS=$?
    SERVER_PID=""
}

# client <arguments...> - run the test client against the live server
client() {
    python3 -I "$TMP/client.py" "$PORT" "$@"
}

# server_lines - print how many lines the live server has written to stderr
server_lines() {
    wc -l < "$TMP/server_err" | tr -d ' '
}

# new_server_err <line count> - print the stderr lines after the given count
new_server_err() {
    tail -n "+$(($1 + 1))" "$TMP/server_err"
}

# check_reply <description> <payload> <expected reply file, or "-" for nothing> <stderr text, or "-" for none>
#
# Send one request to the live server.  The reply must match the expected file
# byte for byte, or be empty.  With "-" for stderr, the server must print
# nothing new on stderr.  Otherwise the given text must appear in a new stderr
# line.  Connection threads send their warnings to the server's logger thread,
# which prints them a moment later, so this waits up to WAIT_CHECKS tenths of a
# second for the line.
check_reply() {
    description=$1
    payload=$2
    expected=$3
    err_text=$4

    before=$(server_lines)
    client send "$payload" "$TMP/reply" 2> "$TMP/client_err"
    client_status=$?
    new_server_err "$before" > "$TMP/new_err"

    if [ "$err_text" != - ]; then
        checks=0
        while ! grep -q -F -- "$err_text" "$TMP/new_err" && [ "$checks" -lt "$WAIT_CHECKS" ]; do
            sleep 0.1
            checks=$((checks + 1))
            new_server_err "$before" > "$TMP/new_err"
        done
    fi
    reason=""

    if [ "$client_status" -ne 0 ]; then
        reason="client failed: $(cat "$TMP/client_err")"
    elif [ "$expected" = - ] && [ -s "$TMP/reply" ]; then
        reason="expected no reply but got $(wc -c < "$TMP/reply" | tr -d ' ') bytes"
    elif [ "$expected" != - ] && ! cmp -s "$expected" "$TMP/reply"; then
        reason="reply differs from $(basename "$expected")"
    elif [ "$err_text" = - ] && [ -s "$TMP/new_err" ]; then
        reason="unexpected stderr: $(head -1 "$TMP/new_err")"
    elif [ "$err_text" != - ] && ! grep -q -F -- "$err_text" "$TMP/new_err"; then
        reason="stderr did not contain \"$err_text\""
    elif ! kill -0 "$SERVER_PID" 2> /dev/null; then
        reason="server exited"
    fi

    record "$description" "$reason"
}

# check_still_serving <description> - the live server is running and still
# answers a normal request
check_still_serving() {
    client send 'small.txt\n' "$TMP/reply" 2> /dev/null
    if ! kill -0 "$SERVER_PID" 2> /dev/null; then
        record "$1" "server exited"
    elif ! cmp -s "$FILES/small.txt" "$TMP/reply"; then
        record "$1" "server did not answer the next request"
    else
        record "$1" ""
    fi
}

# check_many <description> <sequential or parallel> <count> <payload> <expected reply file>
#
# Send the same request from many clients.  Every reply must match the file.
# On a failure, also show the first new server stderr line, since a reply that
# is cut short usually means a server thread failed while sending.
check_many() {
    description=$1
    shift

    before=$(server_lines)
    reason=""

    if ! client "$@" 2> "$TMP/client_err"; then
        reason="$(cat "$TMP/client_err")"
        server_line=$(new_server_err "$before" | head -1)
        if [ -n "$server_line" ]; then
            reason="$reason; server said: $server_line"
        fi
    fi

    record "$description" "$reason"
}

# Test files the live server sends.  The client's Hamlet script is used as a
# real file a client would ask for.
mkdir -p "$FILES/sub"
printf 'line one\nline two\nline three\n' > "$FILES/small.txt"
printf 'no newline at the end' > "$FILES/no_newline.txt"
printf 'served\n' > "$FILES/my file.txt"
printf 'not a quit command\n' > "$FILES/quit.txt"
printf 'inside a folder\n' > "$FILES/sub/inner.txt"
printf 'should never be sent\n' > "$SECRET"
: > "$FILES/empty.txt"
cp "$ROOT/../lab3client/partial_hamlet_act_ii_script.txt" "$FILES/script.txt"
python3 -I -c '
import os, sys
with open(sys.argv[1], "wb") as f:
    f.write(bytes(range(256)) * 16)
with open(sys.argv[2], "wb") as f:
    f.write(os.urandom(int(sys.argv[3])))
with open(sys.argv[4], "wb") as f:
    f.write(os.urandom(int(sys.argv[5])))
' "$FILES/binary.bin" "$FILES/large.bin" "$LARGE_FILE_BYTES" "$FILES/medium.bin" "$MEDIUM_FILE_BYTES"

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

# Command line handling: a badly formed command line is error code 1, and the
# usage message goes to stdout.
check "no arguments prints usage"          1 "^usage: .* <listening_address>\$" "!usage"
check "too many arguments prints usage"    1 "^usage: .* <listening_address>\$" "!usage" 127.0.0.1:0 extra

# An address that cannot be bound is error code 2.  The ERROR line goes to
# stderr and nothing goes to stdout.
check "address with no port"               2 "!." "^ERROR: Failed to open server on 127.0.0.1 ("        127.0.0.1
check "port out of range"                  2 "!." "^ERROR: Failed to open server on 127.0.0.1:99999 ("  127.0.0.1:99999
check "not an address"                     2 "!." "^ERROR: Failed to open server on not_an_address ("   not_an_address
check "empty address"                      2 "!." "^ERROR: Failed to open server on  ("                 ""

# A failed write to stdout or stderr is error code 3.
check_closed "closed stdout: usage message fails"   stdout 3 "!usage"
check_closed "closed stdout: startup line fails"    stdout 3 "!ERROR" "127.0.0.1:$(free_port)"
check_closed "closed stderr: open ERROR line fails" stderr 3 "!." not_an_address

printf '\n'

# The live server.  Every case below talks to one running server.
start_server
record "startup line names the address" ""

# The port is now taken, so a second server on it must fail with code 2.
check "address already in use" 2 "!." "^ERROR: Failed to open server on $ADDR (" "$ADDR"

# Good file names: the whole file comes back exactly, with no warnings.
check_reply "small file"                         'small.txt\n'          "$FILES/small.txt"      -
check_reply "file with no newline at the end"    'no_newline.txt\n'     "$FILES/no_newline.txt" -
check_reply "Hamlet script file"                 'script.txt\n'         "$FILES/script.txt"     -
check_reply "binary file with every byte value"  'binary.bin\n'         "$FILES/binary.bin"     -
check_reply "large file is sent whole"           'large.bin\n'          "$FILES/large.bin"      -
check_reply "empty file sends nothing, with a warning" 'empty.txt\n'    -                       "WARNING: File empty.txt requested by"
check_reply "file name with a space inside"      'my file.txt\n'        "$FILES/my file.txt"    -
check_reply "quit.txt is a file, not quit"       'quit.txt\n'           "$FILES/quit.txt"       -

# How the file name ends.  The server reads one line, or up to the end of the
# request, and trims whitespace from both ends.
check_reply "name ending in \\r\\n"              'small.txt\r\n'        "$FILES/small.txt"      -
check_reply "name with no newline"               'small.txt'            "$FILES/small.txt"      -
check_reply "spaces and tabs around the name"    '  \tsmall.txt \t\n'   "$FILES/small.txt"      -
check_reply "only the first line is used"        'small.txt\nbinary.bin\n' "$FILES/small.txt"   -

# Requests that name no usable file: nothing comes back, and a warning goes to
# stderr.
check_reply "missing file"         'no_such_file.txt\n' - "WARNING: Failed to open file no_such_file.txt requested by"
check_reply "QUIT is not quit"     'QUIT\n'             - "WARNING: Failed to open file QUIT requested by"
check_reply "folder"               'sub\n'              - "WARNING: Connection from"
check_reply "empty request"        ''                   - "sent no file name"
check_reply "blank line"           '\n'                 - "sent no file name"
check_reply "only whitespace"      '  \t \r\n'          - "sent no file name"

# Unsafe names are rejected before anything is opened.  Several of these name
# a real file, so a server that did not check would send it back.
check_reply "../ reaches outside the folder"  '../secret.txt\n'     - 'WARNING: Rejected file name "../secret.txt"'
check_reply "slash into a subfolder"          'sub/inner.txt\n'     - 'WARNING: Rejected file name "sub/inner.txt"'
check_reply "backslash into a subfolder"      'sub\\inner.txt\n'    - 'WARNING: Rejected file name "sub\inner.txt"'
check_reply "./ prefix"                       './small.txt\n'       - 'WARNING: Rejected file name "./small.txt"'
check_reply "absolute path"                   "$SECRET\\n"          - "WARNING: Rejected file name \"$SECRET\""
check_reply "parent folder alone"             '..\n'                - 'WARNING: Rejected file name ".."'
check_reply "dollar sign"                     '$HOME\n'             - 'WARNING: Rejected file name "$HOME"'
check_reply "two dots inside a name"          'small..txt\n'        - 'WARNING: Rejected file name "small..txt"'

# Clients that misbehave must not stop the server.
client drop '' 2> /dev/null
check_still_serving "client connects and hangs up at once"
client drop 'large.bin\n' 2> /dev/null
check_still_serving "client hangs up without reading a large file"

# Many clients.  Each connection gets its own thread, so they must all get the
# whole file even when they arrive together.
check_many "$SEQUENTIAL_CLIENTS clients one after another" sequential "$SEQUENTIAL_CLIENTS" 'small.txt\n' "$FILES/small.txt"
check_many "$PARALLEL_CLIENTS clients at once" parallel "$PARALLEL_CLIENTS" 'script.txt\n' "$FILES/script.txt"
check_many "$PARALLEL_CLIENTS clients at once ask for a 1 MB file" parallel "$PARALLEL_CLIENTS" 'medium.bin\n' "$FILES/medium.bin"

# quit, then the wake-up connection.  The wake-up asks for a real file, but the
# server must stop instead of serving it.  This is a weak check.  Even without
# the flag check after accept, the server usually exits before the thread for
# the wake-up connection sends anything, so the reply is empty anyway.
before=$(server_lines)
check_reply "quit sends nothing back" 'quit\n' - -
sleep "$QUIT_DELAY"
client send 'small.txt\n' "$TMP/reply" 2> /dev/null
if [ -s "$TMP/reply" ]; then
    record "wake-up connection is not served" "got $(wc -c < "$TMP/reply" | tr -d ' ') bytes"
else
    record "wake-up connection is not served" ""
fi

wait_for_exit
if [ "$SERVER_STATUS" = hung ]; then
    record "server exits after quit and the wake-up" "still running"
elif [ "$SERVER_STATUS" -ne 0 ]; then
    record "server exits after quit and the wake-up" "exit status $SERVER_STATUS"
else
    record "server exits after quit and the wake-up" ""
fi

# Over the whole run: stdout holds only the startup line, every stderr line is
# a whole WARNING line (so no two threads mixed their text), and the server
# never reported an error code.
if [ "$(wc -l < "$TMP/server_out" | tr -d ' ')" -ne 1 ]; then
    record "stdout holds only the startup line" "$(sed -n 2p "$TMP/server_out")"
else
    record "stdout holds only the startup line" ""
fi

if grep -a -v -q "^WARNING: " "$TMP/server_err"; then
    record "every stderr line is a whole WARNING" "$(grep -a -v "^WARNING: " "$TMP/server_err" | head -1)"
else
    record "every stderr line is a whole WARNING" ""
fi

printf '\n'

# A second server: quit is trimmed like a file name, and the server keeps
# waiting in accept until the wake-up connection comes.
start_server
check_reply "quit with spaces and \\r\\n" '  quit \r\n' - -
sleep "$QUIT_DELAY"
if kill -0 "$SERVER_PID" 2> /dev/null; then
    record "server waits for the wake-up after quit" ""
else
    record "server waits for the wake-up after quit" "server exited before the wake-up"
fi

client send '' "$TMP/reply" 2> /dev/null
wait_for_exit
if [ "$SERVER_STATUS" = hung ]; then
    record "empty wake-up connection ends the server" "still running"
elif [ "$SERVER_STATUS" -ne 0 ]; then
    record "empty wake-up connection ends the server" "exit status $SERVER_STATUS"
elif grep -q "^Error: " "$TMP/server_err"; then
    record "empty wake-up connection ends the server" "reported an error"
else
    record "empty wake-up connection ends the server" ""
fi

printf '\n'

# A third server, driven by the real lab3testclient.
(cd "$ROOT/../lab3testclient" && cargo build 2> "$TMP/test_client_build")
test_client_build_status=$?

if [ "$test_client_build_status" -ne 0 ]; then
    cat "$TMP/test_client_build"
    record "lab3testclient builds" "cargo build failed"
elif grep -q "^warning" "$TMP/test_client_build"; then
    record "lab3testclient builds with no warnings" "cargo build printed a warning"
else
    record "lab3testclient builds with no warnings" ""
fi

# check_test_client <description> <expected status> <stdout pattern> <stderr pattern> <arguments...>
#
# Run lab3testclient once with a time limit, the same way check runs the server.
check_test_client() {
    description=$1
    expected_status=$2
    out_pattern=$3
    err_pattern=$4
    shift 4

    python3 -I "$TMP/runner.py" none "$RUN_TIMEOUT" "$TEST_CLIENT_BIN" "$@" > "$TMP/out" 2> "$TMP/err"
    STATUS=$?
    reason=""

    if [ "$STATUS" -eq 124 ]; then
        reason="test client did not exit within $RUN_TIMEOUT seconds"
    elif [ "$STATUS" -ne "$expected_status" ]; then
        reason="expected exit status $expected_status but saw $STATUS"
    elif [ "$STATUS" -ne 0 ] && ! grep -q "^Error: $STATUS\$" "$TMP/err"; then
        reason="expected \"Error: $STATUS\" on stderr"
    elif ! matches "$TMP/out" "$out_pattern"; then
        reason="stdout did not satisfy \"$out_pattern\""
    elif ! matches "$TMP/err" "$err_pattern"; then
        reason="stderr did not satisfy \"$err_pattern\""
    fi

    record "$description" "$reason"
}

# Command line and connection failures need no server.
REFUSED_PORT=$(free_port)
check_test_client "test client: no arguments prints usage"  1 "^usage: .* <server_address> <token>\$" "!usage"
check_test_client "test client: one argument prints usage"  1 "^usage: " "!usage" 127.0.0.1:1
check_test_client "test client: three arguments print usage" 1 "^usage: " "!usage" 127.0.0.1:1 a b
check_test_client "test client: nothing listening"          2 "!." "^ERROR: Failed to connect to 127.0.0.1:$REFUSED_PORT (" "127.0.0.1:$REFUSED_PORT" small.txt
check_test_client "test client: not an address"             2 "!." "^ERROR: Failed to connect to not_an_address (" not_an_address small.txt

start_server

python3 -I "$TMP/runner.py" none "$RUN_TIMEOUT" "$TEST_CLIENT_BIN" "$ADDR" script.txt > "$TMP/out" 2> "$TMP/err"
if [ $? -ne 0 ]; then
    record "test client: prints a text file exactly" "exit status not 0"
elif ! cmp -s "$FILES/script.txt" "$TMP/out"; then
    record "test client: prints a text file exactly" "stdout differs from script.txt"
else
    record "test client: prints a text file exactly" ""
fi

check_test_client "test client: missing file prints nothing" 0 "!." "!." "$ADDR" no_such_file.txt
check_test_client "test client: empty file prints nothing"   0 "!." "!." "$ADDR" empty.txt
check_test_client "test client: unsafe name prints nothing"  0 "!." "!." "$ADDR" ../secret.txt

# The test client prints each line with a newline, so a last line without
# one gets one added.
printf 'no newline at the end\n' > "$TMP/no_newline_expected"
python3 -I "$TMP/runner.py" none "$RUN_TIMEOUT" "$TEST_CLIENT_BIN" "$ADDR" no_newline.txt > "$TMP/out" 2> /dev/null
if cmp -s "$TMP/no_newline_expected" "$TMP/out"; then
    record "test client: last line gets a newline" ""
else
    record "test client: last line gets a newline" "stdout was $(od -c "$TMP/out" | head -1)"
fi

python3 -I "$TMP/runner.py" stdout "$RUN_TIMEOUT" "$TEST_CLIENT_BIN" "$ADDR" script.txt > /dev/null 2> "$TMP/err"
STATUS=$?
if [ "$STATUS" -ne 3 ]; then
    record "test client: closed stdout gives code 3" "exit status $STATUS"
elif ! grep -q "^Error: 3\$" "$TMP/err"; then
    record "test client: closed stdout gives code 3" "expected \"Error: 3\" on stderr"
else
    record "test client: closed stdout gives code 3" ""
fi

# The fuzzer: random tokens must never stop or confuse the server.  Some
# tokens hold a NUL byte, and the server's WARNING repeats the token, so the
# checks use grep -a.  Without it, GNU grep on Linux treats the log as binary
# and can split a line at the NUL.
before=$(server_lines)
client fuzz "$FUZZ_REQUESTS" "$FUZZ_SEED" "$FILES" 2> "$TMP/client_err"
fuzz_status=$?
new_server_err "$before" > "$TMP/new_err"
if [ "$fuzz_status" -ne 0 ]; then
    record "fuzz: $FUZZ_REQUESTS random tokens" "$(cat "$TMP/client_err")"
elif ! kill -0 "$SERVER_PID" 2> /dev/null; then
    record "fuzz: $FUZZ_REQUESTS random tokens" "server exited"
elif grep -a -v -q "^WARNING: " "$TMP/new_err"; then
    record "fuzz: $FUZZ_REQUESTS random tokens" "stderr line is not a whole WARNING: $(grep -a -v "^WARNING: " "$TMP/new_err" | head -1)"
else
    record "fuzz: $FUZZ_REQUESTS random tokens" ""
fi
check_still_serving "fuzz: server still serves afterwards"

# The test client's quit takes about QUIT_DELAY seconds, for the wake-up.
check_test_client "test client: quit prints nothing" 0 "!." "!." "$ADDR" quit
wait_for_exit
if [ "$SERVER_STATUS" = hung ]; then
    record "test client: quit stops the server" "still running"
elif [ "$SERVER_STATUS" -ne 0 ]; then
    record "test client: quit stops the server" "exit status $SERVER_STATUS"
else
    record "test client: quit stops the server" ""
fi

printf '\n%d passed, %d failed\n' "$PASSES" "$FAILURES"
[ "$FAILURES" -eq 0 ]
