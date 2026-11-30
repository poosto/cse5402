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

// A file name that starts with this, as in net:IP:PORT:file_name, is read from a
// server instead of from the local disk
pub const NET_PREFIX: &str = "net";

// Separates the parts of a net:IP:PORT:file_name name
pub const NET_SEPARATOR: &str = ":";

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
    match get_buffered_reader(file_name) {
        // get_buffered_reader already printed a warning saying why
        Err(error_code) => Err(error_code),
        Ok(mut reader) => {
            let mut line = String::new();

            loop {
                line.clear();

                match reader.read_line(&mut line) {
                    Err(e) => {
                        if WHINGE_MODE.load(Ordering::Relaxed) {
                            write_error!(
                                "WARNING: Failed to read a line from file {} ({})",
                                file_name,
                                e
                            )?;
                        }

                        return Err(ERR_FAILED_TO_GENERATE_SCRIPT);
                    }
                    Ok(BYTES_READ_AT_EOF) => return Ok(()),
                    Ok(_) => file_lines.push(line.trim().to_string()),
                }
            }
        }
    }
}

// Print a whinge warning saying why a file could not be opened, if whinge mode is on.
// Return ERR_FAILED_TO_GENERATE_SCRIPT, or ERR_FAILED_TO_WRITE_OUTPUT if the warning
// cannot be written, like the rest of the program does.
fn open_failed(message: String) -> u8 {
    if WHINGE_MODE.load(Ordering::Relaxed) && write_error!("WARNING: {message}").is_err() {
        return ERR_FAILED_TO_WRITE_OUTPUT;
    }

    ERR_FAILED_TO_GENERATE_SCRIPT
}

// Adds or_open_failed to Result, so every step of opening a file reports a failure
// the same way. Rust cannot add a method to std's Result directly, so it comes from
// this trait. It works for any error that can be printed, such as the io::Error from
// a connect and the ParseIntError from a bad port.
pub trait OrOpenFailed<T> {
    // Return the value if there is one. Otherwise print a whinge warning made of the
    // description and the error, and return ERR_FAILED_TO_GENERATE_SCRIPT.
    fn or_open_failed<F: FnOnce() -> String>(self, describe: F) -> Result<T, u8>;
}

impl<T, E: std::fmt::Display> OrOpenFailed<T> for Result<T, E> {
    // The description is only built if there is an error, so the success path does
    // no formatting. open_failed decides whether to print and which code to return.
    fn or_open_failed<F: FnOnce() -> String>(self, describe: F) -> Result<T, u8> {
        self.map_err(|e| open_failed(format!("{} ({e})", describe())))
    }
}

// Open a file and return a buffered reader for it. A name of the form
// net:IP:PORT:file_name asks the server at IP:PORT for file_name, and the reader reads
// the server's reply. Any other name is a local file. The file name may itself contain
// colons, so the parts after the port are joined back together. If the file cannot be
// opened, print a whinge warning and return an error.
pub fn get_buffered_reader(path: &str) -> Result<BufReader<Box<dyn Read>>, u8> {
    match path.split(NET_SEPARATOR).collect::<Vec<_>>().as_slice() {
        [NET_PREFIX, ip, port, file_name_parts @ ..] => {
            let port = port
                .parse::<u16>()
                .or_open_failed(|| format!("Bad port {port} in {path}"))?;

            let file_name = file_name_parts.join(NET_SEPARATOR);
            if file_name.is_empty() {
                return Err(open_failed(format!(
                    "No file name after the port in {path}"
                )));
            }

            let mut stream = TcpStream::connect((*ip, port))
                .or_open_failed(|| format!("Failed to connect to {ip}:{port} for {path}"))?;

            // Send the file name, then close our write side. The server's read_line then
            // sees the end of the stream and knows the whole name has arrived.
            stream
                .write_all(file_name.as_bytes())
                .and_then(|_| stream.shutdown(Shutdown::Write))
                .or_open_failed(|| {
                    format!("Failed to send file name {file_name} to {ip}:{port}")
                })?;

            Ok(BufReader::new(Box::new(stream)))
        }
        _ => {
            let file = File::open(path).or_open_failed(|| format!("Failed to open file {path}"))?;
            Ok(BufReader::new(Box::new(file)))
        }
    }
}
