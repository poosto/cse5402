// Preston Meek -- meek@wustl.edu
// Lab 3 -- server.rs
// Define the Server struct. A server listens on an address, and for each connection it
// reads one file name and sends that file's contents back.

use super::declarations::{write_error, write_error_unchecked, ERR_FAILED_TO_OPEN_SERVER};
use std::fs::File;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Sender};

// A token containing any of these could name a file outside the current directory,
// so it is rejected without opening anything.
const DANGEROUS_SUBSTRINGS: &[&str] = &["\\", "/", "..", "$"];

// Set to true when a client sends "quit", so the server stops accepting connections.
// Every connection thread must be able to set it, so it is a static atomic and not a field.
static CANCEL_FLAG: AtomicBool = AtomicBool::new(false);

// Send one WARNING line to the logger thread, which prints it to stderr.
// send only fails if the logger thread is gone, and then there is nowhere left to
// report the warning, so the result is ignored.
fn log_warning(log: &Sender<String>, message: String) {
    let _ = log.send(message);
}

// Start the logger thread and return the Sender that connection threads use to reach
// it. The logger is the only thread that prints connection warnings. It receives each
// message from the channel and writes it as one line. The loop ends once every Sender
// is dropped. Nothing joins the logger, the same as the connection threads, so a
// failed write cannot be reported anywhere and is ignored.
fn spawn_logger() -> Sender<String> {
    let (log, messages) = mpsc::channel::<String>();

    std::thread::spawn(move || {
        for message in messages {
            write_error_unchecked!("{message}");
        }
    });

    log
}

// A server that is either closed (no listener yet) or open and listening on an address.
// Clippy suggests Default when new takes no parameters (new_without_default)
#[derive(Default)]
pub struct Server {
    listener: Option<TcpListener>,
    // A copy of the address the server listens on, kept mainly for error and debug messages
    listening_addr: String,
}

impl Server {
    // Create a server that is not open yet. Option defaults to None and String to empty.
    pub fn new() -> Self {
        Self::default()
    }

    // Return true if the server has a listener, so it is open.
    pub fn is_open(&self) -> bool {
        self.listener.is_some()
    }

    // Start listening on the given address, and keep a copy of the address.
    // If the address cannot be bound, print why and return ERR_FAILED_TO_OPEN_SERVER.
    // A failed open leaves the server as it was.
    pub fn open(&mut self, addr: &str) -> Result<(), u8> {
        match TcpListener::bind(addr) {
            Ok(listener) => {
                self.listener = Some(listener);
                self.listening_addr = addr.to_string();
                Ok(())
            }
            Err(e) => {
                write_error!("ERROR: Failed to open server on {addr} ({e})")?;
                Err(ERR_FAILED_TO_OPEN_SERVER)
            }
        }
    }

    // Accept connections and handle each one on its own thread, until a client sends
    // "quit" or the server has no listener. Connection threads send their warnings to
    // one logger thread over a channel, instead of each one locking stderr. A failed
    // accept only prints a warning, so one bad connection does not stop the server.
    // That warning is written here directly, so a failed write can still be returned
    // as an error.
    pub fn run(&self) -> Result<(), u8> {
        let log = spawn_logger();

        while !CANCEL_FLAG.load(Ordering::Relaxed) {
            let Some(ref listener) = self.listener else {
                break;
            };

            match listener.accept() {
                Err(e) => {
                    // A single bad connection shouldn't break our server,
                    // so print a warning rather than return an error
                    // (unless the write itself fails, in which case return)
                    write_error!(
                        "WARNING: Failed to accept connection at {} ({})",
                        self.listening_addr,
                        e
                    )?;
                }
                Ok((stream, addr)) => {
                    // If a client set the quit flag then reconnects to break us out of the
                    // accept loop, we should break instead of continuing.
                    if CANCEL_FLAG.load(Ordering::Relaxed) {
                        break;
                    }

                    // Answer the connection on its own thread. The stream is moved into
                    // the thread and dropped when the thread ends, which closes the
                    // connection, so the client sees the end of the file it asked for,
                    // or sees that nothing is coming. Nothing joins this thread, so it
                    // sends its errors to the logger as warnings, using its own clone
                    // of the Sender.
                    let log = log.clone();
                    std::thread::spawn(move || {
                        if let Err(e) = Self::serve_connection(&stream, addr, &log) {
                            log_warning(
                                &log,
                                format!("WARNING: Connection from {addr} failed ({e})"),
                            );
                        }
                    });
                }
            }
        }

        Ok(())
    }

