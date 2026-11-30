// Preston Meek -- meek@wustl.edu
// Lab 3 -- declarations.rs
// Define utility constants, statics, and functions that are used by more than one module.
// This allows for clean reuse and modularity.

use std::fs::File;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Shutdown, TcpStream};
use std::sync::atomic::AtomicBool;
use std::sync::atomic::Ordering;
use std::sync::Mutex;
use std::sync::MutexGuard;

pub const MIN_COMMAND_LINE_ARGS: usize = 2;
pub const MAX_COMMAND_LINE_ARGS: usize = 3;

pub const ARGS_IDX_PROGRAM_NAME: usize = 0;
pub const ARGS_IDX_SCRIPT_FILE: usize = 1;
pub const ARGS_IDX_WHINGE_MODE: usize = 2;

// Error code 1: CLI input is malformed
pub const ERR_BADLY_FORMED_COMMAND_LINE: u8 = 1;

// Error code 2: CLI input is valid, but the script could not be generated.
// For example, a file could not be opened or read, or its content is malformed.
pub const ERR_FAILED_TO_GENERATE_SCRIPT: u8 = 2;

// Error code 3: Writing to standard output or standard error failed.
// For example, the output was piped to a program that already closed.
pub const ERR_FAILED_TO_WRITE_OUTPUT: u8 = 3;

// Error code 4: A mutex could not be locked.
// For example, a thread panicked while holding the lock, so the mutex is poisoned.
pub const ERR_FAILED_TO_LOCK: u8 = 4;

// read_line reports zero bytes read only at end of file
pub const BYTES_READ_AT_EOF: usize = 0;

pub static WHINGE_MODE: AtomicBool = AtomicBool::new(false);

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

// Write a line to standard error with write_error!, but ignore whether the write worked.
// Use this only where a failed write cannot be reported anywhere. For example, in a panic
// hook, or in a thread that nothing joins. Everywhere else, use write_error! with ? so a
// failed write becomes ERR_FAILED_TO_WRITE_OUTPUT. Takes the same arguments as write_error!.
macro_rules! write_error_unchecked {
    ($($arg:tt)*) => {{
        let _ = $crate::lab3::declarations::write_error!($($arg)*);
    }};
}

// Let other modules use write_error!, write_error_unchecked!, and write_message! through a
// normal use statement.
pub(crate) use write_error;
pub(crate) use write_error_unchecked;
pub(crate) use write_message;

// Adds lock_checked to Mutex, so every caller handles a failed lock the same way.
// Arc<Mutex<T>> gets it too, because a method call on an Arc reaches the Mutex inside.
pub trait LockChecked<T> {
    // Lock and return the guard, or return ERR_FAILED_TO_LOCK if the lock fails.
    fn lock_checked(&self) -> Result<MutexGuard<'_, T>, u8>;
}

impl<T> LockChecked<T> for Mutex<T> {
    // Lock the mutex and return its guard.
    // If the mutex is poisoned, return ERR_FAILED_TO_LOCK instead.
    fn lock_checked(&self) -> Result<MutexGuard<'_, T>, u8> {
        self.lock().map_err(|_| ERR_FAILED_TO_LOCK)
    }
}

// Given a file name, output to a vector of Strings where each String is a trimmed line in that file.
// Return an error code if this operation fails, otherwise an empty Ok.
pub fn grab_trimmed_file_lines(file_name: &str, file_lines: &mut Vec<String>) -> Result<(), u8> {
    match File::open(file_name) {
        Err(e) => {
            if WHINGE_MODE.load(Ordering::SeqCst) {
                write_error!("WARNING: Failed to open file {} ({})", file_name, e)?;
            }

            Err(ERR_FAILED_TO_GENERATE_SCRIPT)
        }
        Ok(file) => {
            let mut buf = BufReader::new(file);
            let mut file_line = String::new();

            loop {
                file_line.clear();

                match buf.read_line(&mut file_line) {
                    Err(e) => {
                        if WHINGE_MODE.load(Ordering::SeqCst) {
                            write_error!(
                                "WARNING: Failed to read a line from file {} ({})",
                                file_name,
                                e
                            )?;
                        }

                        return Err(ERR_FAILED_TO_GENERATE_SCRIPT);
                    }
                    Ok(BYTES_READ_AT_EOF) => return Ok(()),
                    Ok(_) => file_lines.push(file_line.trim().to_string()),
                }
            }
        }
    }
}

pub fn get_buffered_reader(path: &str) -> Result<BufReader<Box<dyn Read>>, u8> {
    match path.trim().split(":").collect::<Vec<_>>().as_slice() {
        ["net", ip, port, path @ ..] => {
            let port = port
                .parse::<u16>()
                .map_err(|_| ERR_FAILED_TO_GENERATE_SCRIPT)?;

            let mut stream =
                TcpStream::connect((*ip, port)).map_err(|_| ERR_FAILED_TO_GENERATE_SCRIPT)?;

            // Send the file over the stream, then EOF
            let path = path.join(":");
            stream
                .write_all(path.as_bytes())
                .map_err(|_| ERR_FAILED_TO_GENERATE_SCRIPT)?;
            stream
                .shutdown(Shutdown::Write)
                .map_err(|_| ERR_FAILED_TO_GENERATE_SCRIPT)?;

            Ok(BufReader::new(Box::new(stream)))
        }
        _ => {
            let file = File::open(path).map_err(|_| ERR_FAILED_TO_GENERATE_SCRIPT)?;
            Ok(BufReader::new(Box::new(file)))
        }
    }
}
