use rune::Waker;
use serde::Deserialize;
use std::{
    io::{self, BufRead, BufReader, Write},
    process::{Child, Command, Stdio},
    sync::mpsc::{self, Receiver},
};

#[derive(Deserialize, Debug)]
pub struct Application {
    pub name: String,
    pub aliases: Vec<String>,
    pub identifier: String,
    pub running: bool,
    pub folder: String,
}

#[derive(Deserialize, Debug)]
#[serde(tag = "type", content = "text", rename_all = "lowercase")]
pub enum Event {
    Warm,
    Advance,
    Typing,
    Review(String),
    Ready,
    Level(u8),
    Done,
    Partial(String),
    Final(String),
    Onset,
    Error(String),
    Plan(String),
    Catalog(Vec<Application>),
    AppIcon { index: usize, pixels: String },
}

// Each helper owns a separate channel. Dropping it revokes the session,
// including events already in flight on the reader thread.
pub struct Helper {
    child: Child,
    pub events: Receiver<Event>,
}

impl Helper {
    pub fn finish(&mut self) -> io::Result<()> {
        self.write_line("finish")
    }

    pub fn write_line(&mut self, message: &str) -> io::Result<()> {
        self.child
            .stdin
            .as_mut()
            .ok_or(io::ErrorKind::BrokenPipe)?
            .write_all(format!("{message}\n").as_bytes())
    }

    pub fn start(mode: &str, input: Option<&str>, wake: Waker) -> io::Result<Self> {
        let path = std::env::current_exe()?.with_file_name("cueglide-helper");
        let mut command = Command::new(path);
        if mode != "--plan" {
            command.env_remove("OPENAI_API_KEY");
        }
        let child = command
            .arg(mode)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?;
        let (tx, events) = mpsc::channel();
        let mut job = Self { child, events };
        if let Some(payload) = input {
            let mut stdin = job.child.stdin.take().unwrap();
            writeln!(stdin, "{payload}")?;
        }
        let stdout = job.child.stdout.take().unwrap();
        std::thread::Builder::new()
            .name("cueglide-events".to_owned())
            .spawn(move || {
                for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                    let Ok(event) = serde_json::from_str(&line) else {
                        break;
                    };
                    if tx.send(event).is_err() {
                        return;
                    }
                    wake();
                }
                let _ = tx.send(Event::Error(
                    "The helper closed unexpectedly. Try again.".into(),
                ));
                wake();
            })?;
        Ok(job)
    }
}
impl Drop for Helper {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
