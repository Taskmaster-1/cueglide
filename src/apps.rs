//! Application names are for matching and presentation only. Native actions
//! can address one position in the current helper's immutable catalog.
use crate::{Mic, Panel, draft::command};
use base64::{Engine, engine::general_purpose::STANDARD};
use cueglide::helper::{Application, Event, Helper};
use rune::{Pixels, TextEdit, Tx};
use std::time::{Duration, Instant};

const REVIEW: Duration = Duration::from_secs(15);

#[derive(Default)]
pub struct Apps {
    pub search: TextEdit,
    list: Option<Vec<Application>>,
    helper: Option<Helper>,
    matches: Vec<usize>,
    cursor: usize,
    spoken: bool,
    deadline: Option<Instant>,
    revision: u64,
    icon_for: Option<usize>,
    pub icon: Option<Pixels>,
    pub hint: &'static str,
    pub pending: bool,
    #[cfg(test)]
    pub dispatched: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Selection {
    index: usize,
    revision: u64,
}

fn key(value: &str) -> String {
    value
        .chars()
        .filter(|c| !c.is_whitespace())
        .flat_map(char::to_lowercase)
        .collect()
}

fn request(text: &str) -> (&str, bool) {
    let text = text
        .strip_prefix("actually, ")
        .or_else(|| text.strip_prefix("actually "))
        .unwrap_or(text);
    let text = text.strip_prefix("please ").unwrap_or(text);
    let text = text.strip_suffix(" instead").unwrap_or(text);
    if let Some(name) = text.strip_prefix("switch to ") {
        (name, true)
    } else {
        (
            text.strip_prefix("open ")
                .or_else(|| text.strip_prefix("launch "))
                .unwrap_or(text),
            false,
        )
    }
}

impl Apps {
    pub fn loading(&self) -> bool {
        self.list.is_none()
    }
    pub fn summary(&self) -> String {
        let apps = self.list.as_deref().unwrap_or_default();
        let running = apps.iter().filter(|app| app.running).count();
        format!("{} apps on this Mac  ·  {running} running", apps.len())
    }

    pub fn count(&self) -> usize {
        self.matches.len()
    }
    pub fn number(&self) -> usize {
        self.cursor + 1
    }

    pub fn selection(&self) -> Option<Selection> {
        Some(Selection {
            index: *self.matches.get(self.cursor)?,
            revision: self.revision,
        })
    }
    pub fn target(&self) -> Option<&Application> {
        self.list.as_ref()?.get(self.selection()?.index)
    }

    pub(super) fn load(&mut self, apps: Vec<Application>) {
        self.list = Some(apps);
        self.search_changed(self.spoken);
    }

    fn invalidate(&mut self) {
        self.matches.clear();
        self.cursor = 0;
        self.revision += 1;
        self.deadline = None;
        self.spoken = false;
    }

    fn search_changed(&mut self, spoken: bool) {
        self.invalidate();
        self.spoken = spoken;
        self.hint = "";
        let Some(list) = self.list.as_ref() else {
            return;
        };
        let text = command(&self.search.text).to_lowercase();
        let (name, switch) = request(&text);
        let name = key(name);
        if name.is_empty() {
            return;
        }
        let mut possible = vec![];
        let mut inactive = false;
        for (index, app) in list.iter().enumerate() {
            let mut rank = 3;
            for alias in std::iter::once(&app.name).chain(&app.aliases) {
                let candidate = key(alias);
                if candidate == name {
                    rank = 0;
                    break;
                }
                if !spoken && candidate.starts_with(&name) {
                    rank = rank.min(1);
                }
                if !spoken && candidate.contains(&name) {
                    rank = rank.min(2);
                }
            }
            if rank == 3 {
                continue;
            }
            if switch && !app.running {
                inactive |= rank == 0;
                continue;
            }
            possible.push((rank, index));
        }
        possible.sort_unstable();
        if switch && inactive && !possible.iter().any(|(rank, _)| *rank == 0) {
            self.hint = "That app isn’t running. Try “open” instead.";
        } else {
            self.matches = possible.into_iter().map(|(_, i)| i).collect();
            self.hint = match self.count() {
                0 => "No match. Try the full app name.",
                1 if spoken => "Say “open it” to confirm or name a different app.",
                1 => "Press Return to confirm.",
                _ => "Several matches. Use ↑ ↓ to choose, then Return.",
            };
        }
        if spoken && !self.matches.is_empty() {
            self.deadline = Some(Instant::now() + REVIEW);
        }
        self.request_icon();
    }

    pub fn step(&mut self, direction: isize) {
        if self.pending || self.count() < 2 {
            return;
        }
        self.cursor = (self.cursor as isize + direction).rem_euclid(self.count() as isize) as usize;
        self.revision += 1;
        self.request_icon();
    }

    fn request_icon(&mut self) {
        let index = self.selection().map(|s| s.index);
        if self.icon_for == index {
            return;
        }
        self.icon = None;
        self.icon_for = index;
        if let (Some(index), Some(helper)) = (self.icon_for, &mut self.helper) {
            let _ = helper.write_line(&format!("icon {index}"));
        }
    }

