use rune::Waker;
use serde::Deserialize;
use std::{
    io::{self, BufRead, BufReader, Write},
    process::{Child, Command, Stdio},
    sync::mpsc::{self, Receiver},
    time::{Duration, Instant},
};

// It takes a few milliseconds. Tests use a debug build, and can be on a busy
// machine, so that one waits longer before it kills the helper.
const RELEASE: Duration = Duration::from_millis(if cfg!(debug_assertions) { 10_000 } else { 100 });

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
    /// This session can watch the screen and takes in speech at any time.
    Screen,
    Step(String),
    Heard,
    Answer(String),
    Ready,
    Level(u8),
    Done,
    Partial(String),
    Final(String),
    Onset,
    Error(String),
    Plan(String),
    Catalog(Vec<Application>),
    AppIcon {
        index: usize,
        pixels: String,
    },
}

// Each helper owns a separate channel. Dropping it revokes the session,
// including events already in flight on the reader thread.
pub struct Helper {
    child: Child,
    pub events: Receiver<Event>,
    // It might be holding a mouse button. Closing its pipe makes it let go.
    lets_go: bool,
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
        if !matches!(mode, "--plan" | "--session") {
            command.env_remove("OPENAI_API_KEY");
        }
        let child = command
            .arg(mode)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?;
        let (tx, events) = mpsc::channel();
        let mut job = Self {
            child,
            events,
            lets_go: mode.starts_with("--session"),
        };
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
        if self.lets_go {
            drop(self.child.stdin.take());
            let end = Instant::now() + RELEASE;
            while Instant::now() < end {
                if matches!(self.child.try_wait(), Ok(Some(_))) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(2));
            }
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_session_can_let_go_of_the_mouse_before_it_ends() {
        let marker = std::env::temp_dir().join(format!("cueglide-let-go-{}", std::process::id()));
        let mut child = Command::new("/bin/sh")
            .args(["-c", "echo ready; cat >/dev/null; echo >\"$0\""])
            .arg(&marker)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let mut ready = String::new();
        BufReader::new(child.stdout.take().unwrap())
            .read_line(&mut ready)
            .unwrap();
        drop(Helper {
            child,
            events: mpsc::channel().1,
            lets_go: true,
        });
        std::fs::remove_file(marker).unwrap();
    }
}
