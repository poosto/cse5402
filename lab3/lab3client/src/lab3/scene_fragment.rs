// Preston Meek -- meek@wustl.edu
// Lab 3 -- scene_fragment.rs
// Define the SceneFragment struct. A fragment reads a configuration file, sets up one player
// for each character, recites their lines in order, and prints who enters and exits.

use super::declarations::*;
use super::player::Player;
use std::cmp;
use std::collections::HashSet;
use std::io;
use std::sync::{atomic::Ordering, Arc, Mutex};
use std::thread::JoinHandle;

const LINE_IDX_CHARACTER_NAME: usize = 0;
const LINE_IDX_CHARACTER_FILE: usize = 1;
const LINE_TOKEN_COUNT: usize = 2;

const FIRST_LINE_NUMBER: usize = 0;

// Distance between a line number and the one just before or after it
const NEIGHBOR_LINE_OFFSET: usize = 1;

type PlayConfig = Vec<(String, String)>;

// Compare two shared players for sort_by, using Player's own ordering.
// Return Equal if either lock fails.
fn compare_players(a: &Arc<Mutex<Player>>, b: &Arc<Mutex<Player>>) -> cmp::Ordering {
    match (a.lock(), b.lock()) {
        (Ok(ref player_a), Ok(ref player_b)) => Player::cmp(player_a, player_b),
        _ => cmp::Ordering::Equal,
    }
}

pub struct SceneFragment {
    pub(crate) title: String,
    players: Vec<Arc<Mutex<Player>>>,
}

impl SceneFragment {
    // Create a scene fragment with the given title and no players.
    pub fn new(title: &str) -> Self {
        let title = title.to_string();

        SceneFragment {
            title,
            players: Vec::new(),
        }
    }

    // Make a player for each character in the play config, read its part file, and sort
    // the players.
    fn process_config(&mut self, play_config: &PlayConfig) {
        let mut handles = Vec::<JoinHandle<()>>::new();

        for (character_name, character_file_name) in play_config {
            let player = Arc::new(Mutex::new(Player::new(character_name)));

            // Owned versions for the thread
            let owned_player = Arc::clone(&player);
            let owned_file_name = character_file_name.clone();

            // Push before spawning the thread rather than in the thread itself
            // Otherwise, ties are non-deterministic (should be based on who was added first)
            self.players.push(player);

            handles.push(std::thread::spawn(move || {
                owned_player
                    .lock()
                    .expect("Lock can't be poisoned yet (first threads to spawn)")
                    .prepare(&owned_file_name);
            }));
        }

        // Join all handles first, THEN try to unwrap the result
        // If any thread panics, this ensures all threads are joined beforehand.
        let results = handles
            .into_iter()
            .map(|handle| handle.join())
            .collect::<Vec<_>>();

        results
            .into_iter()
            .for_each(|res| res.expect("A player thread panicked while reading its part file"));

        self.players.sort_by(compare_players);
    }

    // Add one configuration line to the play config. The first two tokens are the character
    // name and part file. Lines with fewer than two tokens are skipped, and extra tokens are
    // ignored. In whinge mode, warn if a line does not have exactly two tokens, or if
    // its character was already listed. Return an error if a warning cannot be written.
    fn add_config(config_line: &str, play_config: &mut PlayConfig) -> Result<(), u8> {
        let words: Vec<&str> = config_line.split_whitespace().collect();
        let whinge = WHINGE_MODE.load(Ordering::Relaxed);

        if words.len() != LINE_TOKEN_COUNT && whinge {
            write_error!(
                "WARNING: Configuration line \"{}\" has {} tokens, expected {}",
                config_line,
                words.len(),
                LINE_TOKEN_COUNT
            )?;
        }

        if words.len() >= LINE_TOKEN_COUNT {
            let character_name = words[LINE_IDX_CHARACTER_NAME];

            // Both entries are still kept. The warning is there because the
            // character will then enter and exit more than once.
            if whinge && play_config.iter().any(|(name, _)| name == character_name) {
                write_error!("WARNING: Character {} in configuration line \"{}\" is already listed, so it will enter and exit more than once",
                    character_name, config_line
                )?;
            }

            play_config.push((
                character_name.to_string(),
                words[LINE_IDX_CHARACTER_FILE].to_string(),
            ));
        }

        Ok(())
    }

