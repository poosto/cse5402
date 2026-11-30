// Preston Meek -- meek@wustl.edu
// Lab 3 -- main.rs
// The entry point for the Lab 3 test client. Connect to a server, send it one token, and
// print what comes back. If the token is "quit", connect once more so the server wakes up
// and stops.

pub mod lab3;

use lab3::declarations::*;
use lab3::return_wrapper::ReturnWrapper;
use std::env;
use std::io::{BufRead, BufReader, Write};
use std::net::{Shutdown, TcpStream};
use std::time::Duration;

// env::args() gives nothing at all when the program is started with an empty
// argument list. The usage message uses this name in that case.
const DEFAULT_PROGRAM_NAME: &str = "lab3testclient";

// After sending "quit", wait this long before the wake-up connection, so the server
// has time to set its quit flag before it accepts again.
const SLEEP_DURATION_SEC: u64 = 1;

// Print an ERROR line saying why talking to the server failed, and return
// ERR_FAILED_TO_REACH_SERVER. If the ERROR line cannot be written, return
// ERR_FAILED_TO_WRITE_OUTPUT instead, like the rest of the program does.
fn server_error(message: String) -> u8 {
    match write_error!("ERROR: {message}") {
        Ok(()) => ERR_FAILED_TO_REACH_SERVER,
        Err(code) => code,
    }
}

// Check the command line, then send the token to the server and print the reply.
// If the command line is wrong, print the usage message and return an error.
// If talking to the server fails, print an ERROR line and return an error.
fn run() -> Result<(), u8> {
    let args = env::args().collect::<Vec<_>>();

    if args.len() != CMD_LINE_ARG_COUNT {
        write_message!(
            "usage: {} <server_address> <token>",
            args.get(ARGS_IDX_PROGRAM_NAME)
                .map(String::as_str)
                .unwrap_or(DEFAULT_PROGRAM_NAME)
        )?;
        return Err(ERR_BADLY_FORMED_COMMAND_LINE);
    }

    let server_address = &args[ARGS_IDX_SERVER_ADDR];
    let token = &args[ARGS_IDX_TOKEN];

    let mut stream = TcpStream::connect(server_address)
        .map_err(|e| server_error(format!("Failed to connect to {server_address} ({e})")))?;

    // Send token
    stream
        .write_all(token.as_bytes())
        .map_err(|e| server_error(format!("Failed to send token to {server_address} ({e})")))?;

    // Shutdown write stream to send EOF to server's reader
    stream
        .shutdown(Shutdown::Write)
        .map_err(|e| server_error(format!("Failed to send token to {server_address} ({e})")))?;

    // Read response from server
    let reader = BufReader::new(stream);
    for line in reader.lines() {
        let line = line.map_err(|e| {
            server_error(format!("Failed to read reply from {server_address} ({e})"))
        })?;
        write_message!("{line}")?;
    }

    // The server is blocked in accept, so after "quit" it only stops once one more
    // connection comes in. Wait, then connect again to wake it up.
    if token == "quit" {
        let duration = Duration::from_secs(SLEEP_DURATION_SEC);
        std::thread::sleep(duration);

        TcpStream::connect(server_address).map_err(|e| {
            server_error(format!(
                "Failed to wake up the server at {server_address} ({e})"
            ))
        })?;
    }

    Ok(())
}

// Run the test client and turn its result into the exit code through ReturnWrapper.
fn main() -> ReturnWrapper {
    ReturnWrapper::new(run())
}
