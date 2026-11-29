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

TODO: Steps 7 to 12. The lab3server and lab3testclient design.

TODO: Steps 13 and 14. get_buffered_reader and reading files from net: addresses.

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

================================================================================
SECTION 4: AI USAGE AND CITATIONS
================================================================================

TODO: APA citations for each AI chat, with transcripts in ai_transcripts/.