    // Read the configuration file and add each non-blank line to the play config.
    // Return an error if the file cannot be read, has no non-blank lines,
    // or has no valid character lines.
    fn read_config(config_file: &str, play_config: &mut PlayConfig) -> Result<(), u8> {
        let mut lines = Vec::<String>::new();

        // a missing configuration file is fatal
        if grab_trimmed_file_lines(config_file, &mut lines).is_err() {
            write_error!("ERROR: Failed to read configuration file {}", config_file)?;
            return Err(ERR_FAILED_TO_GENERATE_SCRIPT);
        }

        // Lines are already trimmed, but this also removes empty whitespace lines
        lines.retain(|line| !line.is_empty());

        // Check if a configuration file is empty
        if lines.is_empty() {
            write_error!("ERROR: Configuration file {} cannot be empty", config_file)?;
            return Err(ERR_FAILED_TO_GENERATE_SCRIPT);
        }

        for line in &lines {
            Self::add_config(line, play_config)?;
        }

        // Check if a configuration file only had junk
        // i.e., instead of being actually empty, it only has semantically meaningless lines
        if play_config.is_empty() {
            write_error!(
                "ERROR: Configuration file {} must have at least one valid line",
                config_file
            )?;
            return Err(ERR_FAILED_TO_GENERATE_SCRIPT);
        }

        Ok(())
    }

    // Read the configuration file and set up all of the fragment's players.
    // Panic if the configuration file cannot be read or any player fails to prepare,
    // so the thread that joins this one gets an error.
    pub fn prepare(&mut self, config_file: &str) {
        let mut config = PlayConfig::new();

        if let Err(e) = Self::read_config(config_file, &mut config) {
            panic!("Unable to read config: {e}");
        }

        self.process_config(&config);
    }

    // Print every player's lines in line number order. In whinge mode, warn about
    // missing or duplicated line numbers. Return an error if a player cannot be locked,
    // or if a line or a warning cannot be written.
    pub fn recite(&self) -> Result<(), u8> {
        let mut expected_line = FIRST_LINE_NUMBER;
        let mut most_recent_speaker = String::new();
        let whinge = WHINGE_MODE.load(Ordering::Relaxed);

        loop {
            // Lock every player first, so a lock error is returned instead of skipped.
            // The guards are dropped at the end of this statement, before speak locks again.
            // Use filter_map to remove None values when calling next_line()
            // Map Some values to include the index of the Player for later
            // (we can't hold a ref to it and call speak())
            // Take the min of the tuple
            //
            // If players share a line number, the player sorted earlier in the players vector
            // speaks first. Players are sorted by first line number, and players tied on their
            // first line keep their config file order. This matches how ties keep file order within a player.
            let next_line = self
                .players
                .iter()
                .map(|player| player.lock_checked())
                .collect::<Result<Vec<_>, _>>()?
                .into_iter()
                .enumerate()
                .filter_map(|(idx, player)| player.next_line().map(|line| (line, idx)))
                .min();

            match next_line {
                None => return Ok(()),
                Some((line, idx)) => {
                    if whinge {
                        // a gap is reported once as a range rather than line by line, since
                        // a huge line number could otherwise produce billions of warnings
                        match line.cmp(&expected_line) {
                            cmp::Ordering::Greater => {
                                // line > expected_line >= 0, so this subtraction cannot underflow
                                let last_missing = line - NEIGHBOR_LINE_OFFSET;

                                if last_missing == expected_line {
                                    write_error!("WARNING: Line {} is missing", expected_line)?;
                                } else {
                                    write_error!(
                                        "WARNING: Lines {} to {} are missing",
                                        expected_line,
                                        last_missing
                                    )?;
                                }
                            }
                            cmp::Ordering::Less => {
                                write_error!("WARNING: Line {} is duplicated", line)?;
                            }
                            // the line is the one expected, so there is nothing to report
                            cmp::Ordering::Equal => {}
                        }
                    }

                    self.players[idx]
                        .lock_checked()?
                        .speak(&mut most_recent_speaker)?;
                    // saturate so a line numbered usize::MAX cannot overflow
                    expected_line = line.saturating_add(NEIGHBOR_LINE_OFFSET);
                }
            }
        }
    }

    // Return the names of the players in this fragment who are not in other.
    // Players are matched by name. Return an error if any player cannot be locked.
    fn players_not_in(&self, other: &[Arc<Mutex<Player>>]) -> Result<Vec<String>, u8> {
        let other = other
            .iter()
            .map(|player| player.lock_checked().map(|guard| guard.name.clone()))
            .collect::<Result<HashSet<_>, _>>()?;

        self.players
            .iter()
            .map(|player| player.lock_checked())
            .filter_map(|player| match player {
                Ok(player) if other.contains(&player.name) => None,
                Ok(player) => Some(Ok(player.name.to_string())),
                Err(e) => Some(Err(e)),
            })
            .collect::<Result<Vec<_>, _>>() // Flip iterator of Results to a Result of Vec
    }

