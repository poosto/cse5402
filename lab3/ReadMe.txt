================================================================================
SECTION 1: IDENTIFICATION AND DESIGN
================================================================================

CSE 5402 Fall 2026 Lab 3

Team members:
- Preston Meek: meek@wustl.edu

--------------------------------------------------------------------------------
Summary
--------------------------------------------------------------------------------

The transition from Lab 1 to Lab 2 involved lots of refactoring, encapsulating
data and state in structs rather than relying on free functions. When building
Lab 3, though, the overall structure of the codebase remained largely the same.
However, the codebase was modified to support safe multithreading through
careful consideration of ownership semantics. Additionally, client-server
interactions were introduced. Fundamentally, though, the code behaved
practically the same, and Lab 3 is effectively a superset of Lab 2's behavior.

The program reads a script file. The script file names one or more scene
fragment configuration files, and its [scene] lines give scene titles. Each
configuration file names the characters in that fragment and the part file that
holds each character's numbered lines. The program reads every part file,
recites each fragment's lines in line number order, and announces which
characters enter and exit between fragments. Building off of Lab 2,
configuration and part files are read in parallel using a fork-join model. Each
fragment configuration file is processed on its own thread, and each of those
threads spawns a thread per part file. Additionally, files can be read both
locally and from a remote server.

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
    2. Server::run starts one logger thread, then accepts connections in a
       loop. Each connection is served on its own thread, which reads one line
       and trims it.
    3. An empty token, a token that holds "/", "\", "..", or "$", or a file
       that cannot be opened is reported with a WARNING, and nothing is sent
       back. An empty file also gets a WARNING. Otherwise the whole file is
       sent. Connection threads send their WARNING lines to the logger thread
       over a channel, and the logger prints them. When the thread ends, the
       stream is dropped, which closes the connection.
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

    src/lab3/server.rs          The Server struct, the CANCEL_FLAG static, the
                                logger thread that prints the connection
                                warnings, and the code that serves one
                                connection.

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

The Lab 2 code moved into lab3client/src/lab3. Hard coded 0 and 1 values from
Lab 2 are now named consts (FIRST_FRAGMENT_IDX, NEIGHBOR_FRAGMENT_OFFSET,
FIRST_LINE_IDX, LINE_IDX_STEP, NEIGHBOR_LINE_OFFSET), based on the Lab 2 grading
feedback.

To hedge against the future evolution of this codebase interleaving prints, the
println! and eprintln! macros were replaced with writeln! in order to hold a
lock for longer than a single print statement. This new behavior was wrapped in
two new macros: write_message! for printing and write_error! for errors. A macro
was used instead of a function to allow format strings to be passed in. The
pattern matching nature of macro_rules! made it easy to define these macros in
terms of writeln!. Additionally, macros have "overloading" in the sense that
they can handle different parameter structures. This is not true of regular
functions, as Rust does not support function overloading. Because of this
ability, the macros can be designed to take a lock as a parameter, or in the
simple case, create the lock within the scope of the macro itself. Player::speak
is a non-trivial case where the lock is held for multiple lines to decrease the
overhead of constantly acquiring and releasing the StdoutLock, but it is not
needed for correctness, since recite only runs on the main thread after every
prepare thread is joined. Since writeln! can fail, if write_error! fails when
trying to return an error, error code 3 will override the previous error code.
This is the same for ReturnWrapper::report. In most cases, writes shouldn't fail
as long as the standard output stream is available, so this is a safe
convention. Lastly, write_error_unchecked! was added as a wrapper around
write_error! where the error (if any) is ignored. This is for cases where the
error cannot be handled, such as in the panic hook, right before a panic, or on
the server's logger thread, which is never joined.

To have ergonomic error-handling with the new Arc<Mutex<T>> wrappers added in
Lab 3, the LockChecked extension trait was created in declarations.rs. It adds a
lock_checked method to Mutex that maps a poisoned mutex to error code 4, so call
sites can use ? instead of manually writing lock + map_err. This made
higher-level logic much more ergonomic. It takes advantage of Rust's trait
system to extend existing types, making sure to abide by the orphan rules. This
would not be as straightforward in a language like C++. The compare_players
function uses regular lock() because Ordering::Equal must be returned if either
lock is poisoned.

Because Players and SceneFragments use Arc<Mutex<T>>s now, their recite methods
do not need to take &mut self. They can take &self instead, since Mutex provides
interior mutability. This is true of any method that needed to mutate the
underlying objects in the Vec that were previously not wrapped in an
Arc<Mutex<T>>.

