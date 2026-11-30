================================================================================
SECTION 1: IDENTIFICATION AND DESIGN
================================================================================

CSE 5402 Fall 2026 Lab 3

Team members:
- Preston Meek: meek@wustl.edu

--------------------------------------------------------------------------------
Summary
--------------------------------------------------------------------------------

TODO: Your own summary paragraph. How you approached Lab 3 compared to Lab 2,
      and how you checked that the client still behaved like Lab 2 after each
      step.

This lab has three Cargo packages:

    lab3client      The Lab 2 program, extended. It reads a script file, the
                    scene fragment configuration files it names, and each
                    character's part file, then recites the play. Any of those
                    files can now come from a server, using a name of the form
                    net:IP:PORT:file_name. Configuration files and part files
                    are read on their own threads.

    lab3server      A file server. It listens on an address. For each
                    connection, on its own thread, it reads one token. If the
                    token is "quit", the server stops. Otherwise the token is a
                    file name, and the server sends that file's contents back.

    lab3testclient  A small client for testing the server. It sends one token
                    and prints the reply. For "quit", it waits one second and
                    then connects again, so the server wakes up and stops.

The three fit together like this. Start lab3server in a folder that holds the
play's files. Then run lab3client with net: names that point at that server.
lab3testclient checks the server by hand and stops it when testing is done.

Control flow in lab3client:

    1. main installs a panic hook, then calls run. run calls parse_args, which
       checks the command line, stores the script file name, and sets the
       WHINGE_MODE static AtomicBool if "whinge" was given.
    2. Play::prepare reads the script file with grab_trimmed_file_lines. That
       function opens each file through get_buffered_reader. A local name is
       opened with File::open. A net:IP:PORT:file_name name connects to the
       server, sends the file name, and reads the reply.
    3. Play::process_config makes one SceneFragment for each configuration
       file, each held as Arc<Mutex<SceneFragment>>. It starts one thread per
       fragment to run SceneFragment::prepare, then joins every thread. A
       thread that panicked becomes error code 2.
    4. SceneFragment::prepare reads its configuration file and makes one Player
       for each character, each held as Arc<Mutex<Player>>. It starts one
       thread per part file to run Player::prepare, then joins every thread
       with expect. A failed part file panics its thread, and that panic
       panics the fragment's thread too. The fragment then sorts its players
       with sort_by and compare_players.
    5. Play::recite walks the fragments in order. It locks each one and prints
       the title, the entrances, the lines, and the exits. SceneFragment::recite
       locks each player to find the next line and to speak it.
    6. All output goes through the write_message! and write_error! macros, which
       lock stdout or stderr. A failed write becomes error code 3.
    7. run returns a Result<(), u8>. main wraps it in a ReturnWrapper. When main
       returns, ReturnWrapper::report prints "Error: N" to stderr if N is not 0,
       and returns N as the exit code.

Control flow in lab3server:

    1. main checks for exactly one argument, the address to listen on.
       Server::open binds a TcpListener to it. main then prints
       "<program> running on <address>" to stdout.
    2. Server::run accepts connections in a loop. Each connection is served on
       its own thread, which reads one line and trims it.
    3. An empty token, a token that holds "/", "\", "..", or "$", or a file
       that cannot be opened is reported with a WARNING, and nothing is sent
       back. An empty file also gets a WARNING. Otherwise the whole file is
       sent. The thread then shuts down both sides of the connection.
    4. "quit" sets the CANCEL_FLAG static AtomicBool. The accept loop checks the
       flag after each accept, so the next connection (the wake-up connection)
       ends the loop, and the server exits with code 0.

Control flow in lab3testclient:

    1. main checks for exactly two arguments: the server address and a token.
    2. run connects, sends the token, and shuts down its write side, so the
       server knows the token is complete. It prints each line of the reply.
    3. If the token is "quit", it sleeps one second and connects again, which
       wakes the server so it can stop.

Exit codes:

    lab3client
    0   success
    1   ERR_BADLY_FORMED_COMMAND_LINE: the command line is wrong. The usage
        message is printed.
    2   ERR_FAILED_TO_GENERATE_SCRIPT: the command line is fine, but the play
        could not be built. This includes a net: name that is badly formed or
        whose server cannot be reached. Each cause prints its own ERROR line.
    3   ERR_FAILED_TO_WRITE_OUTPUT: writing to stdout or stderr failed, for
        example because the output was piped to a program that already closed.
    4   ERR_FAILED_TO_LOCK: a mutex could not be locked. This happens if a
        thread panicked while holding the lock, so the mutex is poisoned. Play
        returns it when it cannot lock a scene fragment.

    lab3server
    0   success, after a client sends "quit" and the wake-up connection comes
    1   ERR_BADLY_FORMED_COMMAND_LINE: not exactly one argument
    2   ERR_FAILED_TO_OPEN_SERVER: the address cannot be bound. For example, it
        is malformed or the port is already in use.
    3   ERR_FAILED_TO_WRITE_OUTPUT: writing to stdout or stderr failed

    lab3testclient
    0   success. A file that is missing or empty on the server also gives 0,
        since the server just sends nothing back.
    1   ERR_BADLY_FORMED_COMMAND_LINE: not exactly two arguments
    2   ERR_FAILED_TO_REACH_SERVER: the address is malformed, nothing is
        listening there, or the connection broke
    3   ERR_FAILED_TO_WRITE_OUTPUT: writing to stdout or stderr failed

In all three programs, ERROR and WARNING lines go to stderr. In lab3client,
WARNING lines only print in whinge mode, and only the recited play goes to
stdout.

--------------------------------------------------------------------------------
Packages and modules
--------------------------------------------------------------------------------

Each package has the same layout as Lab 2: src/main.rs, and a lab3 module in
src/lab3 whose mod.rs declares the other files.