    // Reusable across enter and enter_all
    // follows_fragment is true when an earlier fragment's output precedes this one
    // Return an error if a player cannot be locked or any output cannot be written.
    fn enter_with(&self, other: &[Arc<Mutex<Player>>], follows_fragment: bool) -> Result<(), u8> {
        let has_title = !self.title.trim().is_empty();
        let mut entering = self.players_not_in(other)?.into_iter().peekable();

        // Hold one stdout lock for the title and all the entrances, so no other
        // thread can print in the middle of them
        let mut stdout_lock = io::stdout().lock();

        if has_title {
            // a blank line separates a new scene's title from the previous fragment's output,
            // but the first fragment's title starts the script, so nothing comes before it
            if follows_fragment {
                write_message!(stdout_lock)?;
            }

            write_message!(stdout_lock, "{}", self.title)?;

            // a blank line separates the title from the entrances (as in hamlet_act_ii_scene_1.txt)
            // without entrances, speak's leading newline already separates it from the first line
            if entering.peek().is_some() {
                write_message!(stdout_lock)?;
            }
        }

        entering.try_for_each(|name| write_message!(stdout_lock, "[Enter {}.]", name))
    }

    // Reusable across exit and exit_all
    // Return an error if a player cannot be locked or any output cannot be written.
    fn exit_with(&self, other: &[Arc<Mutex<Player>>]) -> Result<(), u8> {
        let mut exiting = self.players_not_in(other)?.into_iter().rev().peekable();

        // Hold one stdout lock for all the exits, so no other thread can print
        // in the middle of them
        let mut stdout_lock = io::stdout().lock();

        // a blank line separates the last spoken line from the exits, but only if anyone exits
        if exiting.peek().is_some() {
            write_message!(stdout_lock)?;
        }

        exiting.try_for_each(|name| write_message!(stdout_lock, "[Exit {}.]", name))
    }

    // Print the title, if there is one, and announce the players who were not in the
    // previous fragment. Return an error if a player cannot be locked or any output
    // cannot be written.
    pub fn enter(&self, other: &Self) -> Result<(), u8> {
        self.enter_with(&other.players, true)
    }

    // Used for the first fragment. Print the title and announce that every player enters.
    // Return an error if a player cannot be locked or any output cannot be written.
    pub fn enter_all(&self) -> Result<(), u8> {
        // Everyone enters, so no shared players, thus the slice is empty
        self.enter_with(&[], false)
    }

    // Announce, in reverse order, the players who are not in the next fragment.
    // Return an error if a player cannot be locked or any output cannot be written.
    pub fn exit(&self, other: &Self) -> Result<(), u8> {
        self.exit_with(&other.players)
    }

    // Used for the last fragment. Announce, in reverse order, that every player exits.
    // Return an error if a player cannot be locked or any output cannot be written.
    pub fn exit_all(&self) -> Result<(), u8> {
        // Everyone exits, so no shared players, thus the slice is empty
        self.exit_with(&[])
    }
}

// Unit tests for SceneFragment::players_not_in, which decides who enters and exits
// between fragments: players must be matched by name (not by Player's ordering-based
// equality) and returned in the fragment's order, reversible for exits.
// Generated with Claude
#[cfg(test)]
mod tests {
    use super::*;
    use std::thread;

    // Index of the only player in a one player fragment
    const ONLY_PLAYER_IDX: usize = 0;

    // Builds an untitled fragment holding silent players with the given names, in order.
    fn fragment_with(names: &[&str]) -> SceneFragment {
        let mut fragment = SceneFragment::new("");

        for name in names {
            fragment
                .players
                .push(Arc::new(Mutex::new(Player::new(name))));
        }

        fragment
    }

    // Names of the players in self but not in other, in fragment order.
    fn names_not_in(fragment: &SceneFragment, other: &SceneFragment) -> Vec<String> {
        fragment.players_not_in(&other.players).unwrap()
    }

    // Names of the players in self but not in other, in reverse fragment order (as exit uses).
    fn names_not_in_rev(fragment: &SceneFragment, other: &SceneFragment) -> Vec<String> {
        fragment
            .players_not_in(&other.players)
            .unwrap()
            .into_iter()
            .rev()
            .collect()
    }

    // Hamlet II.1a -> II.1b: Polonius stays on stage, Reynaldo exits, Ophelia enters.
    #[test]
    fn hamlet_ii_1a_to_1b() {
        let ii_1a = fragment_with(&["Polonius", "Reynaldo"]);
        let ii_1b = fragment_with(&["Polonius", "Ophelia"]);

        assert_eq!(names_not_in(&ii_1b, &ii_1a), vec!["Ophelia"]);
        assert_eq!(names_not_in_rev(&ii_1a, &ii_1b), vec!["Reynaldo"]);
    }

    // With no other players (as enter_all/exit_all pass), everyone is returned,
    // forward for entrances and reversed for exits.
    #[test]
    fn empty_other_returns_everyone() {
        let fragment = fragment_with(&["King", "Queen", "Rosencrantz"]);
        let empty = fragment_with(&[]);

        assert_eq!(
            names_not_in(&fragment, &empty),
            vec!["King", "Queen", "Rosencrantz"]
        );
        assert_eq!(
            names_not_in_rev(&fragment, &empty),
            vec!["Rosencrantz", "Queen", "King"]
        );
    }

