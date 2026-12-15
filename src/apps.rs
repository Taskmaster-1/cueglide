//! Desktop actions take only the identity of a fixed system application.
//! Transcripts, model outputs, paths and URLs never become process arguments.
use crate::{Cue, Voice};
#[cfg(not(test))]
use std::process::{Command, Stdio};
use std::sync::mpsc;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum App {
    Calculator,
    Calendar,
    Notes,
    Reminders,
    TextEdit,
    Music,
}

pub const APPS: [App; 6] = [
    App::Calculator,
    App::Calendar,
    App::Notes,
    App::Reminders,
    App::TextEdit,
    App::Music,
];

impl App {
    pub fn name(self) -> &'static str {
        match self {
            Self::Calculator => "Calculator",
            Self::Calendar => "Calendar",
            Self::Notes => "Notes",
            Self::Reminders => "Reminders",
            Self::TextEdit => "TextEdit",
            Self::Music => "Music",
        }
    }
    pub fn path(self) -> String {
        format!("/System/Applications/{}.app", self.name())
    }
    fn from_words(words: &str) -> Option<Self> {
        if words == "text edit" {
            return Some(Self::TextEdit);
        }
        APPS.into_iter()
            .find(|app| app.name().eq_ignore_ascii_case(words))
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Preview {
    pub app: App,
    pub until: f64,
    serial: u64,
}

#[derive(Default)]
pub struct Desktop {
    pub visible: bool,
    pub preview: Option<Preview>,
    serial: u64,
    launched: Option<(App, mpsc::Receiver<bool>)>,
    #[cfg(test)]
    pub dispatched: Vec<App>,
}

impl Cue {
    pub fn switch_page(&mut self) {
        self.interrupt();
        self.desktop.visible = !self.desktop.visible;
        self.desktop.preview = None;
        self.confirm = false;
        self.notice.clear();
        self.last.clear();
        self.input = Default::default();
    }

    // Return true only for an app request. The general planner cannot launch apps.
    pub fn app_command(&mut self, value: &str) -> bool {
        let normalized = value
            .trim()
            .trim_end_matches(['.', '!', '?'])
            .to_ascii_lowercase();
        let words = normalized
            .trim()
            .strip_prefix("please ")
            .unwrap_or(normalized.trim());
        let words = words
            .strip_prefix("actually, ")
            .or_else(|| words.strip_prefix("actually "))
            .unwrap_or(words);
        if words == "open it" {
            if let Some(preview) = self.desktop.preview {
                self.confirm_app(preview);
            } else {
                self.notice = "Choose an app to preview first.".into();
            }
            return true;
        }
        self.desktop.preview = None;
        if matches!(words, "mac apps" | "show apps" | "show mac apps") {
            self.desktop.visible = true;
            return true;
        }
        if matches!(words, "chart studio" | "show chart" | "back to chart") {
            self.desktop.visible = false;
            return true;
        }
        let Some(name) = words
            .strip_prefix("open ")
            .or_else(|| words.strip_prefix("launch "))
            .or_else(|| words.strip_prefix("switch to "))
        else {
            return false;
        };
        self.desktop.visible = true;
        self.confirm = false;
        let name = name.strip_suffix(" instead").unwrap_or(name);
        if let Some(app) = App::from_words(name) {
            self.desktop.serial += 1;
            self.desktop.preview = Some(Preview {
                app,
                until: self.now + 12.,
                serial: self.desktop.serial,
            });
            self.notice = "Waiting for confirmation.".into();
        } else {
            self.notice = "Choose one of the six apps shown.".into();
        }
        true
    }

    pub fn confirm_app(&mut self, preview: Preview) {
        if self.desktop.preview != Some(preview)
            || self.now >= preview.until
            || !self.input.text.trim().is_empty()
            || self.in_phrase
            || self.voice == Voice::Starting
            || self.desktop.launched.is_some()
        {
            return;
        }
        self.stop();
        self.input = Default::default();
        self.notice = format!("Opening {}…", preview.app.name());
        #[cfg(test)]
        {
            self.desktop.dispatched.push(preview.app);
        }
        #[cfg(not(test))]
        {
            let Some(wake) = self.wake.clone() else {
                return;
            };
            let (send, receive) = mpsc::channel();
            let app = preview.app;
            let result = Command::new("/usr/bin/open")
                .arg(app.path())
                .env_remove("OPENAI_API_KEY")
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn();
            match result {
                Ok(mut child) => {
                    self.desktop.launched = Some((app, receive));
                    std::thread::spawn(move || {
                        let _ = send.send(child.wait().is_ok_and(|status| status.success()));
                        wake();
                    });
                }
                Err(_) => self.notice = "Couldn’t ask macOS to open the app.".into(),
            }
        }
    }

    pub fn poll_desktop(&mut self) -> bool {
        if let Some((app, reply)) = &self.desktop.launched
            && let Ok(ok) = reply.try_recv()
        {
            if self.notice == format!("Opening {}…", app.name()) {
                self.notice = if ok {
                    format!("Requested {}.", app.name())
                } else {
                    format!("Couldn’t open {}.", app.name())
                };
            }
            self.desktop.launched = None;
            return true;
        }
        if let Some(preview) = self.desktop.preview
            && preview.until <= self.now
        {
            self.desktop.preview = None;
            self.notice = "Preview expired. No app opened.".into();
            return true;
        }
        false
    }
}