lab3client

    src/main.rs                 Command line handling, the panic hook, and the
                                entry point: usage, parse_args, run,
                                install_panic_hook, and main.

    src/lab3/declarations.rs    Items used by more than one file: the command
                                line constants, the four error codes, the
                                WHINGE_MODE static, the write_error!,
                                write_message!, and write_error_unchecked!
                                macros, the LockChecked trait, the net: name
                                constants, get_buffered_reader, and
                                grab_trimmed_file_lines.

    src/lab3/play.rs            The Play struct. It reads the script file and
                                holds a vector of Arc<Mutex<SceneFragment>>.

    src/lab3/scene_fragment.rs  The SceneFragment struct. It reads one
                                configuration file, holds a vector of
                                Arc<Mutex<Player>>, recites their lines, and
                                prints entrances and exits. compare_players is
                                private here.

    src/lab3/player.rs          The Player struct. It reads one part file and
                                speaks its lines. It implements PartialEq, Eq,
                                PartialOrd, and Ord.

    src/lab3/return_wrapper.rs  The ReturnWrapper struct and its Termination
                                impl.

lab3server

    src/main.rs                 Checks the command line, then opens and runs
                                the server.

    src/lab3/declarations.rs    The server's three error codes and the three
                                output macros, copied from the client.

    src/lab3/server.rs          The Server struct, the CANCEL_FLAG static, and
                                the code that serves one connection.

    src/lab3/return_wrapper.rs  The same ReturnWrapper as the client.

lab3testclient

    src/main.rs                 Checks the command line, sends the token, prints
                                the reply, and makes the wake-up connection for
                                "quit".

    src/lab3/declarations.rs    The command line constants, the test client's
                                three error codes, and the write_error! and
                                write_message! macros.

    src/lab3/return_wrapper.rs  The same ReturnWrapper as the client.

--------------------------------------------------------------------------------
Design decisions
--------------------------------------------------------------------------------

The notes under each TODO below are an outline of what to cover.

TODO: Step 1. The Lab 2 code moved into lab3client/src/lab3. Hard coded 0 and 1
      values from Lab 2 are now named consts (FIRST_FRAGMENT_IDX,
      NEIGHBOR_FRAGMENT_OFFSET, FIRST_LINE_IDX, LINE_IDX_STEP,
      NEIGHBOR_LINE_OFFSET), based on the Lab 2 grading feedback.

TODO: Step 2. The write_error! and write_message! macros.
      - Both wrap writeln! on a locked stream, as step 2 asks. write_error!
        writes to stderr and write_message! writes to stdout.
      - Each one turns a failed write into the new error code 3,
        ERR_FAILED_TO_WRITE_OUTPUT. The ? stays at each call site so the early
        return is easy to see.
      - Why a macro: it keeps the write and the error handling in one place
        instead of repeating them at every call. A function would not work as
        well because format strings need a macro.
      - Each macro has two forms. One takes a lock the caller already holds, so
        several lines can be kept together while other threads wait. The other
        takes the lock itself for just one line. The lock form checks the lock's
        type, so a stdout lock cannot be passed to write_error! by mistake.
      - Explain the choice that a failed write returns 3 even if another error
        (code 2) was already being reported. Also explain the same choice in
        ReturnWrapper::report.
      - Explain where the lock is held across more than one line (for example
        Player::speak printing the name and then the line) and why.
      - write_error_unchecked! calls write_error! and ignores the result. It
        replaces the "let _ = write_error!(...)" pattern. It is only used where
        a failed write cannot be reported anywhere: the client's panic hook,
        Player::report_failed_part_file (the thread panics right after), and
        the server's connection threads (nothing joins them). Everywhere else,
        write_error! with ? is still used, so a failed write gives error code 3.
        Explain why a named macro is better than a bare "let _ =": it makes the
        choice to ignore the error easy to see and easy to search for.

TODO: Step 3. Play holds Arc<Mutex<SceneFragment>>.
      - The LockChecked extension trait in declarations.rs adds lock_checked
        to Mutex. It locks and turns a poisoned lock into error code 4, so
        each call site is one line ending in ? instead of lock plus map_err.
      - Explain why it is a trait: Rust cannot add a method to std's Mutex
        directly. It works on Arc<Mutex<T>> too because of auto-deref.
      - The spec says to match the lock result with ref or mut patterns.
        lock_checked still returns a Result, so it can be matched. Most call
        sites use ? because the error is just passed up.
      - The compare function in step 4 must return Ordering::Equal when a
        lock fails, so it uses plain lock instead of lock_checked.

TODO: Step 4. SceneFragment holds Arc<Mutex<Player>>, and the custom compare
      function used with sort_by.
      - compare_players calls Player::cmp, not Player::partial_cmp as the spec
        says. Player implements Ord, and its partial_cmp is just Some(cmp), so
        it never returns None. Using cmp skips a None case that cannot happen.
        If either lock fails, it still returns Ordering::Equal as the spec says.
      - Play::recite and SceneFragment::recite now take &self, not &mut self.
        Before, reciting changed each player's line index, so it needed &mut.
        Now each player sits in a Mutex, and Mutex::lock only needs &self.
        The guard it returns gives &mut access to the player. This is called
        interior mutability. The Mutex checks at run time that only one
        thread changes a player at a time, so the borrow checker no longer
        has to check it with &mut. Only the guard variable needs to be mut.

TODO: Steps 5 and 6. Running SceneFragment::prepare and Player::prepare on
      threads, joining them, and turning errors into panics.
      - Play::process_config spawns one thread per configuration file, and
        SceneFragment::process_config spawns one thread per part file. Each
        thread gets its own Arc clone and its own copy of the file name,
        because a spawned thread cannot borrow from the function that made it.
      - Each fragment or player is pushed into its vector before its thread is
        spawned. So fragments stay in script order, and players tied on their
        first line keep config file order, no matter which thread ends first.
      - Every thread is joined before any result is checked. Results are
        collected into a Vec first, because iterators are lazy. Checking each
        join as it happens would stop at the first failure and leave the rest
        of the threads running.
      - Play turns a join error into error code 2, as if prepare had returned
        it. SceneFragment uses expect on each join, as the spec says to unwrap,
        so a failed player thread panics its fragment thread too.
      - Player::prepare and SceneFragment::prepare now panic instead of
        returning an error. They no longer return a Result. Player::prepare
        prints its own ERROR line before it panics, because the caller can no
        longer do it after unwrap.
      - Behavior change from Lab 2: Lab 2 stopped at the first bad file. Now
        every thread starts before any join, so each bad file prints its own
        ERROR line, and these lines can come in any order.
      - The spec asks for panic!, but a thread could also just return its
        Result, and join would hand it back. Mention this as an alternative.
      - Panic hook: main installs a hook with panic::set_hook. It prints the
        panic message as one PANIC line using write_error!, under the stderr
        lock. Rust's default panic message is written in pieces without the
        lock. When several threads panicked at once, it split other threads'
        ERROR lines in half. The concurrency tests found this.
      - The hook gets the message by downcasting the payload to &str, then to
        String. PanicInfo::message is not stable in Rust 1.71.
      - Editor note: newer rust-analyzer shows a false E0308 error on set_hook,
        and marks PanicInfo as deprecated (renamed PanicHookInfo in Rust 1.81).
        The code builds with no warnings on Rust 1.71.
      - WHINGE_MODE uses Ordering::Relaxed for every load and store. main
        stores it once, before any thread is spawned. thread::spawn makes sure
        a new thread sees everything written before the spawn. So every thread
        sees the right value, and a stronger ordering like SeqCst would add
        nothing. No other data depends on the flag. It was SeqCst before. It
        was changed to Relaxed to match the server.

