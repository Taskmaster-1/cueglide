#![forbid(unsafe_code)]

mod apps;
mod editor;
mod helper;
#[cfg(test)]
mod tests;
mod ui;
use editor::{Command, Editor, Plan, Ticket, parse};
use helper::{Event, Helper};
use rune::{AppSpec, TextEdit, Tx, Waker};
use std::time::Duration;

const FIRST: &str = "Make this a bar chart and move the legend below.";
const CORRECTION: &str = "Actually, put the legend on the right.";
const DELAY: f64 = 5.0;

#[derive(Default, PartialEq, Eq)]
enum Voice {
    #[default]
    Off,
    Starting,
    Listening,
}

#[derive(Default)]
struct Cue {
    desktop: apps::Desktop,
    editor: Editor,
    input: TextEdit,
    last: String,
    notice: String,
    wake: Option<Waker>,
    voice: Voice,
    speech: Option<Helper>,
    phrase: String,
    in_phrase: bool,
    instant: bool,
    cloud: bool,
    confirm: bool,
    planning: Option<(Ticket, Helper)>,
    now: f64,
    deadline: f64,
}

impl Cue {
    fn interrupt(&mut self) -> Ticket {
        self.planning = None;
        self.phrase.clear();
        self.in_phrase = false;
        self.editor.interrupt()
    }
    fn stop(&mut self) {
        self.desktop.preview = None;
        self.speech = None;
        self.voice = Voice::Off;
        self.confirm = false;
        self.interrupt();
        self.notice = "Stopped. No actions pending.".into();
    }
    fn submit(&mut self) {
        let value = self.input.text.trim().to_owned();
        if !value.is_empty() {
            self.input = TextEdit::default();
            self.command(&value, self.cloud);
        }
    }
    fn command(&mut self, value: &str, cloud: bool) {
        let ticket = self.interrupt();
        self.last = value.into();
        self.notice.clear();
        let parsed = parse(value);
        if parsed == Command::Stop {
            self.stop();
            return;
        }
        if self.app_command(value) {
            return;
        }
        if self.desktop.visible && parsed == Command::Unknown {
            self.notice = "Try “Open Calculator” or “Show chart”.".into();
            return;
        }
        self.desktop.visible = false;
        match parsed {
            Command::Stop => unreachable!(),
            Command::Reset => {
                self.editor.reset();
                self.last.clear();
                self.notice = "Chart reset.".into();
            }
            Command::Undo => {
                self.notice = if self.editor.can_undo() {
                    "Undid the last edit."
                } else {
                    "Nothing to undo."
                }
                .into();
                self.editor.undo();
            }
            Command::Edit(plan) => self.apply(ticket, plan),
            Command::Unknown if cloud => self.plan(ticket, value),
            Command::Unknown => self.notice = "Try “line chart” or “move the legend left”.".into(),
        }
    }
    fn apply(&mut self, ticket: Ticket, plan: Plan) {
        if plan.legend.is_none() && plan.plot.is_none() {
            self.notice = "No matching chart edit.".into();
        } else if self.editor.apply(ticket, plan) {
            self.deadline = self.now + DELAY;
            if self.instant {
                self.finish();
            }
            self.notice = if self.editor.chart == ticket.chart {
                "Already set."
            } else {
                "Chart updated."
            }
            .into();
        }
    }
    fn finish(&mut self) {
        if let Some(step) = self.editor.pending
            && self.editor.finish(step)
        {
            self.notice = "Chart updated.".into();
        }
    }
    fn toggle_cloud(&mut self) {
        self.interrupt();
        if self.cloud {
            self.cloud = false;
            self.notice = "Local commands only.".into();
        } else if std::env::var("OPENAI_API_KEY").is_ok_and(|k| !k.trim().is_empty()) {
            self.confirm = !self.confirm;
        } else {
            self.notice = "Launch with OPENAI_API_KEY to enable Terra.".into();
        }
    }
    fn plan(&mut self, ticket: Ticket, value: &str) {
        let Some(wake) = self.wake.clone() else {
            return;
        };
        let payload = serde_json::json!({"chart":ticket.chart,"instruction":value}).to_string();
        match Helper::start("--plan", Some(&payload), wake) {
            Ok(helper) => self.planning = Some((ticket, helper)),
            Err(_) => self.notice = "Couldn’t start the model helper.".into(),
        }
    }
    fn start_voice(&mut self) {
        if self.speech.is_some() {
            self.stop();
            return;
        }
        let Some(wake) = self.wake.clone() else {
            return;
        };
        self.notice.clear();
        match Helper::start("--listen", None, wake) {
            Ok(helper) => {
                self.speech = Some(helper);
                self.voice = Voice::Starting;
            }
            Err(_) => self.notice = "Run scripts/build-app to include voice support.".into(),
        }
    }