    // Read one token from the connection and act on it. "quit" sets CANCEL_FLAG.
    // An empty token, an unsafe token, or a file that cannot be opened is reported
    // as a warning, and nothing is sent back. Any other token is a file name, and the
    // whole file is sent back. An empty file is also reported as a warning. Warnings
    // go to the logger thread through log. Return an error if reading or sending
    // fails.
    fn serve_connection(
        stream: &TcpStream,
        addr: SocketAddr,
        log: &Sender<String>,
    ) -> io::Result<()> {
        // &TcpStream can be read from and written to, so one stream does both jobs
        let mut reader = BufReader::new(stream);
        let mut writer = stream;

        let mut line = String::new();
        reader.read_line(&mut line)?;

        match line.trim() {
            "" => {
                log_warning(
                    log,
                    format!("WARNING: Connection from {addr} sent no file name"),
                );
            }
            "quit" => {
                CANCEL_FLAG.store(true, Ordering::Relaxed);
            }
            token if DANGEROUS_SUBSTRINGS.iter().any(|sub| token.contains(sub)) => {
                log_warning(
                    log,
                    format!("WARNING: Rejected file name \"{token}\" from {addr}, since it could reach files outside the current directory"),
                );
            }
            file_name => {
                match File::open(file_name) {
                    Err(e) => {
                        log_warning(
                        log,
                        format!("WARNING: Failed to open file {file_name} requested by {addr} ({e})"),
                    );
                    }
                    Ok(mut file) => {
                        // Read contents of file into buffer
                        let mut contents = Vec::<u8>::new();
                        file.read_to_end(&mut contents)?;

                        // An empty file sends nothing back, the same as a file that cannot be
                        // opened. Warn about it, so the two cases can be told apart.
                        if contents.is_empty() {
                            log_warning(
                                log,
                                format!("WARNING: File {file_name} requested by {addr} is empty"),
                            );
                        }

                        // Write entire buffer over stream
                        writer.write_all(&contents)?;
                    }
                }
            }
        }

        Ok(())
    }
}