TODO: Steps 7 to 12. The lab3server and lab3testclient design.
      - Server keeps the listener as Option<TcpListener>, so a server that is
        not open yet has no listener. open prints why a bind failed (for
        example the port is in use) and leaves the server as it was.
      - Nothing joins a connection thread, so each thread reports its own
        errors as WARNING lines with write_error_unchecked!. One bad
        connection never stops the server.
      - The token is one line, read with read_line and trimmed. So a client can
        end it with a newline, or just close its write side. Only the first
        line is used.
      - Unsafe tokens holding "/", "\", "..", or "$" are rejected before
        anything is opened. Most of the unsafe names in the tests name a real
        file, so a server that did not check would send it.
      - Each thread calls shutdown(Shutdown::Both) when it is done, so the
        client sees the end of the file, or sees that nothing is coming.
      - An empty file gets a WARNING, since the client cannot tell it apart
        from a missing file.
      - After each accept, run checks CANCEL_FLAG again, so the wake-up
        connection after "quit" ends the loop instead of being served.
      - A better design would use async and select! on both accept and a
        shutdown signal, so no wake-up connection is needed, and the server
        could wait for running connections before it exits. It needs a crate
        like Tokio, which the lab machines do not have. Plain std threads can
        only block on one thing at a time.
      - The test client shuts down its write side after the token instead of
        sending a newline. That works with a server that reads one line and
        with one that reads to the end. It prints an ERROR line with the reason
        before each error code 2, like the server does.
      - CANCEL_FLAG also uses Ordering::Relaxed. It is the only shared value in
        the server, and no other data is guarded by it. Relaxed still makes sure
        the "quit" store is seen by the accept loop soon. The wake-up connection
        only needs the flag to be seen eventually, and the test client waits
        one second before it connects.

TODO: Steps 13 and 14. get_buffered_reader and reading files from net:
      addresses.
      - Where it lives: the spec says to add get_buffered_reader to
        script_gen.rs. That file was removed in Lab 2, when the Lab 2 spec
        moved grab_trimmed_file_lines to declarations.rs. So get_buffered_reader
        is in declarations.rs, next to the function that uses it.
      - It takes &str, not &String as the spec says, to match
        grab_trimmed_file_lines. &str accepts more callers, and Clippy warns
        about &String parameters.
      - It returns BufReader<Box<dyn Read>>. A local file and a TcpStream are
        different types, and Box<dyn Read> can hold either one. So
        grab_trimmed_file_lines reads both with the same loop.
      - The name is split on ":" with a slice pattern [NET_PREFIX, ip, port,
        file_name_parts @ ..]. The parts after the port are joined back, so a
        file name may contain a colon. Anything else is a local file name.
      - Each failure (bad port, no file name, failed connect or send, failed
        open) prints a whinge WARNING with the reason, then returns error code
        2. The callers still print their usual ERROR line.
      - It sends the file name and then shuts down its write side, the same way
        the test client does.
      - A missing remote file looks the same as an empty one. The server cannot
        send an error back. It just closes the connection, so the client reads
        zero lines. An empty remote file is not an error, so the client treats
        a reply with no bytes as an empty file. A missing remote script or
        configuration file still fails, since those are already errors when
        empty. A missing remote part file gives a character with no lines, and
        the play still runs. With whinge on, the client warns about the missing
        lines. The server prints a WARNING for both a missing file and an empty
        file, so the cause can be found there.
--------------------------------------------------------------------------------
Insights, observations, and questions
--------------------------------------------------------------------------------

TODO: Your insights, observations, and questions (the spec asks for these).
      Some topics from this lab you might use:
      - Arc<Mutex<T>> and interior mutability, and how recite went from
        &mut self to &self.
      - Why Rust needs an extension trait to add lock_checked to Mutex.
      - The default panic message splitting other threads' lines, and the
        panic hook that fixed it.
      - async and select! compared to the wake-up connection.
      - Relaxed vs SeqCst for the two flags.

--------------------------------------------------------------------------------
Extra Credit
--------------------------------------------------------------------------------

TODO: Optional. The spec offers up to 5 points for using channels. Write about
      it here if you do it, or delete this section. One idea from development:
      connection threads send their warnings over a std::sync::mpsc channel to
      one logging thread, which is the only thread that writes to stderr.

================================================================================
SECTION 2: BUILDING AND RUNNING ON THE CEC LINUX LAB MACHINES
================================================================================

1.  Log in to the CEC shell server with your WUSTL Key username, then move to
    a dedicated Linux Lab machine with qlogin:

        ssh <username>@shell.cec.wustl.edu
        qlogin

    The course asks that programs not be compiled on shell.cec.wustl.edu
    itself, since compiles can be computationally intensive. qlogin gives one
    core by default. "qlogin -c 2" asks for two.

2.  Copy the submitted archive to a CEC Linux Lab machine and unpack it:

        unzip lab3.zip
        cd lab3

    The unpacked directory holds this ReadMe.txt, the ai_transcripts directory
    with the exported Generative AI conversations cited in Section 4, and the
    three packages. lab3client also holds the provided Hamlet files, the
    test_inputs directory of hand-made test files, run_tests.sh,
    gen_output.sh, fuzz_test.py, and test_output.txt. lab3server holds its own
    run_tests.sh.

3.  Make the course Rust toolchain available:

        module add rust-2023

    This provides rustc and cargo version 1.71.0. Confirm with:

        rustc --version

