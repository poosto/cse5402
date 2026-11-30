// Preston Meek -- meek@wustl.edu
// Lab 3 -- play.rs
// Define the Play struct. A play reads a script file, builds one scene fragment for each
// configuration file it names, and recites the fragments in order.

use super::declarations::*;
use super::scene_fragment::SceneFragment;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;

// Index of the first scene fragment in the play
const FIRST_FRAGMENT_IDX: usize = 0;

// Distance between a fragment and the one just before or after it
const NEIGHBOR_FRAGMENT_OFFSET: usize = 1;

type ScriptConfig = Vec<(bool, String)>;
type Fragments = Vec<Arc<Mutex<SceneFragment>>>;

// Clippy suggests Default when new takes no parameters (new_without_default)
#[derive(Default)]
pub struct Play {
    fragments: Fragments,
}

impl Play {
    // Create a play with no scene fragments.
    // Utilize the derived Default trait, while still
    // meeting the new() naming convention.
    pub fn new() -> Self {
        Self::default()
    }

    // Build a scene fragment for each configuration file in the script config.
    // A [scene] entry gives its title to the next fragment only. Later fragments in the same
    // scene get an empty title. Each fragment is prepared on its own thread.
    // Return an error if any fragment fails to prepare.
    fn process_config(&mut self, script_config: &ScriptConfig) -> Result<(), u8> {
        let mut title = String::new();
        let mut handles = Vec::<JoinHandle<_>>::new();

        for (is_new_scene, config_line_text) in script_config {
            if *is_new_scene {
                title = config_line_text.clone();
            } else {
                let fragment = Arc::new(Mutex::new(SceneFragment::new(&title)));
                title.clear();

                let owned_fragment = Arc::clone(&fragment);
                let owned_config_line_text = config_line_text.clone();

                // Push before spawning, so fragments stay in script order
                // no matter which thread finishes first
                self.fragments.push(fragment);

                handles.push(std::thread::spawn(move || {
                    owned_fragment
                        .lock()
                        .expect("Lock can't be poisoned yet (first threads to spawn)")
                        .prepare(&owned_config_line_text);
                }));
            }
        }

        // Join all handles and return an error if any of the threads panicked
        let results = handles
            .into_iter()
            .map(|handle| handle.join().map_err(|_| ERR_FAILED_TO_GENERATE_SCRIPT))
            .collect::<Vec<_>>();

        // Once all handles are joined, return the first error, or Ok(()) if no errors
        results.into_iter().collect::<Result<(), _>>()
    }

    // Add one script line to the script config. Blank lines are skipped. A [scene] line
    // adds a new scene title, and any other line adds its first token as a configuration file.
    // In whinge mode, warn about a [scene] line with no title and about extra tokens.
    // Return an error if a warning cannot be written.
    fn add_config(config_line: &str, script_config: &mut ScriptConfig) -> Result<(), u8> {
        let words: Vec<&str> = config_line.split_whitespace().collect();

        let whinge = WHINGE_MODE.load(Ordering::Relaxed);
        const SCENE_DIRECTIVE: &str = "[scene]";

        match words.as_slice() {
            [] => {}
            [SCENE_DIRECTIVE] => {
                if whinge {
                    write_error!("WARNING: Skipping script line \"{}\" because its {} directive has no scene title",
                        config_line, SCENE_DIRECTIVE
                    )?;
                }
            }
            [SCENE_DIRECTIVE, title @ ..] => script_config.push((true, title.join(" "))),
            [config_file, extra @ ..] => {
                script_config.push((false, config_file.to_string()));

                if whinge && !extra.is_empty() {
                    write_error!("WARNING: Ignoring extra tokens \"{}\" after configuration file {} in script line \"{}\"",
                        extra.join(" "),
                        config_file,
                        config_line
                    )?;
                }
            }
        }

        Ok(())
    }

    // Read the script file and add each non-blank line to the script config.
    // Return an error if the file cannot be read or has no non-blank lines.
    fn read_config(script_file: &str, script_config: &mut ScriptConfig) -> Result<(), u8> {
        let mut lines = Vec::<String>::new();

        // a missing script file is fatal
        if grab_trimmed_file_lines(script_file, &mut lines).is_err() {
            write_error!("ERROR: Failed to read script file {}", script_file)?;
            return Err(ERR_FAILED_TO_GENERATE_SCRIPT);
        }

        // Lines are already trimmed, but this also removes empty whitespace lines
        lines.retain(|line| !line.is_empty());

        if lines.is_empty() {
            write_error!("ERROR: Script file {script_file} is empty")?;
            return Err(ERR_FAILED_TO_GENERATE_SCRIPT);
        }

        for line in &lines {
            Self::add_config(line, script_config)?;
        }

        Ok(())
    }

    // Read the script file and build all of the play's scene fragments.
    // Return an error if the script names no configuration files, or if the first
    // fragment has no scene title.
    pub fn prepare(&mut self, script_file: &str) -> Result<(), u8> {
        let mut config = ScriptConfig::new();
        Self::read_config(script_file, &mut config)?;
        self.process_config(&config)?;

        match self.fragments.first() {
            None => {
                write_error!(
                    "ERROR: Script file {} does not name any configuration files",
                    script_file
                )?;
                Err(ERR_FAILED_TO_GENERATE_SCRIPT)
            }
            Some(first) if first.lock_checked()?.title.is_empty() => {
                write_error!("ERROR: Script file {} must give a [scene] title before its first configuration file",
                    script_file
                )?;
                Err(ERR_FAILED_TO_GENERATE_SCRIPT)
            }
            Some(_) => Ok(()),
        }
    }

    // Recite each scene fragment in order. Everyone in the first fragment enters at the start,
    // and everyone in the last fragment exits at the end. Between fragments, only players
    // who are not in both fragments enter or exit.
    // Return an error if any output cannot be written.
    pub fn recite(&self) -> Result<(), u8> {
        // An iterator works here even though each step also reads a neighbor fragment.
        // Every borrow of self.fragments is shared, and changes go through each Mutex.
        // try_for_each stops at the first error and returns it.
        self.fragments
            .iter()
            .enumerate()
            .try_for_each(|(idx, fragment)| -> Result<(), u8> {
                let fragment_guard = fragment.lock_checked()?;

                if idx == FIRST_FRAGMENT_IDX {
                    fragment_guard.enter_all()?;
                } else {
                    let neighbor_guard =
                        self.fragments[idx - NEIGHBOR_FRAGMENT_OFFSET].lock_checked()?;
                    fragment_guard.enter(&neighbor_guard)?;
                }

                fragment_guard.recite()?;

                if idx == self.fragments.len() - NEIGHBOR_FRAGMENT_OFFSET {
                    fragment_guard.exit_all()?;
                } else {
                    let neighbor_guard =
                        self.fragments[idx + NEIGHBOR_FRAGMENT_OFFSET].lock_checked()?;
                    fragment_guard.exit(&neighbor_guard)?;
                }

                Ok(())
            })
    }
}
