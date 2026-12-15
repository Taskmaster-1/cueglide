#![forbid(unsafe_code)]

mod apps;
mod draft;
#[cfg(test)]
mod tests;
mod textedit;
mod ui;

use cueglide::helper::{Event, Helper};
use draft::{Draft, command};
use rune::{AppSpec, Key, KeyEvent, Tx, Waker};
use std::{
    sync::mpsc::{self, Receiver},
    time::Duration,
};

#[derive(Default, PartialEq, Eq, Clone, Copy)]
enum Mic {
    #[default]
    Off,
    Starting,
    Listening,
    Finishing,
}

#[derive(Default)]
struct Panel {
    draft: Draft,
    apps: Option<apps::Apps>,
    handle: Option<rune::AppHandle<Panel>>,
    shortcut_unavailable: bool,
    mic: Mic,
    helper: Option<Helper>,
    wake: Option<Waker>,
    caption: Option<String>,
    levels: [u8; 27],
    notice: &'static str,
    error: String,
    sending: Option<Receiver<bool>>,
    finish_deadline: Option<f64>,
    clock: f64,
}

impl Panel {
    fn toggle(&mut self) {
        if self.apps.as_ref().is_some_and(|apps| apps.pending) {
            return;
        }
        match self.mic {
            Mic::Off => {
                let Some(wake) = self.wake.clone() else {
                    return;
                };
                self.clear_status();
                match Helper::start("--dictate", None, wake) {
                    Ok(helper) => {
                        self.helper = Some(helper);
                        self.mic = Mic::Starting;
                    }
                    Err(_) => self.error = "Rebuild Cueglide to include the speech helper.".into(),
                }
            }
            Mic::Listening => {
                if self.helper.as_mut().is_some_and(|h| h.finish().is_ok()) {
                    self.mic = Mic::Finishing;
                    self.finish_deadline = Some(self.clock + 4.);
                } else {
                    self.stop();
                    self.error = "Speech stopped before the last phrase finished.".into();
                }
            }
            _ => self.stop(),
        }
    }

    fn stop(&mut self) {
        self.helper = None;
        self.mic = Mic::Off;
        self.finish_deadline = None;
        self.caption = None;
        self.draft.cancel_correction();
        self.levels.fill(0);
        self.notice = "";
    }

    fn clear_status(&mut self) {
        self.notice = "";
        self.error.clear();
    }

    fn manual_edit(&mut self) {
        self.clear_status();
        // Ignore the rest of any phrase already in progress.
        self.caption = None;
        self.draft.manual_change();
    }

    fn undo(&mut self) {
        self.manual_edit();
        self.draft.undo();
    }

    fn speech(&mut self, event: Event) {
        if self.mic == Mic::Off {
            return;
        }
        match event {
            Event::Ready if self.mic == Mic::Starting => self.mic = Mic::Listening,
            Event::Level(n) => {
                self.levels.rotate_left(1);
                *self.levels.last_mut().unwrap() = n.min(100);
            }
            Event::Onset => {
                self.clear_status();
                self.caption = Some(String::new());
            }
            Event::Partial(text) if self.caption.is_some() => self.caption = Some(text),
            Event::Final(text) if self.caption.take().is_some() => {
                if self.apps.is_some() {
                    self.app_phrase(&text);
                    return;
                }
                match command(&text).to_ascii_lowercase().as_str() {
                    "stop" | "stop listening" | "stop dictation" => self.stop(),
                    "open in textedit" | "open in text edit" => {
                        self.stop();
                        self.notice = if self.ready() {
                            "Review the draft, then press ⌘↩ to open"
                        } else {
                            "Add some text first"
                        };
                    }
                    _ => self.notice = self.draft.dictate(&text),
                }
            }
            Event::Error(message) => {
                self.stop();
                self.error = message;
            }
            Event::Done => self.stop(),
            _ => {}
        }
    }