4.  Build each package:

        cd lab3client && cargo build && cd ..
        cd lab3server && cargo build && cd ..
        cd lab3testclient && cargo build && cd ..

    Each build completes with no errors and no warnings. The executables are
    written to lab3client/target/debug/lab3client,
    lab3server/target/debug/lab3server, and
    lab3testclient/target/debug/lab3testclient.

5.  Run the client on local files, from the lab3client directory:

        cd lab3client
        cargo run -q <script_file_name> [whinge]

    for example:

        cargo run -q partial_hamlet_act_ii_script.txt
        cargo run -q partial_hamlet_act_ii_script.txt whinge

    The optional second argument must be exactly the word "whinge". It turns on
    warning messages, printed to stderr, about problems the program handled.
    File names inside a script or configuration file are opened relative to
    the directory the program is run from. So the hand-made tests must be run
    from inside test_inputs:

        cd test_inputs
        cargo run -q macbeth_script.txt
        cd ..

6.  Run the server, from the directory whose files it should send. Here it
    runs in the background in lab3client, so it can send the Hamlet files.
    Any free port works in place of 7777:

        ../lab3server/target/debug/lab3server 127.0.0.1:7777 &

    It prints "running on 127.0.0.1:7777" once it is listening.

7.  Ask the server for a file with the test client:

        ../lab3testclient/target/debug/lab3testclient 127.0.0.1:7777 \
            hamlet_ii_1a_config.txt

8.  Run the client with remote files. A file name of the form
    net:IP:PORT:file_name is read from the server instead of the local disk.
    It works for the script file, and for names inside script and
    configuration files:

        cargo run -q net:127.0.0.1:7777:partial_hamlet_act_ii_script.txt

    Here the script file comes from the server, and the configuration and part
    files it names are read locally.

9.  Stop the server with the test client. It sends "quit", waits one second,
    and connects again so the server wakes up and exits:

        ../lab3testclient/target/debug/lab3testclient 127.0.0.1:7777 quit

10. To see the exit code of the last run:

        echo $?

11. To run the unit tests in any package:

        cargo test

12. To run the regression suites described in Section 3:

        cd lab3server && sh run_tests.sh && cd ..
        cd lab3client && sh run_tests.sh && cd ..

    Each one fails if the build prints any warning, runs the unit tests, runs
    the other test cases, prints PASS or FAIL for each, and exits non-zero if
    any case fails. Both start their own servers on free ports and stop them
    when done. They need python3, which the lab machines have.

Note on the package configuration: each Cargo.toml specifies edition = "2021",
and each Cargo.lock is written in lockfile format version 3, both of which the
1.71.0 tools on the lab machines accept.

================================================================================
SECTION 3: DEVELOPMENT AND TESTING
================================================================================

--------------------------------------------------------------------------------
Development stages
--------------------------------------------------------------------------------

TODO: Each stage and how it was checked against Lab 2's output. An outline
      from the commit history:
      1. Step 1: moving the Lab 2 code into lab3client and replacing the hard
         coded 0 and 1 values. All 50 hand-made script runs, with and without
         whinge, gave the same stdout, stderr, and exit code as the Lab 2
         binary.
      2. Step 2: locked output through write_error! and write_message!, and
         error code 3, with the closed pipe tests.
      3. Steps 3 and 4: Arc<Mutex<...>>, lock_checked, and compare_players.
         run_tests.sh stayed fully passing after each step.
      4. Steps 5 and 6: threads, joins, panics, and the panic hook, with the
         new concurrency tests.
      5. Steps 7 to 12: lab3server and lab3testclient, with the server's unit
         tests and run_tests.sh.
      6. Steps 13 and 14: get_buffered_reader and net: names, tested against a
         live server.
      7. Steps 15 to 19: the network tests, the test client and fuzz tests for
         the server, and the final runs on the CEC machines.

--------------------------------------------------------------------------------
File formats used
--------------------------------------------------------------------------------

A script file has one entry per non-blank line. A line that starts with the
token [scene] gives a scene title (the rest of the line). Any other line names
a scene fragment configuration file (its first token).

A configuration file has one line per character, holding two whitespace
delimited tokens: the character's name and the name of that character's part
file.

A part file has one line per spoken line: a usize line number, whitespace, and
then the text of the line.

Any file name, on the command line or inside a script or configuration file,
may have the form net:IP:PORT:file_name. That file is then read from the
lab3server listening at IP:PORT. The file name may itself contain colons. A
name that starts with "net:" but has fewer than four parts is read as a local
file name.

The server's protocol is one request per connection. The client sends a token
and closes its write side, or ends the token with a newline. The server sends
the whole file back and closes the connection, or sends nothing if the token
is not a file it will send.

--------------------------------------------------------------------------------
Testing
--------------------------------------------------------------------------------

TODO: A short summary of your testing approach, in your own words.

Testing was done in these layers:

    1. Running the provided Hamlet files, and every Lab 2 input, after each
       step. The output was compared with Lab 2's, since well formed input
       should give the same output as before.
    2. lab3client/run_tests.sh, a regression suite of 106 cases. Each case
       checks the exit code, the "Error: N" line, and stdout and stderr
       separately, so whinge output must reach stderr and never stdout. One
       case runs cargo test, which holds the 19 unit tests. The cases cover
       local input, a new play with fuzzed versions, write failures,
       concurrency, and net: files read from a live server.
    3. lab3server/run_tests.sh, a suite of 68 cases. It checks the server's
       command line and exit codes, sends it requests from a Python client and
       from lab3testclient, and fuzzes it. One case runs cargo test, which
       holds the server's 13 unit tests.
    4. lab3client/fuzz_test.py, the randomized tester from Lab 2, described
       below.
    5. Running all of the above on a CEC Linux Lab machine. The results are in
       "How to reproduce" below and in lab3client/test_output.txt.

