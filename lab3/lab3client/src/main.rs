// Preston Meek -- meek@wustl.edu
// Lab 3 -- main.rs
// The entry point for the Lab 3 program. Read the command line, prepare the play
// from the script file, and recite it. Return a different exit code for each kind of failure.

pub mod lab3;

use lab3::{declarations::*, play::Play, return_wrapper::ReturnWrapper};
use std::{env, panic, sync::atomic::Ordering};

// The text a user supplies as the optional third argument to turn on complaints
// about problems the program handles rather than failing on.
const WHINGE_ARG: &str = "whinge";

// env::args() yields nothing at all when the program is started with an empty
// argument vector, so the usage message falls back to this rather than indexing
// a position that may not exist.
const FALLBACK_PROGRAM_NAME: &str = "lab3client";

// Printed by the panic hook if a panic carries a message that is not text.
const UNKNOWN_PANIC_MESSAGE: &str = "unknown panic";

// Print how to run the program. Return an error if the message cannot be written.
fn usage(program_name: &str) -> Result<(), u8> {
    write_message!("usage: {} <script_file_name> [whinge]", program_name)
}

// Check the command line arguments. Store the script file name, and turn on whinge mode
// if "whinge" is given. If the arguments are wrong, print the usage message and return an error.
fn parse_args(script_file_name: &mut String) -> Result<(), u8> {
    let mut args = Vec::<String>::new();

    for arg in env::args() {
        args.push(arg);
    }

    let program_name = args
        .get(ARGS_IDX_PROGRAM_NAME)
        .map(String::as_str)
        .unwrap_or(FALLBACK_PROGRAM_NAME);

    // if too few or too many args
    if args.len() < MIN_COMMAND_LINE_ARGS || args.len() > MAX_COMMAND_LINE_ARGS {
        usage(program_name)?;
        return Err(ERR_BADLY_FORMED_COMMAND_LINE);
    }

    // if the optional arg is provided and it is NOT "whinge"
    if args.len() == MAX_COMMAND_LINE_ARGS && args[ARGS_IDX_WHINGE_MODE] != WHINGE_ARG {
        usage(program_name)?;
        return Err(ERR_BADLY_FORMED_COMMAND_LINE);
    }

    script_file_name.clone_from(&args[ARGS_IDX_SCRIPT_FILE]);

    // if "whinge" is provided (arg is already validated above)
    if args.len() == MAX_COMMAND_LINE_ARGS {
        debug_assert!(args[ARGS_IDX_WHINGE_MODE] == WHINGE_ARG);
        WHINGE_MODE.store(true, Ordering::SeqCst);
    }

    Ok(())
}

// Do the program's main work. Parse the arguments, prepare the play, and recite it.
// Return the first error code that comes up, otherwise an empty Ok.
fn run() -> Result<(), u8> {
    let mut script_file_name = String::new();

    parse_args(&mut script_file_name)?;

    let mut play = Play::new();

    play.prepare(&script_file_name)?;
    play.recite()?;

    Ok(())
}

// Replace Rust's default panic message with one PANIC line written under the stderr lock.
// The default message is written in pieces without the lock, so when several threads
// panic at once it can split another thread's ERROR line in half. This mimics our write_error!
// and write_message! macros that hold the lock.
fn install_panic_hook() {
    panic::set_hook(Box::new(|info: &panic::PanicInfo<'_>| {
        // The message passed to panic! is stored as the payload. panic!("text") stores
        // a &str, and panic! with format arguments stores a String.
        let payload = info.payload();

        // Try downcasting to &str first, and if that fails, downcast to String
        // This should never fail because our panic payloads are only &str or String
        let message = payload
            .downcast_ref::<&str>()
            .copied()
            .or_else(|| payload.downcast_ref::<String>().map(String::as_str))
            .unwrap_or(UNKNOWN_PANIC_MESSAGE);

        // A panic hook cannot report an error, and the thread is already panicking,
        // so the result of the write is ignored.
        let _ = write_error!("PANIC: {}", message);
    }));
}

// Run the program and turn its result into the exit code through ReturnWrapper.
fn main() -> ReturnWrapper {
    install_panic_hook();
    ReturnWrapper::new(run())
}
