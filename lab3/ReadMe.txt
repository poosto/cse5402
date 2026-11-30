================================================================================
SECTION 1: IDENTIFICATION AND DESIGN
================================================================================

CSE 5402 Fall 2026 Lab 3

Team members:
- Preston Meek: meek@wustl.edu

--------------------------------------------------------------------------------
Summary
--------------------------------------------------------------------------------

TODO: Overview of the three packages (lab3client, lab3server, lab3testclient)
      and how they fit together.

--------------------------------------------------------------------------------
Design decisions
--------------------------------------------------------------------------------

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
      - CANCEL_FLAG also uses Ordering::Relaxed. It is the only shared value in
        the server, and no other data is guarded by it. Relaxed still makes sure
        the "quit" store is seen by the accept loop soon. The wake-up connection
        only needs the flag to be seen eventually, and the test client waits
        one second before it connects.

TODO: Steps 13 and 14. get_buffered_reader and reading files from net: addresses.
      - Where it lives: the spec says to add get_buffered_reader to
        script_gen.rs. That file was removed in Lab 2, when the Lab 2 spec
        moved grab_trimmed_file_lines to declarations.rs. So get_buffered_reader
        is in declarations.rs, next to the function that uses it.
      - A missing remote file looks the same as an empty one. The server cannot
        send an error back. It just closes the connection, so the client reads
        zero lines. An empty remote file is not an error, so the client treats
        a reply with no bytes as an empty file. A missing remote script or
        configuration file still fails, since those are already errors when
        empty. A missing remote part file gives a character with no lines, and
        the play still runs. With whinge on, the client warns about the missing
        lines. The server prints a WARNING for both a missing file and an empty
        file, so the cause can be found there.

TODO: Exit codes. List all of them, now including 3 and 4.
      - 4 (ERR_FAILED_TO_LOCK): a mutex could not be locked. This happens if
        a thread panicked while holding the lock, so the mutex is poisoned.
        Play returns it when it cannot lock a scene fragment.

================================================================================
SECTION 2: BUILDING AND RUNNING ON THE CEC LINUX LAB MACHINES
================================================================================

TODO: How to unpack, build, and run each package on the Linux Lab machines,
      using module add rust-2023.

================================================================================
SECTION 3: DEVELOPMENT AND TESTING
================================================================================

--------------------------------------------------------------------------------
Development stages
--------------------------------------------------------------------------------

TODO: Each refactoring stage and how it was checked against Lab 2's output.

--------------------------------------------------------------------------------
Testing
--------------------------------------------------------------------------------

TODO: Well formed input, badly formed input, fuzzed input, mixed local and
      remote files, and several clients at once (steps 15 to 19).

TODO: Write failure tests. Running with stderr sent to a closed pipe gives exit
      code 3.
      - "closed stderr: whinge while preparing stops before recite" still gives
        3, but for a new reason. The failed write now panics a prepare thread,
        so Play returns 2. Then ReturnWrapper cannot write "Error: 2" to the
        closed stderr, so the exit code becomes 3.

TODO: Concurrency tests in run_tests.sh (steps 5 and 6).
      - Several bad files at once: every bad part file, every bad
        configuration file, and a mix of both must each print an ERROR line.
      - Repeated runs: each case runs 30 times (REPEAT_RUNS). Every run must
        give the same exit code and stdout, and the same set of ERROR and
        WARNING lines, compared after sorting since threads print in any order.
      - Whole lines: every stderr line must be one complete ERROR, WARNING,
        Error or PANIC line. This found the panic hook problem above.
      - Prepare warnings always come before recite warnings, since every
        prepare thread is joined before recite starts.
      - Parallel copies: 8 copies (PARALLEL_COPIES) of the program run at once
        on the same script, and each copy's stdout must match the expected file.
      - New input files: many_bad_parts_config.txt, many_bad_parts_script.txt,
        many_bad_configs_script.txt, mixed_failures_script.txt, and
        concurrent_whinge_script.txt.

================================================================================
SECTION 4: AI USAGE AND CITATIONS
================================================================================

TODO: APA citations for each AI chat, with transcripts in ai_transcripts/.