    fn speech_event(&mut self, event: Event) {
        match event {
            Event::Ready if self.voice == Voice::Starting => self.voice = Voice::Listening,
            Event::Error(message) => {
                self.stop();
                self.notice = message;
            }
            _ if self.voice != Voice::Listening => {}
            Event::Onset => {
                // Pause on voice detection, before text is decoded. Revoke any
                // queued result, including the first step of a cloud request.
                self.interrupt();
                self.in_phrase = true;
                self.notice.clear();
            }
            Event::Partial(text) if self.in_phrase => {
                if parse(&text) == Command::Stop {
                    self.stop();
                } else {
                    self.phrase = text;
                }
            }
            Event::Final(text) if self.in_phrase => {
                // A manual command can already have superseded this segment.
                // No second silence timer after the recognizer's endpoint.
                let clean = text.trim_matches(|c: char| !c.is_alphanumeric());
                if clean.is_empty() || clean.eq_ignore_ascii_case("actually") {
                    self.interrupt();
                    self.desktop.preview = None;
                    self.notice = "Waiting for your correction.".into();
                } else {
                    self.command(&text, self.cloud);
                }
            }
            _ => {}
        }
    }

    fn tick(&mut self, now: f64) -> bool {
        let old_secs = self.remaining();
        self.now = now;
        let mut changed = self.poll_desktop();
        while let Some(event) = self.speech.as_ref().and_then(|s| s.events.try_recv().ok()) {
            self.speech_event(event);
            changed = true;
        }
        if let Some((ticket, event)) = self
            .planning
            .as_ref()
            .and_then(|(t, h)| h.events.try_recv().ok().map(|e| (*t, e)))
        {
            self.planning = None;
            match event {
                Event::Plan(data) => match serde_json::from_str(&data) {
                    Ok(plan) => self.apply(ticket, plan),
                    Err(_) => self.notice = "Model returned an unsupported edit.".into(),
                },
                Event::Error(message) => self.notice = message,
                _ => self.notice = "Unexpected planner response.".into(),
            }
            changed = true;
        }
        if self.editor.pending.is_some() && now >= self.deadline {
            self.finish();
            changed = true;
        }
        changed || old_secs != self.remaining()
    }
    fn remaining(&self) -> u32 {
        if let Some(preview) = self.desktop.preview {
            (preview.until - self.now).ceil() as u32
        } else if self.editor.pending.is_some() {
            (self.deadline - self.now).ceil() as u32
        } else {
            0
        }
    }
    fn poll(&mut self, now: f64, tx: &mut Tx) -> bool {
        let changed = self.tick(now);
        if self.desktop.preview.is_some() || self.editor.pending.is_some() {
            let end = self
                .desktop
                .preview
                .map_or(self.deadline, |preview| preview.until);
            let next = end - now - (self.remaining() as f64 - 1.0);
            tx.wake_after(Duration::from_secs_f64(next.max(0.001)));
        }
        changed
    }
}

fn main() {
    let spec = AppSpec {
        min_size: Some((900., 665.)),
        setup: Some(|s: &mut Cue, w| s.wake = Some(w)),
        poll: Some(Cue::poll),
        scenes: &[
            ("apps", |s| s.command("Open Calculator", false)),
            ("pending", |s| s.command(FIRST, false)),
            ("corrected", |s| {
                s.command(FIRST, false);
                s.command(CORRECTION, false);
            }),
            ("bottom", |s| {
                s.command(FIRST, false);
                s.finish();
            }),
        ],
        ..AppSpec::new("Cueglide", (1040., 730.), Cue::default, ui::view)
    };
    rune::App::new(spec)
        .on_close(|s, _| s.stop())
        .on_quit(|s, _| s.stop())
        .on_key_capture(|s, event, _| {
            if event.key == rune::Key::Escape {
                s.stop();
                true
            } else {
                false
            }
        })
        .run();
}