Problems that testing found, and how they were fixed:

  - When several threads panicked at once, Rust's default panic message split
    other threads' ERROR lines in half. The "whole lines" concurrency test found
    it. A panic hook now prints each panic as one locked PANIC line.
  - The first version of lab3testclient hung. It sent the token with no
    newline and never closed its write side, so the server's read_line kept
    waiting. It now shuts down its write side after the token.
  - With 20 clients each asking for a 4 MB file at once, macOS sometimes ran
    out of network buffer space. The server's send failed with "No buffer
    space available (os error 55)". The server did the right thing: it warned
    and closed only that connection. So the test was changed, not the server.
    The many-clients case now uses a 1 MB file, and one client still gets the
    4 MB file.
  - The fuzzer's determinism check (I7) compared stderr exactly between two
    runs. Since steps 5 and 6, threads print their lines in any order, so
    about one in four cases failed. It now compares stderr as a sorted set of
    lines, like run_tests.sh does.
  - On the CEC machines, the server fuzz case first failed with "Binary file
    matches". Some fuzz tokens hold a NUL byte, and the server's WARNING
    repeats the token. GNU grep then treats the log as binary. The checks now
    use grep -a. macOS grep does not do this, which is why testing on the
    lab machines mattered.

--------------------------------------------------------------------------------
Well formed input
--------------------------------------------------------------------------------

These are the Lab 2 inputs. Each must give the same output as in Lab 2.

partial_hamlet_act_ii_script.txt
    The provided script, with hamlet_ii_1a_config.txt, hamlet_ii_1b_config.txt,
    hamlet_ii_2a_config.txt, and their eight part files. Its Scene I output is
    compared against hamlet_act_ii_scene_1.txt (ignoring the trailing space the
    sample puts after each speaker name), and the full output against
    test_inputs/expected_hamlet.txt. Whinge mode reports only "Line 0 is
    missing", and only on stderr.

recurring_script.txt (cast_a, cast_b, and cast_c configurations)
    Three fragments over two scenes. Beta stays on stage across the first two
    fragments, Alpha exits and comes back, and the second scene's title is
    printed only before its first fragment. Compared against
    expected_recurring.txt.

repeat_script.txt
    The same configuration twice in a row. No one exits or enters between the
    two fragments. Compared against expected_repeat.txt.

tie_script.txt (tie_config.txt, tie_amy.txt, tie_bob.txt, tie_cara.txt)
    Amy and Cara both start at line 0, and all three players have a line 7.
    The output must keep configuration order between tied players and part
    file order within one player's lines. Compared against expected_ties.txt.

macbeth_script.txt (macbeth_ii_1_config.txt)
    A second play. Banquo.txt lists its lines out of order, which checks that
    lines are sorted by number. Servant has an empty part file, so Servant
    enters and exits but is never announced as a speaker.

romeo_script.txt (romeo_ii_2a, romeo_ii_2b, and romeo_ii_3a configurations)
    A third play, new for Lab 3: Romeo and Juliet Act II Scenes II and III, in
    three fragments over two scenes. Romeo stays on stage through all three
    fragments, Juliet enters and exits, and Laurence enters in the new scene.
    Line numbers start at 0, so even with whinge it prints no warnings.
    Compared against expected_romeo.txt.

--------------------------------------------------------------------------------
Fuzzed versions of the new play
--------------------------------------------------------------------------------

As the spec suggests, the Romeo and Juliet files were also fuzzed by hand,
with a seeded script, in two ways.

romeo_fuzzed_script.txt
    Every part file is shuffled, so its lines are out of order. The files also
    hold extra tokens after a configuration file name and after a character's
    part file name, one-token configuration lines, part lines whose first
    token is not a usize ("notanumber", "-4", "2.5", and a 30-digit number), a
    part line with only a number, extra spaces and tabs everywhere, blank and
    whitespace-only lines, a bare [scene] line, extra spaces inside a scene
    title, and CRLF endings in Juliet's part file. The recited play must be
    exactly expected_romeo.txt, with or without whinge. Without whinge stderr
    is empty. With whinge there must be exactly 19 WARNING lines, one per bad
    line, and repeated runs must give the same output.

romeo_gaps_script.txt
    The clean lines, shuffled, with lines removed from three part files:
    Romeo's lines 6 to 8, Juliet's line 13, and Laurence's line 2. The recited
    play must be expected_romeo_gaps.txt, which is the clean play minus exactly
    those five lines. Whinge reports "Lines 6 to 8 are missing", "Line 13 is
    missing", and "Line 2 is missing".

All three Romeo and Juliet scripts are also checked by fuzz_test.py's
independent model, and the clean play and the fuzzed script are read from a
live server in the remote file tests.

--------------------------------------------------------------------------------
Badly formed input
--------------------------------------------------------------------------------

The Lab 2 inputs that the program recovers from still exit with code 0 and
recite the play, and in whinge mode warn about what was skipped:
whitespace_script.txt, crlf_script.txt, numeric_script.txt,
bare_scene_script.txt, extra_tokens_script.txt, double_title_script.txt,
fuzz_script.txt, dup_character_script.txt, and gaps_script.txt.

Bad command lines still give error code 1 with the usage message. The Lab 2
script generation failures still give error code 2, each with its own ERROR
line and nothing on stdout: a missing, empty, or blank script, a script with
no configuration files or no title before the first one, a missing, empty, or
junk-only configuration file, "[Scene]" in the wrong case, and a part file
that is missing, a directory, or not UTF-8.

--------------------------------------------------------------------------------
Write failures
--------------------------------------------------------------------------------

Running with stdout or stderr sent to a pipe whose read end is already closed
makes every write to it fail. Each case must give error code 3. Python makes
the pipe, since the shell cannot do it reliably.

  - A recite with stdout closed, and the usage message with stdout closed.
  - A quiet run with stderr closed still recites, since it writes nothing to
    stderr. A whinge run with stderr closed fails.
  - "closed stderr: whinge while preparing stops before recite" still gives
    3, but for a new reason. The failed write now panics a prepare thread, so
    Play returns 2. Then ReturnWrapper cannot write "Error: 2" to the closed
    stderr, so the exit code becomes 3.
  - The server and the test client are checked the same way: a failed usage
    message, startup line, or ERROR line gives 3, and so does the test client
    printing a file to a closed stdout.

