// Preston Meek -- meek@wustl.edu
// Lab 3 -- main.rs
// The entry point for the Lab 3 server. Read the listening address from the command line,
// open the server on it, and serve files until a client sends "quit".

pub mod lab3;

use lab3::return_wrapper::ReturnWrapper;

// TODO: step 11. Check the command line, then open and run the server.
// Run the server and turn its result into the exit code through ReturnWrapper.
fn main() -> ReturnWrapper {
    ReturnWrapper::new(Ok(()))
}