    // The enter_all/exit_all path, which passes an empty slice rather than a fragment.
    #[test]
    fn empty_slice_returns_everyone() {
        let fragment = fragment_with(&["King", "Queen"]);
        let names = fragment.players_not_in(&[]).unwrap();

        assert_eq!(names, vec!["King", "Queen"]);
    }

    // Identical casts produce no entrances or exits.
    #[test]
    fn same_players_returns_no_one() {
        let a = fragment_with(&["Polonius", "Ophelia"]);
        let b = fragment_with(&["Ophelia", "Polonius"]);

        assert!(names_not_in(&a, &b).is_empty());
        assert!(names_not_in(&b, &a).is_empty());
    }

    // Disjoint casts mean everyone enters and everyone exits.
    #[test]
    fn disjoint_players_returns_everyone() {
        let scene_1 = fragment_with(&["Polonius", "Ophelia"]);
        let scene_2 = fragment_with(&["King", "Queen"]);

        assert_eq!(names_not_in(&scene_2, &scene_1), vec!["King", "Queen"]);
        assert_eq!(
            names_not_in_rev(&scene_1, &scene_2),
            vec!["Ophelia", "Polonius"]
        );
    }

    // Players that remain keep the fragment's order, with shared players skipped
    // wherever they appear.
    #[test]
    fn order_is_preserved_around_shared_players() {
        let fragment = fragment_with(&["A", "B", "C", "D", "E"]);
        let other = fragment_with(&["D", "B"]);

        assert_eq!(names_not_in(&fragment, &other), vec!["A", "C", "E"]);
        assert_eq!(names_not_in_rev(&fragment, &other), vec!["E", "C", "A"]);
    }

    // Silent players all compare equal under Player's PartialEq, so this checks that
    // matching is by name: a differently named silent player still enters.
    #[test]
    fn matches_by_name_not_player_equality() {
        let fragment = fragment_with(&["Ophelia"]);
        let other = fragment_with(&["Reynaldo"]);

        assert!(
            *fragment.players[ONLY_PLAYER_IDX].lock().unwrap()
                == *other.players[ONLY_PLAYER_IDX].lock().unwrap()
        );
        assert_eq!(names_not_in(&fragment, &other), vec!["Ophelia"]);
    }

    // An empty fragment has no one to enter or exit.
    #[test]
    fn empty_self_returns_no_one() {
        let empty = fragment_with(&[]);
        let other = fragment_with(&["Polonius"]);

        assert!(names_not_in(&empty, &other).is_empty());
    }

    // Poisons the mutex of the only player in a one player fragment, by panicking
    // in another thread while that thread holds the lock.
    fn poison_only_player(fragment: &SceneFragment) {
        let player = Arc::clone(&fragment.players[ONLY_PLAYER_IDX]);

        let result = thread::spawn(move || {
            let _guard = player.lock().unwrap();
            panic!("poisoning the player's mutex for a test");
        })
        .join();

        assert!(result.is_err());
        assert!(fragment.players[ONLY_PLAYER_IDX].is_poisoned());
    }

    // A poisoned player in self gives ERR_FAILED_TO_LOCK instead of being skipped.
    #[test]
    fn poisoned_self_player_is_lock_error() {
        let fragment = fragment_with(&["Ophelia"]);
        let other = fragment_with(&["Polonius"]);
        poison_only_player(&fragment);

        assert_eq!(
            fragment.players_not_in(&other.players),
            Err(ERR_FAILED_TO_LOCK)
        );
    }

    // A poisoned player in other also gives ERR_FAILED_TO_LOCK.
    #[test]
    fn poisoned_other_player_is_lock_error() {
        let fragment = fragment_with(&["Ophelia"]);
        let other = fragment_with(&["Polonius"]);
        poison_only_player(&other);

        assert_eq!(
            fragment.players_not_in(&other.players),
            Err(ERR_FAILED_TO_LOCK)
        );
    }

    // compare_players returns Equal when a lock fails, as the spec asks.
    #[test]
    fn compare_players_poisoned_is_equal() {
        let poisoned = fragment_with(&["Ophelia"]);
        let healthy = fragment_with(&["Polonius"]);
        poison_only_player(&poisoned);

        let poisoned_player = &poisoned.players[ONLY_PLAYER_IDX];
        let healthy_player = &healthy.players[ONLY_PLAYER_IDX];

        assert_eq!(
            compare_players(poisoned_player, healthy_player),
            cmp::Ordering::Equal
        );
        assert_eq!(
            compare_players(healthy_player, poisoned_player),
            cmp::Ordering::Equal
        );
    }
}