--------------------------------------------------------------------------------
Concurrency (steps 5 and 6)
--------------------------------------------------------------------------------

  - Several bad files at once: every bad part file, every bad configuration
    file, and a mix of both must each print an ERROR line.
  - Repeated runs: each case runs 30 times (REPEAT_RUNS). Every run must give
    the same exit code and stdout, and the same set of ERROR and WARNING lines,
    compared after sorting since threads print in any order.
  - Whole lines: every stderr line must be one complete ERROR, WARNING, Error,
    or PANIC line. This found the panic hook problem above.
  - Prepare warnings always come before recite warnings, since every prepare
    thread is joined before recite starts.
  - Parallel copies: 8 copies (PARALLEL_COPIES) of the program run at once on
    the same script, and each copy's stdout must match the expected file.
  - New input files: many_bad_parts_config.txt, many_bad_parts_script.txt,
    many_bad_configs_script.txt, mixed_failures_script.txt, and
    concurrent_whinge_script.txt.

--------------------------------------------------------------------------------
Remote files (steps 13 and 14)
--------------------------------------------------------------------------------

lab3client/run_tests.sh builds lab3server and lab3testclient and starts a
server on a free port, in a folder that holds copies of every test file. A
script makes remote_ copies of the Hamlet and Macbeth scripts and
configuration files, in which every file name is a net: name.

Mixed local and remote files. Each must give exactly the same stdout as the
local run:

  - script, configuration, and part files all remote
  - all remote with whinge, which must also give the same warnings
  - a remote script with local configuration and part files
  - a local script with one remote configuration file
  - a remote file whose name contains a colon
  - the Macbeth play, all remote
  - the Romeo and Juliet play, all remote, and the fuzzed Romeo and Juliet
    script read from the server

Several clients at once: 8 copies of the client read the whole Hamlet play
from one server at the same time, and each must match the local output.

Badly formed net: names. Each gives error code 2, the usual ERROR line, and in
whinge mode a WARNING with the reason:

  - a port that is not a number, and a port out of range
  - no file name after the port, with and without the last colon
  - a port where nothing is listening
  - "net:onlyip", which has too few parts and so is read as a local file
  - without whinge, the ERROR line still prints but no WARNING does

Missing remote files. The server sends nothing back, so these act like empty
files:

  - a missing remote script or configuration file gives error code 2, since
    those are already errors when empty
  - an unsafe remote name (../secret.txt) is rejected by the server and acts
    the same way
  - a missing remote part file still recites with code 0, and the server
    prints a WARNING about it

The group also checks error code 3 with remote files (closed stdout while
reciting a remote play, closed stderr with a whinge warning), and ends by
stopping the server with lab3testclient's "quit".

--------------------------------------------------------------------------------
The server and test client (steps 7 to 12)
--------------------------------------------------------------------------------

lab3server/run_tests.sh starts a real server in a folder of test files and
sends it requests with a small Python client. Each request checks the exact
bytes that come back and the WARNING lines the server prints.

  - Command line: the wrong number of arguments gives 1 and the usage message.
    An address with no port, a port out of range, garbage text, an empty
    address, and a port already in use each give 2 and an ERROR line.
  - Good files come back byte for byte: a small file, one with no newline at
    the end, the Hamlet script, a binary file with every byte value, a 4 MB
    file, and a name with a space in it. An empty file sends nothing, with a
    WARNING.
  - How the name ends: "\r\n", no newline at all, spaces and tabs around it,
    and extra lines after it.
  - A missing file, a folder, an empty request, a blank line, and only
    whitespace each send nothing and print a WARNING. "QUIT" and "quit.txt"
    are file names, not "quit".
  - Unsafe names are rejected: ../secret.txt, sub/inner.txt, sub\inner.txt,
    ./small.txt, an absolute path, "..", "$HOME", and small..txt. Most of these
    name a real file.
  - Clients that hang up early, and 50 clients one after another, 20 at once,
    and 20 at once asking for a 1 MB file.
  - "quit" and the wake-up connection end the server with code 0. A second
    server checks that "  quit \r\n" is trimmed, and that the server keeps
    waiting until the wake-up connection comes.
  - Over the whole run, stdout holds only the startup line, and every stderr
    line is one whole WARNING line.

A third server is driven by the real lab3testclient: its usage message, error
code 2 when nothing is listening or the address is bad, printing a file
exactly, printing nothing for a missing, empty, or unsafe name, adding a
newline to a last line that has none, error code 3 for a closed stdout, and
"quit" stopping the server.

--------------------------------------------------------------------------------
Randomized testing
--------------------------------------------------------------------------------

lab3client/fuzz_test.py is the fuzzer from Lab 2. It builds random script,
configuration, and part files, runs the client on them, and compares the
result against an independent Python model of what the spec requires. It
checks seven invariants: no crash, no hang, stdout matches the model, a failed
run prints "Error: 2" and recites nothing, whinge output only goes to stderr,
the number of WARNING lines matches the model, and two runs give the same
result. For Lab 3, the last check compares stderr as a sorted set of lines,
since threads print in any order. The run is seeded, so it reproduces exactly:

        python3 fuzz_test.py ./target/debug/lab3client 2000 5402

lab3server/run_tests.sh also fuzzes the server with 500 seeded random tokens.
They are built from real file names, unsafe characters, whitespace, and bytes
that are not UTF-8. Every reply must be empty or exactly one of the files, the
server must stay up and keep serving, and every stderr line must be one whole
WARNING line.

--------------------------------------------------------------------------------
How to reproduce
--------------------------------------------------------------------------------

[meek@iht32-1503.sif lab3]$ cd lab3client/
[meek@iht32-1503.sif lab3client]$ cargo build
   Compiling lab3client v0.1.0 (/home/compute/meek/git-cse5402/lab3/lab3client)
    Finished dev [unoptimized + debuginfo] target(s) in 4.07s
[meek@iht32-1503.sif lab3client]$ cd ..
[meek@iht32-1503.sif lab3]$ cd lab3server/
[meek@iht32-1503.sif lab3server]$ cargo build
   Compiling lab3server v0.1.0 (/home/compute/meek/git-cse5402/lab3/lab3server)
    Finished dev [unoptimized + debuginfo] target(s) in 2.24s
[meek@iht32-1503.sif lab3server]$ cd ../lab3testclient/
[meek@iht32-1503.sif lab3testclient]$ cargo build
   Compiling lab3testclient v0.1.0 (/home/compute/meek/git-cse5402/lab3/lab3testclient)
    Finished dev [unoptimized + debuginfo] target(s) in 1.24s

[meek@iht32-1503.sif lab3server]$ sh run_tests.sh
    Finished dev [unoptimized + debuginfo] target(s) in 0.04s
PASS  build has no warnings
PASS  unit tests pass