    fn expire(&mut self) -> bool {
        if self.deadline.is_some_and(|time| Instant::now() >= time) {
            self.invalidate();
            self.hint = "Preview expired. Choose the app again.";
            return true;
        }
        false
    }

    fn action(&mut self, selected: Selection, voice: bool) -> Option<String> {
        if self.pending
            || self.expire()
            || self.selection() != Some(selected)
            || (voice && (!self.spoken || self.matches.len() != 1))
        {
            return None;
        }
        let operation = if self.target()?.running {
            "switch"
        } else {
            "open"
        };
        self.pending = true;
        self.deadline = None;
        Some(format!("{operation} {}", selected.index))
    }
}

impl Panel {
    pub fn show_apps(&mut self, tx: &mut Tx) {
        self.back();
        let Some(wake) = self.wake.clone() else {
            return;
        };
        match Helper::start("--apps", None, wake) {
            Ok(helper) => {
                self.apps = Some(Apps {
                    helper: Some(helper),
                    ..Apps::default()
                });
                tx.focus_when_shown("search", false);
            }
            Err(_) => self.error = "Rebuild Cueglide to enable app search.".into(),
        }
    }

    pub fn back(&mut self) {
        self.stop();
        self.apps = None;
        self.clear_status();
    }

    pub fn shortcut(&mut self, tx: &mut Tx) {
        if let Some(handle) = &self.handle {
            handle.open();
        }
        if self.apps.is_some() && self.mic != Mic::Off {
            self.back();
        } else if !self.apps.as_ref().is_some_and(|a| a.pending) {
            self.show_apps(tx);
            if self.apps.is_some() {
                self.toggle()
            }
        }
    }

    pub fn typed(&mut self) {
        self.caption = None;
        self.clear_status();
        if let Some(apps) = &mut self.apps
            && !apps.pending
        {
            apps.search_changed(false);
        }
    }

    pub fn app_phrase(&mut self, text: &str) {
        if self.apps.as_ref().is_some_and(|a| a.pending) {
            return;
        }
        let words = command(text).to_lowercase();
        match words.as_str() {
            "stop" | "cancel" | "never mind" | "nevermind" | "go back" | "stop listening" => {
                self.back()
            }
            "open it" | "switch to it" => {
                if self.mic == Mic::Listening
                    && let Some(selected) = self.apps.as_ref().and_then(Apps::selection)
                {
                    self.confirm_app(selected, true);
                }
            }
            _ => {
                if let Some(apps) = &mut self.apps {
                    apps.search.replace_text(text.trim());
                    apps.search_changed(true);
                }
            }
        }
    }

    pub fn confirm_app(&mut self, selected: Selection, voice: bool) {
        if self.caption.is_some() || !matches!(self.mic, Mic::Off | Mic::Listening) {
            return;
        }
        let Some(action) = self.apps.as_mut().and_then(|a| a.action(selected, voice)) else {
            return;
        };
        self.stop();
        let Some(apps) = &mut self.apps else { return };
        #[cfg(test)]
        if apps.helper.is_none() {
            apps.dispatched = Some(action);
            return;
        }
        if !apps
            .helper
            .as_mut()
            .is_some_and(|h| h.write_line(&action).is_ok())
        {
            self.back();
            self.error = "App search ended. Open Apps to try again.".into();
        }
    }

    pub fn poll_apps(&mut self, tx: &mut Tx) -> bool {
        let Some(apps) = &mut self.apps else {
            return false;
        };
        let mut changed = apps.expire();
        while let Some(event) = apps.helper.as_ref().and_then(|h| h.events.try_recv().ok()) {
            match event {
                Event::Catalog(list) => apps.load(list),
                Event::AppIcon { index, pixels } if apps.icon_for == Some(index) => {
                    if let Ok(bytes) = STANDARD.decode(pixels)
                        && bytes.len() == 96 * 96 * 4
                    {
                        apps.icon = Some(Pixels::from_rgba(96, 96, bytes));
                    }
                }
                Event::Done if apps.pending => {
                    self.back();
                    if let Some(handle) = &self.handle {
                        handle.hide();
                    }
                    return true;
                }
                Event::Error(message) => {
                    self.back();
                    self.error = message;
                    return true;
                }
                _ => continue,
            }
            changed = true;
        }
        if let Some(end) = apps.deadline {
            tx.wake_after(end.saturating_duration_since(Instant::now()));
        }
        changed
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expired_selection_is_invalid_even_before_the_next_frame() {
        let mut apps = Apps {
            search: TextEdit::new("Open Example"),
            spoken: true,
            ..Apps::default()
        };
        apps.load(vec![Application {
            name: "Example".into(),
            identifier: "example".into(),
            aliases: vec![],
            running: false,
            folder: "/Applications".into(),
        }]);
        let saved = apps.selection().unwrap();
        apps.deadline = Some(Instant::now() - Duration::from_millis(1));
        assert!(apps.action(saved, true).is_none());
        assert!(apps.action(saved, false).is_none());
        assert!(apps.target().is_none());
    }
}