Arc::clone is used to clone the shared handle to each player and scene fragment,
not the player or fragment itself, so each worker thread owns a handle to the
data it operates on. The handle is moved into the thread with a move closure.
Fragments and players are pushed into their vector *before* their thread is
spawned, so ordering is deterministic. sort_by is stable, so players tied on
their first line keep their vector order. If elements were pushed as their
threads completed, ties would effectively become random, since the order would
depend on which thread finished first. All threads are joined before checking
the results. If a single iterator chain joined the threads and checked for
errors, it would bail out on the first error since iterators are lazily
composed. The worker threads panic to return their errors to the join call site.
Previously, Lab 2 stopped at the first bad file, but in this multithreaded
implementation, the presence of a bad file is only known after joining all
results. So, each bad file results in its own error statement.

One interesting issue I ran into was the default panic! implementation
interleaving its output with other threads that panic at the same time. This is
because the default panic hook does *not* hold the stderr lock, and writes its
message in several separate pieces. Each write is thread-safe, but the message
as a whole is *not* atomic, so another thread's output can land between the
pieces. The default behavior is reasonable, though, since a panic should always
be reported, even if another thread is holding the stderr lock and never
releases it. (Rust's stderr lock is reentrant, so the panicking thread itself
could not deadlock on it.) However, for the sake of correctness, a custom panic
hook was installed that uses write_error_unchecked! to print each panic as one
whole line.

WHINGE_MODE was changed to use Ordering::Relaxed for all stores and loads, since
it is not acting as a synchronization primitive for reads/writes (versus
something like an SPSC). Ordering::SeqCst was adding unnecessary overhead,
although in the grand scheme of this program it is negligible. CANCEL_FLAG also
uses relaxed ordering, since again, it isn't acting as a synchronization
primitive.

Initially, the server explicitly shut down both the read and write channels of
its clients' stream. This is not needed, because RAII handles the cleanup when
the thread completes. However, on the client side, explicit shutdowns are
required, since Shutdown::Write sends an EOF to the server to indicate the end
of the token. Otherwise, the server would wait until EOF or \n, neither of which
will be received (which would deadlock if the client was also waiting for the
server's response).

To the client, an empty file and a missing file give the same response (an
empty, closed stream). This is because the protocol only supports a raw file
content response rather than any sort of status indicator. One option would be
to extend the protocol to send a Result-like response. In this case, though, a
missing remote part file is treated as a silent character, the same as an empty
local part file. A missing remote script or configuration file still fails,
since those are already errors when empty.

The OrServerError and the OrOpenFailed extension traits mirror LockChecked as an
ergonomic way to handle errors with minimal boilerplate.

Lastly, to handle the two different BufReader cases at runtime (a File or a
TcpStream), polymorphism is achieved via Box<dyn Read>. A Box must be used
because dyn Read is an unsized type, and a function cannot return an unsized
value directly. A &dyn Read presents lifetime issues: the object must be created
in the function body, so returning a raw reference to it would be a dangling
reference. Slice pattern matching is used to elegantly extract the `net:...`
formatting rules.

--------------------------------------------------------------------------------
Insights, observations, and questions
--------------------------------------------------------------------------------

 - Similar to how I felt about Studio 12, I think the multithreaded design this
   lab uses is overly complex. It can become very difficult to reason about your
   code when you have Arc<Mutex<T>> all over the place. Deadlocks are very easy
   to accidentally cause as well. While Studio 12 had some more complex
   concurrency patterns, I believe the Lab 3 spec could completely remove the
   need for mutexes by using scoped threads, since the fork-join model ensures
   no data is being shared across threads. Using scoped threads gets around the
   limitation of regular threads in that a spawned closure must be 'static, so
   it cannot borrow from the function that spawned it. However, I understand the
   purpose of this lab is to get comfortable with common multithreading
   patterns.
 - In that same vein, I think more structured concurrency would greatly benefit
   the design of this lab. Particularly, async would be extremely useful on the
   server side for processing events. You could select! on any event out of a
   new connection request or a shut-down signal, and handle each outcome
   accordingly in an easy-to-read manner. Also, this would scale much better for
   hundreds or thousands of clients, since OS threads are limited and expensive
   compared to async tasks.
 - It makes a lot of sense that panic! does not grab the stderr lock, and it's
   very neat that you are able to override the default panic hook with custom
   behavior.
 - I find it very interesting that Rust opts to use 'fat pointers' for &dyn T
   (type erasure): one pointer to the underlying data and one to the vtable. In
   C++, any class with a virtual method gets a vtable pointer embedded in the
   object itself. This lets C++ use thin pointers at the cost of every object
   storing an extra pointer. I believe this is part of a fundamental shift in
   the CS world going towards data-oriented design and being more conscious of
   memory usage, since CPUs are scaling far better than memory is.
 - Extension traits are extremely useful for adding functionality to existing
   types. It also fits beautifully with software-design principles in general,
   being able to extend a class without modifying its underlying implementation.
   This is one of the many reasons Rust is becoming my favorite language to
   develop in! :)