PASS  no arguments prints usage
PASS  too many arguments prints usage
PASS  address with no port
PASS  port out of range
PASS  not an address
PASS  empty address
PASS  closed stdout: usage message fails
PASS  closed stdout: startup line fails
PASS  closed stderr: open ERROR line fails

PASS  startup line names the address
PASS  address already in use
PASS  small file
PASS  file with no newline at the end
PASS  Hamlet script file
PASS  binary file with every byte value
PASS  large file is sent whole
PASS  empty file sends nothing, with a warning
PASS  file name with a space inside
PASS  quit.txt is a file, not quit
PASS  name ending in \r\n
PASS  name with no newline
PASS  spaces and tabs around the name
PASS  only the first line is used
PASS  missing file
PASS  QUIT is not quit
PASS  folder
PASS  empty request
PASS  blank line
PASS  only whitespace
PASS  ../ reaches outside the folder
PASS  slash into a subfolder
PASS  backslash into a subfolder
PASS  ./ prefix
PASS  absolute path
PASS  parent folder alone
PASS  dollar sign
PASS  two dots inside a name
PASS  client connects and hangs up at once
PASS  client hangs up without reading a large file
PASS  50 clients one after another
PASS  20 clients at once
PASS  20 clients at once ask for a 1 MB file
PASS  quit sends nothing back
PASS  wake-up connection is not served
PASS  server exits after quit and the wake-up
PASS  stdout holds only the startup line
PASS  every stderr line is a whole WARNING

PASS  quit with spaces and \r\n
PASS  server waits for the wake-up after quit
PASS  empty wake-up connection ends the server

PASS  lab3testclient builds with no warnings
PASS  test client: no arguments prints usage
PASS  test client: one argument prints usage
PASS  test client: three arguments print usage
PASS  test client: nothing listening
PASS  test client: not an address
PASS  test client: prints a text file exactly
PASS  test client: missing file prints nothing
PASS  test client: empty file prints nothing
PASS  test client: unsafe name prints nothing
PASS  test client: last line gets a newline
PASS  test client: closed stdout gives code 3
PASS  fuzz: 500 random tokens
PASS  fuzz: server still serves afterwards
PASS  test client: quit prints nothing
PASS  test client: quit stops the server

68 passed, 0 failed

[meek@iht32-1503.sif lab3]$ cd lab3client/ && sh run_tests.sh
   Compiling lab3client v0.1.0 (/home/compute/meek/git-cse5402/lab3/lab3client)
    Finished dev [unoptimized + debuginfo] target(s) in 4.12s
PASS  build has no warnings
PASS  unit tests pass

PASS  no arguments prints usage
PASS  too many arguments prints usage
PASS  unrecognized optional argument
PASS  Hamlet Scene I matches hamlet_act_ii_scene_1.txt
PASS  full Hamlet script matches expected output
PASS  Hamlet whinges about line 0 on stderr
PASS  Hamlet is silent on stderr by default
PASS  characters exit, re-enter, and titles start scenes
PASS  same cast twice in a row stays on stage
PASS  tied line numbers keep config and file order
PASS  tied line numbers whinge as duplicates
PASS  Macbeth: lines out of order are sorted
PASS  Macbeth: silent character enters
PASS  Macbeth: silent character never speaks
PASS  blank lines, tabs and extra spaces
PASS  CRLF script and configuration
PASS  carriage returns are trimmed
PASS  numeric edge cases are recited
PASS  numeric edge cases whinge
PASS  bare [scene] line is skipped
PASS  bare [scene] line whinges
PASS  extra tokens after a config file
PASS  extra tokens whinge
PASS  second [scene] title replaces the first
PASS  replaced [scene] title is never printed
PASS  fuzzed configuration still recites
PASS  fuzzed configuration whinges
PASS  character listed twice still recites
PASS  character listed twice whinges
PASS  duplicate line whinges
PASS  missing lines whinge as a range
PASS  starting at line 0 is not a gap
PASS  missing script file
PASS  empty script file
PASS  script of blank lines
PASS  script with no configuration files
PASS  configuration before any [scene] title
PASS  missing configuration file
PASS  [Scene] is not the [scene] directive
PASS  empty configuration file
PASS  configuration of only malformed lines
PASS  malformed-only configuration whinges
PASS  malformed-only configuration is quiet
PASS  missing part file
PASS  part file is a directory
PASS  part file is not UTF-8
PASS  every bad part file reports an ERROR
PASS  every bad configuration file reports an ERROR
PASS  bad configuration and bad part file both report
PASS  repeated whinge runs give the same output
PASS  repeated quiet runs give the same output
PASS  repeated bad part file runs give the same errors
PASS  repeated mixed failure runs give the same errors
PASS  prepare warnings all come before recite warnings
PASS  parallel copies: recurring script
PASS  parallel copies: Hamlet script
PASS  closed stdout: recite fails
PASS  closed stdout: usage message fails
PASS  closed stderr: quiet run still recites
PASS  closed stderr: whinge fails
PASS  closed stdout: error 2 run never writes stdout
PASS  closed stdout: whinge while preparing reaches stderr
PASS  closed stderr: failed ERROR message wins over 2
PASS  closed stderr: whinge while preparing stops before recite
PASS  closed stderr: whinge while reciting stops recite

PASS  network group: server started on 127.0.0.1:43199
PASS  net: script, configs and parts all remote
PASS  net: all remote with whinge, same warnings
PASS  net: remote script, local configs and parts
PASS  net: local script, one remote config
PASS  net: file name containing a colon
PASS  net: second play, all remote
PASS  net: 8 copies read the whole play at once
PASS  net: port is not a number
PASS  net: port out of range
PASS  net: no file name after the port
PASS  net: empty file name
PASS  net: nothing listening
PASS  net: too few parts is a local name
PASS  net: no whinge, no WARNING
PASS  net: no whinge still gives ERROR
PASS  net: missing remote script is empty
PASS  net: unsafe remote name is sent nothing
PASS  net: missing remote config is empty
PASS  net: missing remote part file still recites
PASS  net: server warns about the missing part file
PASS  net: closed stdout while reciting a remote play
PASS  net: closed stderr with a whinge warning
PASS  net: lab3testclient quit stops the server


91 passed, 0 failed

