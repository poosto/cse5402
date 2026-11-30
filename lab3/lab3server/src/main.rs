// Preston Meek -- meek@wustl.edu
// Lab 3 -- main.rs
// The entry point for the Lab 3 server. Read the listening address from the command line,
// open the server on it, and serve files until a client sends "quit".

pub mod lab3;

use lab3::declarations::*;
use lab3::return_wrapper::ReturnWrapper;
use lab3::server::Server;
use std::env;

// env::args() gives nothing at all when the program is started with an empty
// argument list. The usage message uses this name in that case.
const DEFAULT_PROGRAM_NAME: &str = "lab3server";

// Check the command line, then open the server on the given address and serve files
// until a client sends "quit". If the command line is wrong, print the usage message
// and return an error. Return any error from opening or running the server.
fn run() -> Result<(), u8> {
    let args = env::args().collect::<Vec<_>>();

    if args.len() != CMD_LINE_ARG_COUNT {
        write_message!(
            "usage: {} <listening_address>",
            args.get(ARGS_IDX_PROGRAM_NAME)
                .map(String::as_str)
                .unwrap_or(DEFAULT_PROGRAM_NAME)
        )?;
        return Err(ERR_BADLY_FORMED_COMMAND_LINE);
    }

    let program_name = &args[ARGS_IDX_PROGRAM_NAME];
    let listening_address = &args[ARGS_IDX_LISTEN_ADDR];

    let mut server = Server::new();

    server.open(listening_address)?;
    write_message!("{} running on {}", program_name, listening_address)?;

    server.run()
}

// Run the server and turn its result into the exit code through ReturnWrapper.
fn main() -> ReturnWrapper {
    ReturnWrapper::new(run())
}