    fn poll(&mut self, now: f64, tx: &mut Tx) -> bool {
        self.clock = now;
        let mut changed = self.poll_apps(tx);
        if let Some(handle) = &self.handle
            && !handle.take_shortcut_errors().is_empty()
        {
            self.shortcut_unavailable = true;
            changed = true;
        }
        while let Some(event) = self.helper.as_ref().and_then(|h| h.events.try_recv().ok()) {
            self.speech(event);
            changed = true;
        }
        if let Some(end) = self.finish_deadline {
            if now >= end {
                self.stop();
                self.error = "Last phrase timed out. Check the draft.".into();
                changed = true;
            } else {
                tx.wake_after(Duration::from_secs_f64(end - now));
            }
        }
        if let Some(result) = self.sending.as_ref().map(Receiver::try_recv) {
            match result {
                Err(mpsc::TryRecvError::Empty) => {}
                result => {
                    self.sending = None;
                    if matches!(result, Ok(true)) {
                        self.notice = "Sent to TextEdit";
                    } else {
                        self.error = "Couldn’t open TextEdit. Copy your draft instead.".into();
                    }
                    changed = true;
                }
            }
        }
        changed
    }

    fn ready(&self) -> bool {
        self.apps.is_none()
            && self.caption.is_none()
            && matches!(self.mic, Mic::Off | Mic::Listening)
            && !self.draft.input.text.trim().is_empty()
    }

    fn send(&mut self) {
        if !self.ready() || self.sending.is_some() {
            return;
        }
        let Some(wake) = self.wake.clone() else {
            return;
        };
        self.stop();
        self.clear_status();
        let text = self.draft.input.text.clone();
        let (tx, rx) = mpsc::channel();
        self.sending = Some(rx);
        std::thread::spawn(move || {
            let _ = tx.send(textedit::open(&text).is_ok());
            wake();
        });
    }

    fn copy(&mut self, tx: &mut Tx) {
        if self.ready() {
            self.clear_status();
            tx.copy_then(self.draft.input.text.clone(), |s: &mut Panel, result, _| {
                if result.is_ok() {
                    s.notice = "Copied";
                } else {
                    s.error = "Couldn’t copy the draft. Try again.".into();
                }
            });
        }
    }

    fn key(&mut self, event: &KeyEvent, tx: &mut Tx) -> bool {
        if event.key == Key::Escape {
            self.back();
        } else if let Some(apps) = &mut self.apps {
            match event.key {
                Key::Up => apps.step(-1),
                Key::Down => apps.step(1),
                _ if event.is_command('d') && event.mods.shift && !apps.pending => self.toggle(),
                _ => return false,
            }
        } else if event.is_command('d') && event.mods.shift {
            self.toggle();
        } else if event.is_command('c') && event.mods.shift {
            self.copy(tx);
        } else if event.key == Key::Enter && event.mods.cmd {
            self.send();
        } else if event.is_command('z') && !self.draft.input.focused {
            if event.mods.shift {
                self.manual_edit();
                self.draft.input.redo();
            } else {
                self.undo();
            }
        } else {
            return false;
        }
        true
    }
}

fn main() {
    let spec = AppSpec {
        min_size: Some((510., 232.)),
        setup: Some(|s: &mut Panel, w| s.wake = Some(w)),
        poll: Some(Panel::poll),
        scenes: &[
            ("idle", |_| {}),
            ("draft", |s| {
                s.draft.dictate("Let's meet on Friday at the studio.");
                s.draft
                    .dictate("I'll bring the prints and the new paper samples.");
                s.notice = s.draft.dictate("Replace Friday with Monday.");
            }),
        ],
        ..AppSpec::new("Cueglide", (570., 266.), Panel::default, ui::view)
    };
    let app = rune::App::new(spec)
        .window_options(rune::WindowOptions::default().always_on_top(true))
        .titlebar(rune::Titlebar::new(48.).traffic_lights(18., 17.))
        .global_shortcut("ctrl+alt+space", Panel::shortcut)
        .on_close(|s, _| s.back())
        .on_quit(|s, _| s.back())
        .on_visibility(|s, visible, _| {
            if !visible {
                s.back()
            }
        })
        .on_key_capture(Panel::key);
    let handle = app.handle();
    app.init(move || Panel {
        handle: Some(handle),
        ..Panel::default()
    })
    .run();
}