lab3client/test_output.txt contains captured output from gen_output.sh, run on
the CEC Linux Lab machines. It shows the provided Hamlet script, its whinge
output on stderr alone, the recurring cast script, the Macbeth script, the
fuzzed script with and without whinge mode, several whinge cases, and one
failure of each kind with its exit code. It also shows a remote Macbeth script
read from a live lab3server, bad net: names, a missing remote script,
lab3testclient asking for a file and then sending "quit", and the server's own
output from those runs. It ends with the full client regression suite and a
fuzzer run.

--------------------------------------------------------------------------------
Known limitations
--------------------------------------------------------------------------------

The two Lab 2 limitations still apply. A second line numbered usize::MAX is not
reported as a duplicate in whinge mode, though both lines are still recited in
order. A character listed more than once in a configuration file is kept once
per entry, with a whinge warning about each repeat.

A missing remote file looks the same as an empty one. The server cannot send
an error back. It just closes the connection, so the client reads zero lines.
An empty remote file is not an error, so the client treats a reply with no
bytes as an empty file. A missing remote script or configuration file still
fails, since those are already errors when empty. A missing remote part file
gives a character with no lines, and the play still runs. With whinge on, the
client warns about the missing lines. The server prints a WARNING for both a
missing file and an empty file, so the cause can be found there.

net: names are split on ":", so the address must be an IPv4 address or a host
name. An IPv6 address such as ::1 holds colons and cannot be used.

When the server gets "quit", it stops as soon as the wake-up connection comes.
It does not wait for connections that are still sending a file, so a large
file being sent at that moment can be cut short. The test for "the wake-up
connection is not served" is also weak. Even without the flag check after
accept, the server usually exits before the wake-up connection's thread sends
anything.

lab3testclient prints the reply line by line. It adds a newline to a last line
that has none, turns "\r\n" into "\n", and fails with error code 2 on a reply
that is not valid UTF-8. That is fine for the text files it is meant to show,
but it is not a byte for byte copy.

The server only sends files from the directory it was started in. That is on
purpose, since names holding "/", "\", "..", or "$" are rejected.

================================================================================
SECTION 4: AI USAGE AND CITATIONS
================================================================================

This section documents collaboration with Generative AI as required by the
CSE 5402 Generative AI Use Policy. Claude Code does not support public link
sharing of a conversation, so under the policy's Access Link or Appendix
requirement each interaction is exported in full and included with this
submission, in the ai_transcripts directory.

--------------------------------------------------------------------------------
Citations
--------------------------------------------------------------------------------

[1] Anthropic, November 17, 2026, "Lab 3 setup and locked output," [Generative
    AI chat], Claude Opus 5.5 (Claude Code v2.1.332), exported transcript
    included as Appendix A
    (ai_transcripts/2026-11-17-093000-lab3-setup-and-locked-output.txt).

[2] Anthropic, November 29, 2026, "Lab 3 threads and server," [Generative AI
    chat], Claude Opus 5.5 (Claude Code v2.1.332), exported transcript
    included as Appendix B
    (ai_transcripts/2026-11-29-113145-lab3-threads-and-server.txt).

[3] TODO: Export this chat to ai_transcripts/ and fill in its date, start time,
    Claude Code version, and file name. For example: Anthropic, November 30,
    2026, "Lab 3 network files, testing, and ReadMe," [Generative AI chat],
    Claude Opus 5.5 (Claude Code v2.1.xxx), exported transcript included as
    Appendix C (ai_transcripts/2026-11-30-HHMMSS-lab3-net-testing-readme.txt).

Code carried over from Lab 2 that Claude helped with (run_tests.sh,
fuzz_test.py, gen_output.sh, the test_inputs files, and the unit tests) is
cited in the Lab 2 ReadMe, with its transcripts.

--------------------------------------------------------------------------------
Division of work
--------------------------------------------------------------------------------

TODO: Check this list. Add, remove, or reword anything that is not right.

I wrote the program: the threaded prepare steps in Play and SceneFragment, the
Arc<Mutex<...>> changes and compare_players, the Server struct and its open
and run methods, the server and test client main functions,
get_buffered_reader, and the design decisions recorded in Section 1.

Work Claude contributed, all of it reviewed and accepted by me:

-   Setting up lab3client from the Lab 2 code, and replacing the hard coded 0
    and 1 values with named consts from the Lab 2 grading feedback [1].
-   Replacing println! and eprintln! with locked writes and the new error code
    3, then the write_error! and write_message! macros at my direction,
    including the form that takes a lock the caller already holds [1].
-   Holding one stdout lock across each group of lines in speak, enter_with,
    and exit_with [1].
-   The LockChecked extension trait and switching the call sites to
    lock_checked, at my direction [2].
-   Pulling the sort_by closure out into compare_players with a match, and
    switching it from partial_cmp to cmp [2].
-   Fixes to recite after my changes, and moving the part file ERROR line into
    Player::prepare (report_failed_part_file) [2].
-   The panic hook that prints each panic as one locked PANIC line [2].
-   The lab3server package setup for step 7, and the lab3testclient package
    setup and command line check [2], [3].
-   In the server: the WARNING lines and shutdown at the end of each
    connection thread, the write_error_unchecked! macro, the comments and
    usage message in main, and the empty file WARNING [2], [3].
-   In the test client: the server_error helper that prints an ERROR line with
    the reason, comments, and a variable rename [3].
-   In get_buffered_reader: the NET_PREFIX and NET_SEPARATOR consts, the
    open_failed helper and its whinge warnings, the empty file name check, and
    comments [3].
-   Changing the client's atomic orderings from SeqCst to Relaxed, at my
    direction [3].
-   The tests: the closed pipe and concurrency tests and the net: group in
    lab3client/run_tests.sh, the server's unit tests, lab3server/run_tests.sh
    with its test client and fuzz cases, the net: section of gen_output.sh,
    and the fuzzer's determinism fix [1], [2], [3].
-   Header comments and function summary comments where I asked, based on my
    comment style [1], [2], [3].
-   Drafting the ReadMe template and design notes, and writing the sections
    that are not in my own voice [1], [2], [3].

--------------------------------------------------------------------------------
Key prompts and how the interactions fit the workflow
--------------------------------------------------------------------------------

TODO: Your key prompts and how Claude fit into your workflow, in your own words,
      like Lab 2. Make sure it agrees with the Division of work list above.