--------------------------------------------------------------------------------
Extra Credit
--------------------------------------------------------------------------------

The server sends its connection warnings over a std::sync::mpsc channel.
Server::run starts one logger thread that owns the Receiver. Each connection
thread gets its own clone of the Sender, and sends its WARNING text instead of
writing to stderr itself. The logger takes each message off the channel and
prints it as one line. Its loop ends once every Sender is dropped.

Before, every connection thread that had a warning took the stderr lock and held it during the write
system call. When many clients failed at once, those threads waited in line for
the lock, and each one stalled before it could finish its connection. Now, a
connection thread only puts the message on the channel and moves on. Since std's mpsc channel is built on a lock-free queue, a send is a
short queue operation that never waits for a write to finish. The logger is
the only connection-side thread that takes the stderr lock, so it never has to
wait for another connection thread. Lines also cannot interleave, since one
thread prints them all. The main thread still writes its rare accept failure
directly, so that a failed write there can still be returned as error code 3.

While implementing this, I also thought about using the same MPSC design
for the panic hook. However, this hook has strict lifetime rules and it cannot capture local variables.
To reach a channel, the Sender would have to live in a global static. 
However since Sender is Send but !Sync, it would need a static Mutex around it,
which reintroduces a lock to the system.
A panic while that Mutex is held would poison it,
and the next panic could not be reported. The logger could also have exited or
panicked already, and then the message would be lost. main would also have to
join the logger before exiting, or the last panic messages could be dropped.
A panic message is the one message that must never be lost. The client's
threads are all joined before recite, so the client gains little from a
channel. Writing directly under the stderr lock in the hook is simpler, and it
cannot lose a message.

The server's unit tests check the channel directly. The test keeps the
Receiver in place of the logger, and checks that a missing file sends exactly
one WARNING and a good file sends none.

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

The Lab 2 solution was extended to meet Lab 3's spec by following the directions
of the new spec in order. The key stages are as follows:

    1. Moving the Lab 2 code into lab3client and replacing the hard coded 0 and
       1 values. All 50 script runs, with and without whinge, gave the same
       stdout, stderr, and exit code as the Lab 2 binary.
    2. Locking output through the write_error! and write_message! macros, which
       wrap writeln!.
    3. Wrapping existing Vec elements in Arc<Mutex<T>> and adding the
       lock_checked extension trait functionality. This was regression tested
       against run_tests.sh.
    4. Adding threads, joins, and panics on top of the new synchronization
       primitives to parallelize the script file processing.
    5. Creating lab3server and lab3testclient using TcpListener and TcpStream to
       transmit file contents over TCP.
    6. Creating get_buffered_reader for a type-erased Reader, and testing the
       complete implementation against regression, network, and fuzz tests.
    7. Completing the final tests and runs on the CEC Linux Lab machines.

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
       holds the server's 15 unit tests.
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
    waiting. It now shuts down its write side after the token, which the
    server's read_line treats like a newline.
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
    Finished dev [unoptimized + debuginfo] target(s) in 0.04s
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
PASS  Romeo and Juliet: three fragments over two scenes
PASS  Romeo and Juliet: clean files are quiet with whinge
PASS  fuzzed Romeo and Juliet recites the clean play
PASS  fuzzed Romeo and Juliet with whinge, same stdout
PASS  fuzzed Romeo and Juliet is quiet without whinge
PASS  fuzzed Romeo and Juliet whinges once per bad line
PASS  fuzzed Romeo and Juliet: negative line number
PASS  fuzzed Romeo and Juliet: extra tokens kept
PASS  repeated fuzzed Romeo and Juliet runs give the same output
PASS  Romeo and Juliet with lines removed
PASS  removed lines whinge as one range
PASS  a removed single line whinges
PASS  a removed line in the second scene whinges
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

PASS  network group: server started on 127.0.0.1:35011
PASS  net: script, configs and parts all remote
PASS  net: all remote with whinge, same warnings
PASS  net: remote script, local configs and parts
PASS  net: local script, one remote config
PASS  net: file name containing a colon
PASS  net: second play, all remote
PASS  net: Romeo and Juliet, all remote
PASS  net: fuzzed Romeo and Juliet script is remote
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

