/* Per-Context Logging for DAM and Async Contexts
 */

use std::fs::File;
use std::io::Write;

pub(crate) const LOG: bool = false;
pub(crate) const PRINT_LOG: bool = false;

pub struct Logger {
    pub name: String,
    log_file: File,
}

impl Logger {
    pub fn new(log_file_path: &str) -> Self {
        std::fs::create_dir_all("logs").expect("Unable to create logs directory");

        let mut path = std::path::PathBuf::from("logs/");
        path.push(log_file_path);

        let (log_file, name) =  {
            let mut counter = 0;
            loop {
            let mut new_path = path.clone();
            let file_stem = path.file_stem().unwrap().to_string_lossy();
            let extension = path.extension().map_or("".to_string(), |ext| format!(".{}", ext.to_string_lossy()));
            new_path.set_file_name(format!("{}_{}{}", file_stem, counter, extension));
            if !new_path.exists() {
                match std::fs::OpenOptions::new().write(true).create_new(true).open(&new_path) {
                    Ok(file) => break (file, new_path),
                    Err(_) => {}
                }
            }
            counter += 1;
            }
        };

        Logger { log_file, name: name.to_string_lossy().to_string() }
    }

    pub fn log(&mut self, message: &str) {
        writeln!(self.log_file, "{}", message).expect("Unable to write to log file");
    }
}

#[macro_export]
macro_rules! log {
    ($logger:expr, $($arg:tt)*) => {
        if crate::compiler::analyses::logger::PRINT_LOG {
            print!("[{}]: ", $logger.name);
            println!($($arg)*);
        } else if crate::compiler::analyses::logger::LOG {
            let message = format!($($arg)*);
            $logger.log(&message);
        } else {

        }
    }
}