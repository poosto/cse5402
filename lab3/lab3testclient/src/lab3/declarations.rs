// Preston Meek -- meek@wustl.edu
// Lab 3 -- declarations.rs
// Define utility constants and macros that are used by more than one module of the test client.
// These are copied from the server's declarations.rs, keeping only what the test client needs.

// The command line must have exactly 3 arguments: the program name, the server's
// address, and the token to send
pub const CMD_LINE_ARG_COUNT: usize = 3;

// Where each argument is in the command line
pub const ARGS_IDX_PROGRAM_NAME: usize = 0;
pub const ARGS_IDX_SERVER_ADDR: usize = 1;
pub const ARGS_IDX_TOKEN: usize = 2;

// Error code 1: CLI input is malformed
pub const ERR_BADLY_FORMED_COMMAND_LINE: u8 = 1;

// Error code 2: Talking to the server failed.
// For example, the address is malformed, nothing is listening there, or the
// connection broke while sending the token or reading the reply.
pub const ERR_FAILED_TO_REACH_SERVER: u8 = 2;

// Error code 3: Writing to standard output or standard error failed.
// For example, the output was piped to a program that already closed.
pub const ERR_FAILED_TO_WRITE_OUTPUT: u8 = 3;

// Write a line to standard error, the same way eprintln! does, but with stderr locked.
// If the write fails, turn the error into ERR_FAILED_TO_WRITE_OUTPUT.
// The caller decides what to do with the Result, usually by adding ?.
//
// There are two ways to call it:
//   write_error!(lock, "format", args) writes to a stderr lock the caller already holds.
//     Use this to keep several lines together while other threads wait.
//     The lock must be a mutable variable holding a StderrLock.
//     write_error!(lock) with no format string writes an empty line.
//   write_error!("format", args) locks stderr just for this one line.
macro_rules! write_error {
    // A lock is passed in. A format string is never an identifier, so a normal
    // call never matches this rule by mistake.
    ($lock:ident $(, $($arg:tt)*)?) => {{
        use std::io::Write;
        // The type here makes sure the lock is for stderr and not stdout
        let stderr_lock: &mut std::io::StderrLock = &mut $lock;
        writeln!(stderr_lock $(, $($arg)*)?)
            .map_err(|_| $crate::lab3::declarations::ERR_FAILED_TO_WRITE_OUTPUT)
    }};
    // No lock is passed in, so take one and hand it to the rule above
    ($($arg:tt)*) => {{
        let mut stderr_lock = std::io::stderr().lock();
        $crate::lab3::declarations::write_error!(stderr_lock, $($arg)*)
    }};
}

// Write a line to standard output, the same way println! does, but with stdout locked.
// If the write fails, turn the error into ERR_FAILED_TO_WRITE_OUTPUT.
// The caller decides what to do with the Result, usually by adding ?.
//
// There are two ways to call it:
//   write_message!(lock, "format", args) writes to a stdout lock the caller already holds.
//     Use this to keep several lines together while other threads wait.
//     The lock must be a mutable variable holding a StdoutLock.
//     write_message!(lock) with no format string writes an empty line.
//   write_message!("format", args) locks stdout just for this one line.
// Like println!, write_message!() with no arguments writes an empty line.
macro_rules! write_message {
    // A lock is passed in. A format string is never an identifier, so a normal
    // call never matches this rule by mistake.
    ($lock:ident $(, $($arg:tt)*)?) => {{
        use std::io::Write;
        // The type here makes sure the lock is for stdout and not stderr
        let stdout_lock: &mut std::io::StdoutLock = &mut $lock;
        writeln!(stdout_lock $(, $($arg)*)?)
            .map_err(|_| $crate::lab3::declarations::ERR_FAILED_TO_WRITE_OUTPUT)
    }};
    // No lock is passed in, so take one and hand it to the rule above
    ($($arg:tt)*) => {{
        let mut stdout_lock = std::io::stdout().lock();
        $crate::lab3::declarations::write_message!(stdout_lock, $($arg)*)
    }};
}

// Let other modules use write_error! and write_message! through a normal use statement.
pub(crate) use write_error;
pub(crate) use write_message;

// Adds or_server_error to io::Result, so every step of talking to the server
// reports a failure the same way. Rust cannot add a method to std's Result
// directly, so it comes from this trait.
pub trait OrServerError<T> {
    // Return the value if there is one. Otherwise print an ERROR line made of the
    // description and the io error, and return ERR_FAILED_TO_REACH_SERVER.
    fn or_server_error<F: FnOnce() -> String>(self, describe: F) -> Result<T, u8>;
}

impl<T> OrServerError<T> for std::io::Result<T> {
    // The description is only built if there is an error, so the success path does
    // no formatting. If the ERROR line cannot be written, return
    // ERR_FAILED_TO_WRITE_OUTPUT instead, like the rest of the program does.
    fn or_server_error<F: FnOnce() -> String>(self, describe: F) -> Result<T, u8> {
        self.map_err(|e| match write_error!("ERROR: {} ({e})", describe()) {
            Ok(()) => ERR_FAILED_TO_REACH_SERVER,
            Err(code) => code,
        })
    }
}