// Unit tests for Server::new, Server::is_open, Server::open, and the connection
// handling that each connection thread runs.
// Generated with Claude
#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::net::Shutdown;
    use std::thread;

    // Port 0 asks the operating system for any free port, so tests never clash
    // with each other or with a server already running on the machine.
    const ANY_FREE_PORT_ADDR: &str = "127.0.0.1:0";

    // Not an address at all, so bind must fail
    const BAD_ADDR: &str = "not an address";

    // An address with no port, so bind must fail
    const NO_PORT_ADDR: &str = "127.0.0.1";

    // The address the open server is really listening on, with the chosen port filled in.
    fn bound_addr(server: &Server) -> String {
        server
            .listener
            .as_ref()
            .unwrap()
            .local_addr()
            .unwrap()
            .to_string()
    }

    // A new server has no listener and no address.
    #[test]
    fn new_server_is_not_open() {
        let server = Server::new();

        assert!(!server.is_open());
        assert!(server.listening_addr.is_empty());
    }

    // Opening a free port works, and the address is kept.
    #[test]
    fn open_free_port_succeeds() {
        let mut server = Server::new();

        assert_eq!(server.open(ANY_FREE_PORT_ADDR), Ok(()));
        assert!(server.is_open());
        assert_eq!(server.listening_addr, ANY_FREE_PORT_ADDR);
    }

    // A string that is not an address fails, and the server stays closed.
    #[test]
    fn open_bad_address_fails() {
        let mut server = Server::new();

        assert_eq!(server.open(BAD_ADDR), Err(ERR_FAILED_TO_OPEN_SERVER));
        assert!(!server.is_open());
        assert!(server.listening_addr.is_empty());
    }

    // An address without a port fails too.
    #[test]
    fn open_address_without_port_fails() {
        let mut server = Server::new();

        assert_eq!(server.open(NO_PORT_ADDR), Err(ERR_FAILED_TO_OPEN_SERVER));
        assert!(!server.is_open());
    }

    // A port that another server is already listening on cannot be opened again.
    #[test]
    fn open_port_in_use_fails() {
        let mut first = Server::new();
        first.open(ANY_FREE_PORT_ADDR).unwrap();
        let taken_addr = bound_addr(&first);

        let mut second = Server::new();

        assert_eq!(second.open(&taken_addr), Err(ERR_FAILED_TO_OPEN_SERVER));
        assert!(!second.is_open());
    }

    // A file in the package directory, which is where cargo test runs
    const EXISTING_FILE: &str = "Cargo.toml";

    // A file name that does not exist in the package directory
    const MISSING_FILE: &str = "no_such_file_for_server_tests.txt";

    // A failed open sends exactly this many warnings, and this is the index of the first
    const ONE_WARNING: usize = 1;
    const FIRST_WARNING: usize = 0;

    // Connect a client to a fresh listener and run serve_connection on the server side
    // in its own thread, the way run does. The server side is dropped when that thread
    // ends, which closes the connection. Send the request bytes, close the client's
    // write side so the server sees the end of the request, and return everything the
    // server sent back before it closed the connection.
    fn exchange(request: &[u8]) -> Vec<u8> {
        exchange_logged(request).0
    }

    // Like exchange, but also return every warning the connection sent to the logger.
    // The test plays the logger's part by keeping the Receiver.
    fn exchange_logged(request: &[u8]) -> (Vec<u8>, Vec<String>) {
        let listener = TcpListener::bind(ANY_FREE_PORT_ADDR).unwrap();
        let addr = listener.local_addr().unwrap();
        let mut client = TcpStream::connect(addr).unwrap();
        let (server_side, client_addr) = listener.accept().unwrap();
        let (log, warnings) = mpsc::channel::<String>();

        // Some requests make serve_connection return an error on purpose, such as a
        // directory name, so its result is not checked here. The response is.
        let server_thread = thread::spawn(move || {
            let _ = Server::serve_connection(&server_side, client_addr, &log);
        });

        client.write_all(request).unwrap();
        client.shutdown(Shutdown::Write).unwrap();

        let mut response = Vec::new();
        client.read_to_end(&mut response).unwrap();
        server_thread.join().unwrap();

        // The thread has ended, so its Sender is dropped and this collects every
        // warning it sent, then stops.
        (response, warnings.iter().collect())
    }

    // A file name gets the whole file back.
    #[test]
    fn file_name_sends_whole_file() {
        let request = format!("{EXISTING_FILE}\n");

        assert_eq!(
            exchange(request.as_bytes()),
            fs::read(EXISTING_FILE).unwrap()
        );
    }

    // Surrounding whitespace and a Windows line ending are trimmed off the token.
    #[test]
    fn token_is_trimmed() {
        let request = format!("  {EXISTING_FILE}\r\n");

        assert_eq!(
            exchange(request.as_bytes()),
            fs::read(EXISTING_FILE).unwrap()
        );
    }

    // A token with no newline still works, since the client closed its write side.
    #[test]
    fn token_without_newline_works() {
        assert_eq!(
            exchange(EXISTING_FILE.as_bytes()),
            fs::read(EXISTING_FILE).unwrap()
        );
    }

    // A file that cannot be opened sends nothing back, and the connection is closed.
    #[test]
    fn missing_file_sends_nothing() {
        let request = format!("{MISSING_FILE}\n");

        assert!(exchange(request.as_bytes()).is_empty());
    }

    // A directory opens on some systems but cannot be read as a file, so nothing is sent.
    #[test]
    fn directory_sends_nothing() {
        assert!(exchange(b"src\n").is_empty());
    }

    // An empty request sends nothing back.
    #[test]
    fn empty_request_sends_nothing() {
        assert!(exchange(b"").is_empty());
    }

    // A missing file sends exactly one WARNING to the logger, naming the file.
    #[test]
    fn missing_file_logs_one_warning() {
        let request = format!("{MISSING_FILE}\n");
        let (response, warnings) = exchange_logged(request.as_bytes());

        assert!(response.is_empty());
        assert_eq!(warnings.len(), ONE_WARNING);
        assert!(warnings[FIRST_WARNING].starts_with("WARNING: Failed to open file"));
        assert!(warnings[FIRST_WARNING].contains(MISSING_FILE));
    }

    // A file that is sent normally sends no warnings to the logger.
    #[test]
    fn good_file_logs_nothing() {
        let request = format!("{EXISTING_FILE}\n");
        let (_, warnings) = exchange_logged(request.as_bytes());

        assert!(warnings.is_empty());
    }

    // Every unsafe pattern is rejected, even when the file it names would exist.
    #[test]
    fn unsafe_tokens_send_nothing() {
        let unsafe_tokens = [
            "../lab3server/Cargo.toml",
            "src/main.rs",
            "src\\main.rs",
            "..",
            "$HOME",
            "./Cargo.toml",
        ];

        for token in unsafe_tokens {
            let request = format!("{token}\n");
            assert!(
                exchange(request.as_bytes()).is_empty(),
                "{token} was not rejected"
            );
        }
    }

    // A failed open after a good one leaves the first listener and address in place.
    #[test]
    fn failed_open_keeps_earlier_state() {
        let mut server = Server::new();
        server.open(ANY_FREE_PORT_ADDR).unwrap();
        let first_bound = bound_addr(&server);

        assert_eq!(server.open(BAD_ADDR), Err(ERR_FAILED_TO_OPEN_SERVER));
        assert!(server.is_open());
        assert_eq!(server.listening_addr, ANY_FREE_PORT_ADDR);
        assert_eq!(bound_addr(&server), first_bound);
    }
}