106 passed, 0 failed

lab3client/test_output.txt contains captured output from gen_output.sh, run on
the CEC Linux Lab machines. It shows the provided Hamlet script, its whinge
output on stderr alone, the recurring cast script, the Macbeth script, the
fuzzed script with and without whinge mode, the new Romeo and Juliet play
with the stderr of its fuzzed and gaps versions, several whinge cases, and one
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
gives a character with no lines, and the play still runs. The client prints
nothing about it, even in whinge mode, since a character with no lines has no
gaps to report. The server prints a WARNING for both a missing file and an
empty file, so the cause can be found there.

net: names are split on ":", so the address must be an IPv4 address or a host
name. An IPv6 address such as ::1 holds colons and cannot be used.

When the server gets "quit", it stops as soon as the wake-up connection comes.
It does not wait for connections that are still sending a file, so a large
file being sent at that moment can be cut short. The test for "the wake-up
connection is not served" is also weak. Even without the flag check after
accept, the server usually exits before the wake-up connection's thread sends
anything. The logger thread is not joined either, so a warning that is still
on the channel when the server exits can be lost.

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

[3] Anthropic, November 30, 2026, "Lab 3 network files, testing, and ReadMe,"
    [Generative AI chat], Claude Opus 5.5 (Claude Code v2.1.333), exported
    transcript included as Appendix C
    (ai_transcripts/2026-11-30-110000-lab3-net-testing-readme.txt).

Code carried over from Lab 2 that Claude helped with (run_tests.sh,
fuzz_test.py, gen_output.sh, the test_inputs files, and the unit tests) is
cited in the Lab 2 ReadMe, with its transcripts.

--------------------------------------------------------------------------------
Division of work
--------------------------------------------------------------------------------

I wrote the program: the threaded prepare steps in Play and SceneFragment, the
Arc<Mutex<...>> changes and compare_players, the Server struct and its open
and run methods, the server and test client main functions,
get_buffered_reader, and the design decisions recorded in Section 1.

Everything Claude contributed below was designed, reviewed, and accepted by me.
Claude helped speed up the implementation process and resolve syntax errors in
an efficient manner.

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
-   In the server: the WARNING lines in each connection thread, removing the
    explicit shutdown so RAII closes the stream (at my direction), the
    write_error_unchecked! macro, the comments and usage message in main, and
    the empty file WARNING [2], [3].
-   The extra credit mpsc logger thread in the server, its two unit tests, the
    test script changes that wait for its output, and its ReadMe section, at
    my direction [3].
-   In the test client: printing an ERROR line with the reason for each
    failure, then the OrServerError extension trait for it at my direction,
    comments, and a variable rename [3].
-   In get_buffered_reader: the NET_PREFIX and NET_SEPARATOR consts, the
    open_failed helper and its whinge warnings, then the OrOpenFailed extension
    trait for it at my direction, the empty file name check, and comments [3].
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

 -  All of the core implementation for this lab assignment was written by me.
    I used Claude to guide me on what to implement next and to answer
    syntax or behavior questions I had along the way, such as how
    to pattern match on a slice and how to implement a macro properly.
 -  The primary use of Claude was for testing my program and catching any
    edge cases or bugs. Claude is particularly great at scanning the details
    of an assignment (i.e., the Lab 3 instructions), finding inconsistencies,
    developing test cases based on the requirements, discovering strange
    edge cases, etc. I found AI to be extremely useful for this, and the
    vast majority of my key prompts centered around this philosophy.
 -  I followed the same approach for Lab 3 that I did for the previous labs:
    I went through the spec step-by-step and did my best at implementing
    what was laid out. I would then discuss with Claude if there were issues
    with my approach, ways to improve it, etc. This allowed me to move at a
    reasonable pace and catch tricky errors while still gaining a fundamental
    grasp of Rust as a whole.
 -  Claude is great at generating boilerplate, which was especially
    nice for this lab, since there were 3 different Rust projects that had
    somewhat similar structures.
 -  I like using Claude/LLMs as better search engines that can give me
    direct answers and specific feedback. I engineered my prompts such that
    I could probe further and learn more about the intricacies of Rust,
    like how &dyn T is actually implemented compared to inheritance in C++.
 -  Lastly, Claude was very helpful in creating the write-up: text
    formatting, generating a ReadMe.txt template, filling in the obvious parts,
    leaving blank sections for my own design decisions that I needed to write,
    fixing grammar, making sure I completed all required sections of the
    write-up, etc. This made the assignment far more enjoyable as I was
    able to focus on the code and have Claude help with documentation and
    testing.
