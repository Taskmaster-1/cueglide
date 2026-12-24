//! A voice turn owns its own pipes. Closing them discards late speech,
// model output, and approvals together. The idle helper has no audio tap.
use crate::{Event, Helper, Mic, Panel, answer, command};
use rune::Tx;
use std::time::{Duration, Instant};

// The helper also checks this budget before it starts a task.
const MAX_STEPS: u8 = 12;
const FOLLOW_UP_MS: u64 = 12_000;
// After a quick command there may be more to the sentence.
const DONE_MS: u64 = 3_000;
// The helper reports at least every 15 seconds while it works on screen.
const STEP_MS: u64 = 75_000;
const LIVE_LIMIT: Duration = Duration::from_secs(120);

pub const SMALL: (f32, f32) = (54., 54.);
pub const EDITOR: (f32, f32) = (570., 266.);

#[derive(Default, Debug, PartialEq)]
pub enum State {
    #[default]
    Idle,
    Listening,
    Thinking,
    /// What the model watching the screen is doing right now.
    Screen(String),
    Review(String),
    Applying,
    /// Its closing words. A follow-up can start right away.
    Answer(String),
    Done,
    Notice(String),
}

#[derive(Default)]
pub struct Companion {
    pub compact: bool,
    pub state: State,
    standby: Option<Helper>,
    control: Option<Helper>,
    parked: Option<(Helper, Instant)>,
    advances: u8,
    live_until: Option<Instant>,
    needs_begin: bool,
    preview: Option<(String, Instant)>,
    correcting: bool,
    // This session can watch the screen. Speech goes to it as it comes, and it
    // decides what the words mean for the task in progress.
    screen: bool,
    // Phrases it has not taken in yet. Anything it sends before that is stale.
    unheard: u8,
    // An answer or a question that arrived in the middle of a phrase.
    held: Option<Event>,
    cued: bool,
    // When the task was last told to wait for the end of a phrase.
    paused: Option<Instant>,
    // The microphone was told to wait for whole sentences.
    patient: bool,
    until: Option<Instant>,
    size: Option<(f32, f32)>,
    #[cfg(test)]
    commands: Vec<String>,
}

impl Companion {
    pub fn size(&self) -> (f32, f32) {
        if !self.compact {
            return EDITOR;
        }
        match &self.state {
            State::Review(text) if text.contains('\n') || text.chars().count() > 62 => (368., 178.),
            State::Review(_) => (364., 92.),
            State::Answer(raw) => {
                // Room for the words and their sources. Longer answers scroll.
                let answer = answer::read(raw);
                let lines = answer.text.lines().map(|l| 1 + l.chars().count() / 38);
                let lines = lines.sum::<usize>().max(1);
                let height = 22. + 16.5 * lines as f32;
                match (lines, answer.links.is_empty()) {
                    (1, true) => (360., SMALL.1),
                    (_, true) => (360., height.min(178.)),
                    _ => (360., (height + 25.).min(178.)),
                }
            }
            State::Notice(_) => (354., 84.),
            State::Screen(_) => (340., 54.),
            _ => SMALL,
        }
    }

    pub fn live(&self) -> bool {
        self.live_until.is_some()
    }

    fn busy(&self) -> bool {
        matches!(
            self.state,
            State::Thinking | State::Applying | State::Screen(_)
        )
    }

    fn enter(&mut self, state: State, millis: u64) {
        // A task on screen may outlast the hands-free session it began in.
        let end = match state {
            State::Screen(_) | State::Answer(_) => None,
            State::Review(_) if self.screen => None,
            _ => self.live_until,
        };
        self.state = state;
        let expiry = Instant::now() + Duration::from_millis(millis);
        self.until = Some(end.map_or(expiry, |end| end.min(expiry)));
    }
}

// The helper keeps the same list. A partial can only pause a task.
fn opens_with_cue(phrase: &str) -> bool {
    let first = phrase.split_whitespace().next().unwrap_or_default();
    matches!(
        first
            .trim_matches(|c: char| !c.is_alphanumeric())
            .to_lowercase()
            .as_str(),
        "actually" | "no" | "wait" | "instead" | "stop" | "hey" | "cueglide"
    )
}

// Said to oneself, and no reason to change anything. “Okay” can be a reply.
fn is_aside(phrase: &str, asked: bool) -> bool {
    phrase
        .split(|c: char| !c.is_alphanumeric() && c != '\'' && c != '’')
        .filter(|word| !word.is_empty())
        .all(|word| match word.to_lowercase().as_str() {
            "yeah" | "yes" | "yep" | "ok" | "okay" | "alright" | "right" => !asked,
            "good" | "great" | "nice" | "cool" | "perfect" | "wow" | "thanks" | "thank" | "you"
            | "so" | "well" | "and" | "hmm" | "hm" | "mm" | "mhm" | "uh" | "um" | "ah" | "oh" => {
                true
            }
            _ => false,
        })
}

impl Panel {
    pub fn warm(&mut self) {
        if self.agent.standby.is_none()
            && (self.helper.is_none() || self.agent.live())
            && let Some(wake) = self.wake.clone()
        {
            self.agent.standby = Helper::start("--standby", None, wake).ok();
        }
    }

    fn listen_once(&mut self) -> Result<(), ()> {
        #[cfg(test)]
        if self.wake.is_none() {
            self.mic = Mic::Listening;
            return Ok(());
        }
        self.warm();
        let mut helper = self.agent.standby.take().ok_or(())?;
        helper.write_line("listen").map_err(|_| ())?;
        self.helper = Some(helper);
        self.mic = Mic::Starting;
        self.agent.patient = false;
        Ok(())
    }

    // The microphone says when everything before this moment is behind it.
    fn listen_anew(&mut self) -> Result<(), ()> {
        if self.agent.screen
            && self.mic == Mic::Listening
            && let Some(helper) = &mut self.helper
            && helper.write_line("again").is_ok()
        {
            self.caption = None;
            self.mic = Mic::Starting;
            return Ok(());
        }
        self.stop();
        self.listen_once()
    }

    // New words make a running task think again, so it should get whole
    // sentences. A new request can start with its first few words.
    fn set_pace(&mut self) {
        let patient = self.agent.screen && self.agent.busy();
        if patient == self.agent.patient || self.mic == Mic::Off {
            return;
        }
        self.agent.patient = patient;
        let pace = if patient { "busy" } else { "free" };
        #[cfg(test)]
        self.agent.commands.push(pace.to_string());
        if let Some(helper) = &mut self.helper {
            let _ = helper.write_line(pace);
        }
    }

    pub fn collapse(&mut self) {
        self.back();
        self.agent.compact = true;
        self.agent.control = None;
        self.agent.parked = None;
        self.agent.advances = 0;
        self.agent.live_until = None;
        self.agent.needs_begin = false;
        self.agent.preview = None;
        self.agent.correcting = false;
        self.agent.screen = false;
        self.agent.unheard = 0;
        self.agent.held = None;
        self.agent.state = State::Idle;
        self.agent.until = None;
    }

    // Keep a finished helper for a minute, so a follow-up can pick up from it.
    fn park(&mut self) {
        let finished = self.agent.control.take();
        self.collapse();
        self.agent.parked = finished.map(|h| (h, Instant::now() + Duration::from_secs(60)));
    }

    pub fn feedback(&mut self, text: impl Into<String>) {
        self.collapse();
        self.agent.enter(State::Notice(text.into()), 4800);
        self.warm();
    }

    pub fn editor(&mut self) {
        self.collapse();
        self.agent.compact = false;
        self.agent.standby = None;
    }

    pub fn engage(&mut self) {
        if matches!(self.agent.state, State::Answer(_)) && self.agent.unheard == 0 {
            self.park();
            self.warm();
            return;
        }
        if !matches!(
            self.agent.state,
            State::Idle | State::Done | State::Notice(_)
        ) {
            self.collapse();
            self.warm();
            return;
        }
        if self.agent.control.is_some() {
            self.park();
        }
        let previous = self.agent.parked.take();
        self.collapse();
        let ready = self.start_control(previous);
        if !ready || self.listen_once().is_err() {
            self.feedback("Voice is unavailable. Rebuild Cueglide.");
            return;
        }
        self.agent.enter(State::Listening, 20_000);
    }

    fn start_control(&mut self, previous: Option<(Helper, Instant)>) -> bool {
        // Reacquire the foreground app on each click. No speech or approvals
        // can be carried over from the last successful task.
        if let Some(wake) = self.wake.clone() {
            self.agent.control = previous
                .and_then(|(mut helper, until)| {
                    (until > Instant::now() && helper.write_line("begin").is_ok()).then_some(helper)
                })
                .or_else(|| {
                    let mut helper = Helper::start("--session", None, wake).ok()?;
                    helper.write_line("begin").ok()?;
                    Some(helper)
                });
        }
        self.agent.control.is_some() || (cfg!(test) && self.wake.is_none())
    }

    pub fn approve(&mut self) {
        if !matches!(self.agent.state, State::Review(_)) || self.expired() {
            return;
        }
        if !self.agent.live() && !self.agent.screen {
            self.stop();
        }
        self.agent.enter(State::Applying, 6000);
        self.tell_control("confirm");
        self.warm();
    }

    fn tell_control(&mut self, line: &str) {
        #[cfg(test)]
        if self.agent.control.is_none() {
            self.agent.commands.push(line.to_string());
            return;
        }
        if !self
            .agent
            .control
            .as_mut()
            .is_some_and(|h| h.write_line(line).is_ok())
        {
            // It may have said why just before it closed.
            let reason = self.agent.control.as_ref().and_then(|helper| {
                helper.events.try_iter().find_map(|event| match event {
                    Event::Error(message) => Some(message),
                    _ => None,
                })
            });
            self.feedback(reason.unwrap_or("The task ended. Try again.".into()));
        }
    }

    fn deadline(&self) -> Option<Instant> {
        // Never cut off a reply to something the helper said.
        let replying = match self.agent.state {
            State::Listening => self.caption.is_some(),
            // The helper has to take in the words, too.
            State::Done => self.caption.is_some() || self.agent.unheard > 0,
            State::Answer(_) | State::Review(_) => {
                self.agent.screen && (self.caption.is_some() || self.agent.unheard > 0)
            }
            _ => false,
        };
        let extra = Duration::from_secs(if replying { 20 } else { 0 });
        self.agent.until.map(|end| end + extra)
    }

    pub fn expired(&self) -> bool {
        self.deadline().is_some_and(|end| Instant::now() >= end)
    }

    pub fn command_onset(&mut self) {
        self.agent.preview = None;
        self.agent.cued = false;
        if self.agent.screen && self.agent.busy() {
            // Pause the task while the user speaks.
            self.tell_control("hold");
            self.agent.paused = Some(Instant::now());
        }
        // Bind a hands-free follow-up to the app active when speech starts,
        // which may differ from the app at the end of the preceding task.
        if self.agent.live() && self.agent.state == State::Listening {
            self.agent.enter(State::Listening, 20_000);
        }
        if self.agent.needs_begin {
            self.agent.needs_begin = false;
            self.tell_control("begin");
        }
    }

    fn interrupt(&mut self) {
        self.agent.control = None;
        self.agent.advances = 0;
        self.agent.correcting = true;
        self.agent.enter(State::Listening, FOLLOW_UP_MS);
    }

    // The only messages allowed before the transcript is final are bounded,
    // read-only hints. Tabs delimit the protocol and cannot come from speech.
    fn preview_hint(&mut self, raw: &str) -> Option<String> {
        if self.agent.state != State::Listening
            || self.agent.correcting
            || self.expired()
            || raw.len() > 512
        {
            return None;
        }
        let words = raw.split_whitespace().collect::<Vec<_>>().join(" ");
        let lower = words.to_lowercase();
        if ![
            "help me ",
            "open ",
            "launch ",
            "rewrite ",
            "make this ",
            "make it ",
            "summarize ",
            "translate ",
            "fix ",
            "rephrase ",
        ]
        .iter()
        .any(|prefix| lower.starts_with(prefix))
        {
            return None;
        }
        let now = Instant::now();
        if let Some((previous, time)) = &self.agent.preview
            && (words == *previous || now.duration_since(*time) < Duration::from_millis(125))
        {
            return None;
        }
        self.agent.preview = Some((words.clone(), now));
        Some(format!("preview\t{words}"))
    }

    pub fn voice_partial(&mut self, raw: &str) {
        if let Some(hint) = self.preview_hint(raw)
            && let Some(helper) = self.agent.control.as_mut()
        {
            let _ = helper.write_line(&hint);
        }
        if self.agent.screen {
            // The task is already paused, unless sound is playing. Then a cue
            // word shows who is speaking. Only finished words change anything.
            if self.agent.busy() {
                let is_long = (self.agent.paused)
                    .is_some_and(|start| start.elapsed() > Duration::from_secs(5));
                if !self.agent.cued && opens_with_cue(raw) {
                    self.agent.cued = true;
                    self.tell_control("wait");
                } else if is_long {
                    // It goes on by itself if it hears nothing for a while.
                    self.agent.paused = Some(Instant::now());
                    self.tell_control(if self.agent.cued { "wait" } else { "hold" });
                }
            }
            return;
        }
        if !self.agent.live() {
            return;
        }
        let words = command(raw).to_lowercase();
        if matches!(words.as_str(), "stop" | "stop listening" | "cancel") {
            self.collapse();
            self.warm();
        } else if matches!(
            self.agent.state,
            State::Thinking | State::Applying | State::Review(_)
        ) && words
            .split_whitespace()
            .next()
            .is_some_and(|first| matches!(first.trim_end_matches(','), "actually" | "instead"))
        {
            // A partial can revoke work, never start or approve it.
            self.interrupt();
        }
    }

    fn replace_task(&mut self, replacement: &str) {
        if self.agent.live() {
            self.interrupt();
            self.agent.correcting = false;
        } else {
            self.collapse();
        }
        if self.start_control(None) {
            self.agent.enter(State::Thinking, 15_000);
            self.tell_control(replacement);
            self.warm();
        } else {
            self.feedback("Couldn’t start a new task.");
        }
    }

    fn follow_up(&mut self) {
        // A new stream stops the tail of a previous phrase from becoming
        // a command after the active job finishes.
        self.stop();
        self.agent.advances = 0;
        self.agent.needs_begin = true;
        self.agent.enter(State::Listening, FOLLOW_UP_MS);
        if self.listen_once().is_err() {
            self.feedback("Couldn’t resume listening.");
        }
    }

    pub fn voice_command(&mut self, raw: &str) {
        if self.expired() {
            self.collapse();
            return;
        }
        let text = raw.split_whitespace().collect::<Vec<_>>().join(" ");
        let words = command(&text).to_lowercase();
        let is_nothing = match &self.agent.state {
            _ if words.is_empty() => true,
            State::Answer(answer) => is_aside(&text, true) && !answer.contains('?'),
            State::Done => is_aside(&text, false),
            _ => self.agent.screen && self.agent.busy() && is_aside(&text, false),
        };
        if is_nothing {
            if self.agent.screen && self.agent.busy() {
                self.tell_control("resume");
            }
            return;
        }
        if matches!(
            words.as_str(),
            "stop" | "stop listening" | "cancel" | "never mind" | "nevermind"
        ) {
            self.collapse();
            self.warm();
            return;
        }
        let answered = matches!(self.agent.state, State::Answer(_) | State::Done);
        if self.agent.screen && self.agent.state != State::Listening && !answered {
            let kind = match self.agent.state {
                State::Review(_) => "reply",
                _ => "say",
            };
            self.pass_on(kind, &text);
            return;
        }
        let review = matches!(self.agent.state, State::Review(_));
        let busy = matches!(self.agent.state, State::Thinking | State::Applying);
        if review || self.agent.correcting || (busy && self.agent.live()) {
            if review && matches!(words.as_str(), "confirm" | "apply it" | "apply" | "do it") {
                self.approve();
            } else if self.agent.live() && matches!(words.as_str(), "actually" | "instead") {
                self.interrupt();
                self.agent.correcting = false;
                if !self.start_control(None) {
                    self.feedback("Couldn’t start a new task.");
                }
            } else if let Some((prefix, replacement)) = text.split_once(' ')
                && matches!(
                    prefix.trim_end_matches(',').to_lowercase().as_str(),
                    "actually" | "instead"
                )
                && replacement.contains(' ')
                && !matches!(
                    command(replacement).to_lowercase().as_str(),
                    "do it" | "apply it" | "never mind"
                )
            {
                self.replace_task(replacement);
            } else if review || self.agent.correcting {
                self.feedback("Cancelled. Start again to change your request.");
            }
            return;
        }
        if self.agent.state != State::Listening && !answered {
            return;
        }
        match words.as_str() {
            "keep listening" | "stay with me" => {
                self.agent.needs_begin |= answered;
                self.agent
                    .live_until
                    .get_or_insert_with(|| Instant::now() + LIVE_LIMIT);
                self.agent.enter(State::Listening, FOLLOW_UP_MS);
                self.warm();
                return;
            }
            "actually" | "please" | "hey" | "um" | "uh" => return,
            "show draft" | "open draft" | "show editor" | "start dictation" => {
                self.editor();
                if words == "start dictation" {
                    self.toggle()
                }
                return;
            }
            // This can answer a question the model just asked.
            _ if answered => {
                self.pass_on("say", &text);
                return;
            }
            "confirm" | "apply it" | "apply" | "do it" => {
                self.feedback("Nothing is waiting for confirmation.");
                return;
            }
            _ => {}
        }
        if self.agent.live() && self.agent.screen {
            // It could be a video talking. The helper can tell.
            self.pass_on("say", &text);
            return;
        }
        // There can be more to the sentence, and a task on screen takes it in.
        if !self.agent.live() && !self.agent.screen {
            self.stop();
        }
        self.agent.enter(State::Thinking, 15_000);
        self.tell_control(&text);
        self.warm();
    }

    fn pass_on(&mut self, kind: &str, text: &str) {
        self.agent.unheard = self.agent.unheard.saturating_add(1);
        self.tell_control(&format!("{kind}\t{text}"));
    }

    fn ask(&mut self, question: String, millis: u64) {
        self.agent.enter(State::Review(question), millis);
        // Only audio captured *after* the proposal can approve it.
        if self.listen_anew().is_err() {
            self.feedback("Couldn’t start confirmation. Task stopped.");
        }
    }

    fn keep_listening(&mut self) {
        if self.mic == Mic::Off && self.listen_once().is_err() {
            self.feedback("Couldn’t resume listening.");
        }
    }

    // What the user says and what the helper sends can cross on the way.
    // Anything that ended a turn before it heard the latest words is stale.
    fn screen_event(&mut self, event: Event) {
        let stale = self.agent.unheard > 0;
        match event {
            Event::Heard => {
                self.agent.unheard = self.agent.unheard.saturating_sub(1);
                if matches!(self.agent.state, State::Review(_)) {
                    self.agent.enter(State::Applying, 6000);
                }
                // It works on that now, and says what it does in a moment.
                if matches!(self.agent.state, State::Done | State::Answer(_)) {
                    let end = Instant::now() + Duration::from_secs(6);
                    self.agent.until = self.agent.until.map(|until| until.max(end));
                }
            }
            Event::Step(step) => {
                self.agent.enter(State::Screen(step), STEP_MS);
                self.keep_listening();
            }
            Event::Review(_) | Event::Answer(_) | Event::Done if stale => {}
            Event::Review(question) => self.ask(question, 60_000),
            Event::Answer(answer) => {
                let window = FOLLOW_UP_MS + 45 * answer.chars().count().min(400) as u64;
                let end = Instant::now() + Duration::from_millis(window);
                self.agent.live_until = self.agent.live_until.map(|live| live.max(end));
                self.agent.advances = 0;
                self.agent.enter(State::Answer(answer), window);
                self.keep_listening();
            }
            Event::Done if self.agent.live() => self.follow_up(),
            Event::Done => {
                self.agent.advances = 0;
                self.agent.enter(State::Done, DONE_MS);
                self.keep_listening();
            }
            Event::Advance if self.agent.busy() && self.agent.advances < MAX_STEPS - 1 => {
                self.agent.advances += 1;
                self.agent.enter(State::Thinking, 15_000);
                self.tell_control("next");
            }
            Event::Typing if self.agent.busy() => {
                let state = std::mem::take(&mut self.agent.state);
                self.agent.enter(state, 6000);
            }
            Event::Error(message) => self.feedback(message),
            _ => self.feedback("Unexpected task response."),
        }
    }

    fn control_event(&mut self, event: Event) {
        let running = self.agent.busy();
        if running && self.expired() {
            self.feedback("Timed out. Check the current app.");
            return;
        }
        if matches!(event, Event::Screen) {
            self.agent.screen = true;
            return;
        }
        if self.agent.screen {
            self.screen_event(event);
            return;
        }
        match event {
            // No following action can start after cancellation, while a review
            // is awaiting approval, or past the step limit.
            Event::Advance if running && self.agent.advances < MAX_STEPS - 1 => {
                self.agent.advances += 1;
                self.agent.enter(State::Thinking, 15_000);
                self.tell_control("next");
            }
            // A long literal is still in flight. This never approves another action.
            Event::Typing if self.agent.state == State::Applying => {
                self.agent.enter(State::Applying, 6000);
            }
            Event::Review(message) if self.agent.state == State::Thinking => {
                self.ask(message, 20_000);
            }
            Event::Done if running && self.agent.live() => self.follow_up(),
            Event::Done if running => {
                self.park();
                self.agent.enter(State::Done, 650);
            }
            Event::Error(message) => self.feedback(message),
            _ => self.feedback("Unexpected task response."),
        }
    }

    // Let an interruption finish before advancing, presenting a review
    // or treating an old completion as a new opportunity to listen.
    fn next_event(&mut self) -> Option<Event> {
        let speaking = self.caption.is_some();
        if speaking && self.agent.live() && !self.agent.screen {
            return None;
        }
        if !speaking && let Some(event) = self.agent.held.take() {
            return Some(event);
        }
        loop {
            let event = self.agent.control.as_ref()?.events.try_recv().ok()?;
            let ends_turn = matches!(event, Event::Review(_) | Event::Answer(_) | Event::Done);
            if !(speaking && self.agent.screen && ends_turn) {
                return Some(event);
            }
            self.agent.held = Some(event);
        }
    }

    pub fn poll_companion(&mut self, tx: &mut Tx) -> bool {
        let mut changed = false;
        if self.expired() {
            match self.agent.state {
                State::Thinking | State::Applying => {
                    self.feedback("Timed out. Check the current app.");
                }
                State::Screen(_) => self.feedback("Stopped responding. Check the screen."),
                State::Done if !self.agent.screen => {
                    self.agent.state = State::Idle;
                    self.agent.until = None;
                }
                State::Done | State::Answer(_) if self.agent.unheard == 0 => {
                    self.park();
                    self.warm();
                }
                _ => {
                    self.collapse();
                    self.warm();
                }
            }
            changed = true;
        }
        while let Some(event) = self.next_event() {
            self.control_event(event);
            changed = true;
        }
        if let Some((_, expiry)) = &self.agent.parked {
            let left = expiry.saturating_duration_since(Instant::now());
            if left.is_zero() {
                self.agent.parked = None;
            } else {
                tx.wake_after(left);
            }
        }
        if let Some(deadline) = self.deadline() {
            tx.wake_after(deadline.saturating_duration_since(Instant::now()));
        }
        self.set_pace();
        let size = self.agent.size();
        if self.agent.size != Some(size) {
            self.agent.size = Some(size);
            tx.resize_window_instant(size);
            changed = true;
        }
        changed
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rune::{Env, Runtime};

    fn listener() -> Panel {
        let mut s = Panel::default();
        s.agent.compact = true;
        s.agent.enter(State::Listening, 20_000);
        s.mic = Mic::Listening;
        s
    }

    fn phrase(s: &mut Panel, words: &str) {
        s.speech(Event::Onset);
        s.speech(Event::Final(words.to_owned()));
    }

    #[test]
    fn hands_free_rebinds_once_and_drops_pending_approval_on_interruption() {
        let mut s = listener();
        phrase(&mut s, "Keep listening.");
        assert!(s.agent.live());
        phrase(&mut s, "Scroll down");
        assert!(s.mic == Mic::Listening);
        phrase(&mut s, "Click Send");
        assert_eq!(s.agent.commands, ["Scroll down"]);
        s.control_event(Event::Done);
        assert_eq!(s.agent.state, State::Listening);
        phrase(&mut s, "Click Submit");
        s.control_event(Event::Review("Click Submit?".into()));
        s.speech(Event::Onset);
        s.speech(Event::Partial("Actually,".into()));
        s.approve();
        assert!(s.agent.correcting);
        s.speech(Event::Final("Actually, type Friday".into()));
        assert_eq!(s.agent.state, State::Thinking);
        assert_eq!(
            s.agent.commands,
            ["Scroll down", "begin", "Click Submit", "type Friday"]
        );
        s.control_event(Event::Review("Type Friday?".into()));
        phrase(&mut s, "confirm");
        s.control_event(Event::Typing);
        assert!(s.mic == Mic::Listening);
        s.speech(Event::Onset);
        s.speech(Event::Partial("Stop".into()));
        assert!(s.mic == Mic::Off && !s.agent.live());
        phrase(&mut s, "Confirm");
        assert_eq!(s.agent.state, State::Idle);
        assert_eq!(s.agent.commands.len(), 5);
    }

    #[test]
    fn hands_free_lifetime_caps_even_active_tasks() {
        let mut s = listener();
        phrase(&mut s, "Keep listening");
        let end = Instant::now() + Duration::from_secs(3);
        s.agent.live_until = Some(end);
        phrase(&mut s, "Click Export");
        assert_eq!(s.agent.until, Some(end));
        s.control_event(Event::Review("Click Export?".into()));
        assert_eq!(s.agent.until, Some(end));
        s.agent.until = Some(Instant::now());
        phrase(&mut s, "Confirm");
        assert_eq!(s.agent.commands, ["Click Export"]);
        assert!(!s.agent.live() && s.mic == Mic::Off);
    }

    // A task on screen, one step in.
    fn watching() -> Panel {
        let mut s = listener();
        s.control_event(Event::Screen);
        phrase(&mut s, "Move the call to Monday");
        s.control_event(Event::Step("Looking at your screen".into()));
        assert!(s.mic == Mic::Listening);
        assert_eq!(s.agent.commands, ["Move the call to Monday"]);
        s.agent.commands.clear();
        s
    }

    #[test]
    fn speaking_pauses_a_task_on_screen_and_changes_it() {
        let mut s = watching();
        s.speech(Event::Onset);
        s.speech(Event::Partial("No".into()));
        s.speech(Event::Partial("No, make it".into()));
        s.speech(Event::Final("No, make it Friday".into()));
        assert_eq!(
            s.agent.commands,
            ["hold", "wait", "say\tNo, make it Friday"]
        );
        // These left before the correction arrived.
        s.control_event(Event::Answer("It’s on Monday.".into()));
        s.control_event(Event::Review("Send the invite?".into()));
        assert!(matches!(s.agent.state, State::Screen(_)));
        s.control_event(Event::Heard);
        s.control_event(Event::Step("“No, make it Friday”".into()));
        s.control_event(Event::Answer("It’s on Friday.".into()));
        assert_eq!(s.agent.state, State::Answer("It’s on Friday.".into()));
        assert!(s.mic == Mic::Listening);

        // A cough, and a word that only starts like a command.
        let mut s = watching();
        phrase(&mut s, "");
        assert_eq!(s.agent.commands, ["hold", "resume"]);
        s.speech(Event::Onset);
        s.speech(Event::Partial("Stop".into()));
        assert!(matches!(s.agent.state, State::Screen(_)));
        s.speech(Event::Final("Stop after the first one".into()));
        assert_eq!(s.agent.commands[4], "say\tStop after the first one");
        phrase(&mut s, "Stop.");
        assert_eq!(s.agent.state, State::Idle);
        assert!(s.mic == Mic::Off);
    }

    #[test]
    fn the_rest_of_a_sentence_can_follow_a_quick_command() {
        let mut s = listener();
        s.control_event(Event::Screen);
        phrase(&mut s, "Open Brave");
        assert!(s.mic == Mic::Listening);
        s.set_pace();
        s.control_event(Event::Done);
        s.set_pace();
        assert!(s.agent.state == State::Done && s.mic == Mic::Listening);
        phrase(&mut s, "Okay.");
        phrase(&mut s, "And go to YouTube");
        assert_eq!(
            s.agent.commands,
            ["Open Brave", "busy", "free", "say\tAnd go to YouTube"]
        );
        // The check mark stays until the helper has taken in the words.
        s.control_event(Event::Done);
        s.agent.until = Some(Instant::now() - Duration::from_secs(1));
        assert!(s.agent.unheard > 0 && !s.expired());
        s.control_event(Event::Heard);
        assert!(s.agent.unheard == 0 && !s.expired());
        s.control_event(Event::Step("Opening YouTube".into()));
        assert!(matches!(s.agent.state, State::Screen(_)));

        // A phrase that began in time counts. Time also runs out in silence.
        let mut s = listener();
        s.speech(Event::Onset);
        s.agent.until = Some(Instant::now() - Duration::from_secs(1));
        s.speech(Event::Final("Open Calendar".into()));
        assert_eq!(s.agent.commands, ["Open Calendar"]);
    }

    #[test]
    fn words_to_oneself_change_nothing() {
        let mut s = watching();
        for aside in ["Yeah.", "Hmm.", "Okay, good.", "So,", "Thank you."] {
            phrase(&mut s, aside);
        }
        assert_eq!(s.agent.commands, ["hold", "resume"].repeat(5));
        s.agent.commands.clear();
        phrase(&mut s, "No");
        phrase(&mut s, "Okay, close it");
        assert_eq!(
            s.agent.commands,
            ["hold", "say\tNo", "hold", "say\tOkay, close it"]
        );
        s.agent.commands.clear();
        // “Yes” can be a reply, and “thanks” is one only to a question.
        s.agent.unheard = 0;
        s.control_event(Event::Answer("I can send it too.".into()));
        phrase(&mut s, "Thanks.");
        assert!(s.agent.commands.is_empty());
        phrase(&mut s, "Yes.");
        assert_eq!(s.agent.commands, ["say\tYes."]);
        s.agent.unheard = 0;
        s.control_event(Event::Answer("How does it look?".into()));
        phrase(&mut s, "Great.");
        assert_eq!(s.agent.commands[1], "say\tGreat.");
    }

    #[test]
    fn a_long_sentence_keeps_the_task_waiting() {
        let mut s = watching();
        s.speech(Event::Onset);
        s.speech(Event::Partial("Now go to the".into()));
        assert_eq!(s.agent.commands, ["hold"]);
        s.agent.paused = Some(Instant::now() - Duration::from_secs(6));
        s.speech(Event::Partial("Now go to the second".into()));
        s.speech(Event::Partial("Now go to the second one".into()));
        assert_eq!(s.agent.commands, ["hold", "hold"]);
    }

    #[test]
    fn only_replies_to_a_visible_question_can_approve_a_step() {
        let mut s = watching();
        s.control_event(Event::Review("Click “Send” in Mail?".into()));
        phrase(&mut s, "Confirm");
        assert_eq!(s.agent.commands, ["reply\tConfirm"]);
        s.control_event(Event::Heard);
        assert_eq!(s.agent.state, State::Applying);
        s.control_event(Event::Step("Clicking “Send”".into()));
        s.agent.commands.clear();
        phrase(&mut s, "confirm");
        assert_eq!(s.agent.commands, ["hold", "say\tconfirm"]);

        // The button works too, and the microphone stays on for corrections.
        let mut s = watching();
        s.control_event(Event::Review("Click “Send” in Mail?".into()));
        s.approve();
        s.approve();
        assert_eq!(s.agent.commands, ["confirm"]);
        assert!(s.mic == Mic::Listening);
        s.control_event(Event::Step("Clicking “Send”".into()));
        s.control_event(Event::Review("Click “Delete” in Mail?".into()));
        phrase(&mut s, "Cancel");
        assert_eq!(s.agent.state, State::Idle);
        assert_eq!(s.agent.commands, ["confirm"]);
    }

    #[test]
    fn an_answer_invites_a_follow_up_and_then_closes() {
        let mut s = watching();
        s.control_event(Event::Answer("Want me to send it?".into()));
        phrase(&mut s, "Do it");
        assert_eq!(s.agent.commands, ["say\tDo it"]);
        // The reply is on its way, so the window can't close on it.
        s.agent.until = Some(Instant::now() - Duration::from_secs(1));
        assert!(!s.expired());
        s.control_event(Event::Heard);
        // Neither can it before the first step, unless nothing comes of it.
        assert!(!s.expired());
        s.agent.until = Some(Instant::now() - Duration::from_secs(1));
        assert!(s.expired());
        s.control_event(Event::Step("Looking at your screen".into()));
        assert!(!s.expired());

        // Speech that began in time counts, even if it ends late.
        s.control_event(Event::Answer("Sent.".into()));
        // A hint added below it leaves the microphone alone.
        s.levels[0] = 9;
        s.control_event(Event::Answer("Sent.\nSound is playing.".into()));
        assert_eq!(s.levels[0], 9);
        s.speech(Event::Onset);
        s.agent.until = Some(Instant::now() - Duration::from_secs(1));
        s.speech(Event::Final("And archive it".into()));
        assert_eq!(s.agent.commands.last().unwrap(), "say\tAnd archive it");

        // An answer that comes in the middle of a phrase waits for its end.
        let mut s = watching();
        s.speech(Event::Onset);
        s.agent.held = Some(Event::Answer("Moved.".into()));
        assert!(s.next_event().is_none());
        s.speech(Event::Final(String::new()));
        assert!(matches!(s.next_event(), Some(Event::Answer(_))));
    }

    #[test]
    fn a_source_under_an_answer_opens_its_page() {
        let mut s = watching();
        s.control_event(Event::Answer("It’s 4 pm.".into()));
        assert_eq!(s.agent.size().1, SMALL.1);
        s.control_event(Event::Answer(
            "Sunny. [weather.com](https://weather.com/goa?day=2)".into(),
        ));
        let size = s.agent.size();
        assert!(size.1 > SMALL.1);
        let mut rt = Runtime::new(
            s,
            crate::ui::view,
            size,
            Env {
                scale: 1.,
                system_dark: true,
            },
        );
        rt.frame(0.);
        let (x, y) = rt.find("source0").unwrap();
        assert!((0.0..size.0).contains(&x) && (0.0..size.1).contains(&y));
        rt.pointer_down(x, y);
        rt.pointer_up(x, y);
        rt.frame(0.1);
        assert_eq!(rt.take_url_requests(), ["https://weather.com/goa?day=2"]);
        // The answer stays, and so does the microphone.
        assert!(matches!(rt.state.agent.state, State::Answer(_)));
        assert!(rt.state.mic == Mic::Listening);
    }

    #[test]
    fn a_task_on_screen_can_outlast_hands_free_time() {
        let mut s = listener();
        phrase(&mut s, "Keep listening");
        s.control_event(Event::Screen);
        phrase(&mut s, "Find the cheapest flight");
        s.control_event(Event::Heard);
        s.agent.live_until = Some(Instant::now());
        s.control_event(Event::Step("Scrolling down".into()));
        assert!(!s.expired());
        s.control_event(Event::Review("Click “Book now”?".into()));
        assert!(matches!(s.agent.state, State::Review(_)) && !s.expired());
        s.control_event(Event::Answer("The 9:40 is cheapest.".into()));
        assert!(!s.expired() && s.agent.live());
        // A quick local command in the same session ends the usual way.
        phrase(&mut s, "Scroll down");
        s.control_event(Event::Heard);
        s.control_event(Event::Step("“Scroll down”".into()));
        s.control_event(Event::Done);
        assert_eq!(s.agent.state, State::Listening);
        s.agent.commands.clear();
        // Hands-free words could come from a video, so the helper checks them.
        phrase(&mut s, "Open Notes");
        assert_eq!(s.agent.commands, ["begin", "say\tOpen Notes"]);
        assert_eq!(s.agent.state, State::Listening);
        s.control_event(Event::Heard);
        s.control_event(Event::Answer("Sound is playing.".into()));
        assert_eq!(s.agent.state, State::Answer("Sound is playing.".into()));
    }

    // The real helper and its pipes, with a pretend desktop and model.
    #[test]
    #[ignore = "requires the helper built with its tests"]
    fn rehearsal() {
        let run = |s: &mut Panel, until: &dyn Fn(&State) -> bool| {
            let end = Instant::now() + Duration::from_secs(5);
            while !until(&s.agent.state) {
                assert!(Instant::now() < end, "stuck in {:?}", s.agent.state);
                match s.next_event() {
                    Some(event) => s.control_event(event),
                    None => std::thread::sleep(Duration::from_millis(2)),
                }
            }
        };
        let answered = |s: &mut Panel, words: &str| {
            run(s, &|state| *state == State::Answer(words.into()));
        };
        let consent =
            std::env::temp_dir().join(format!("cueglide-rehearsal-{}", std::process::id()));
        assert!(!consent.exists());
        let mut s = listener();
        let mut helper =
            Helper::start("--session-rehearsal", None, std::sync::Arc::new(|| {})).unwrap();
        helper.write_line("begin").unwrap();
        s.agent.control = Some(helper);

        // First use asks before any picture leaves the Mac.
        phrase(&mut s, "Move the call to Monday");
        run(&mut s, &|state| matches!(state, State::Review(_)));
        assert!(matches!(&s.agent.state, State::Review(text) if text.contains("OpenAI")));
        assert!(!s.agent.screen);
        phrase(&mut s, "Confirm");
        run(&mut s, &|state| {
            *state == State::Screen("Typing “Monday”".into())
        });
        assert!(s.agent.screen && consent.exists());

        // Change course while it types, then approve a step out loud.
        phrase(&mut s, "Actually, make it Friday");
        run(&mut s, &|state| matches!(state, State::Review(_)));
        assert_eq!(
            s.agent.state,
            State::Review("Click “Send” in Calendar?".into())
        );
        phrase(&mut s, "Yes");
        run(&mut s, &|state| !matches!(state, State::Review(_)));
        run(&mut s, &|state| matches!(state, State::Review(_)));
        phrase(&mut s, "Confirm");
        answered(&mut s, "Friday it is.");

        // A follow-up. Its answer waits until the user finishes a phrase.
        phrase(&mut s, "Who’s coming?");
        s.speech(Event::Onset);
        let end = Instant::now() + Duration::from_secs(5);
        while s.agent.held.is_none() {
            assert!(Instant::now() < end, "The answer cut into a phrase");
            if let Some(event) = s.next_event() {
                s.control_event(event);
            }
        }
        s.speech(Event::Final(String::new()));
        answered(&mut s, "Ana and Sam.");
        // One more after a short break.
        s.park();
        assert_eq!(s.agent.state, State::Idle);
        let (mut helper, _) = s.agent.parked.take().unwrap();
        helper.write_line("begin").unwrap();
        s.agent.control = Some(helper);
        s.agent.enter(State::Listening, 20_000);
        s.mic = Mic::Listening;
        phrase(&mut s, "Tell me what changed");
        answered(&mut s, "The call moved to Friday.");

        // A question about the world is answered without looking at the screen.
        phrase(&mut s, "Who won the final last night?");
        run(&mut s, &|state| {
            *state == State::Screen("Looking it up".into())
        });
        answered(
            &mut s,
            "Spain won 2–1. [bbc.com](https://www.bbc.com/sport)",
        );
        s.park();
        let (mut helper, _) = s.agent.parked.take().unwrap();
        helper.write_line("begin").unwrap();
        s.agent.control = Some(helper);
        s.agent.enter(State::Listening, 20_000);
        s.mic = Mic::Listening;

        // A site needs no model. With more to do, the model picks up from there.
        phrase(&mut s, "Open YouTube");
        run(&mut s, &|state| *state == State::Done);
        s.park();
        let (mut helper, _) = s.agent.parked.take().unwrap();
        helper.write_line("begin").unwrap();
        s.agent.control = Some(helper);
        s.agent.enter(State::Listening, 20_000);
        s.mic = Mic::Listening;
        phrase(&mut s, "Open YouTube and tell me what’s new");
        run(&mut s, &|state| {
            *state == State::Screen("Opening YouTube".into())
        });
        answered(&mut s, "2 pages open.");

        // Stopping in the middle makes the helper end by itself, and at once.
        phrase(&mut s, "Move the call to Monday");
        run(&mut s, &|state| {
            *state == State::Screen("Typing “Monday”".into())
        });
        let start = Instant::now();
        phrase(&mut s, "Stop");
        std::fs::remove_file(consent).unwrap();
        assert_eq!(s.agent.state, State::Idle);
        assert!(
            start.elapsed() < Duration::from_millis(500),
            "{:?}",
            start.elapsed()
        );
    }

    #[test]
    fn previews_cannot_dispatch_approve_or_outlive_a_turn() {
        let mut s = listener();
        assert_eq!(
            s.preview_hint("help me\tchoose\nconfirm").as_deref(),
            Some("preview\thelp me choose confirm")
        );
        assert_eq!(s.preview_hint("help me choose something"), None);
        s.command_onset();
        assert!(s.preview_hint("open Maps").is_some());
        assert!(s.agent.commands.is_empty());
        phrase(&mut s, "Click Options");
        assert!(s.preview_hint("open Maps").is_none());
        s.control_event(Event::Review("Click Options?".into()));
        assert!(s.preview_hint("help me confirm").is_none());
        assert_eq!(s.agent.commands, ["Click Options"]);
        s.collapse();
        assert!(s.agent.preview.is_none());
    }

    #[test]
    fn exactly_one_final_phrase_per_turn() {
        let mut s = listener();
        s.speech(Event::Onset);
        s.speech(Event::Partial("click submit".into()));
        assert!(s.agent.commands.is_empty());
        s.speech(Event::Final("scroll down".into()));
        phrase(&mut s, "click submit");
        assert_eq!(s.agent.commands, ["scroll down"]);
        assert!(s.mic == Mic::Off);
        assert_eq!(s.agent.state, State::Thinking);
        assert!(s.draft.input.text.is_empty());
        s.control_event(Event::Done);
        assert_eq!(s.agent.state, State::Done);
        assert_eq!(s.agent.size(), SMALL);
    }

    #[test]
    fn confirmation_requires_a_new_turn_and_expires() {
        for timeout in [false, true] {
            let mut s = listener();
            phrase(&mut s, "Click Send");
            phrase(&mut s, "Confirm");
            assert_eq!(s.agent.commands.len(), 1);
            s.control_event(Event::Review("Click Send?".into()));
            assert!(s.agent.size().0 > SMALL.0);
            if timeout {
                s.agent.until = Some(Instant::now() - Duration::from_secs(1));
            }
            phrase(&mut s, "Confirm.");
            if timeout {
                assert_eq!(s.agent.state, State::Idle);
                assert_eq!(s.agent.commands, ["Click Send"]);
            } else {
                assert_eq!(s.agent.state, State::Applying);
                s.approve();
                assert_eq!(s.agent.commands, ["Click Send", "confirm"]);
            }
        }
    }

    #[test]
    fn a_new_review_requires_its_own_approval() {
        let mut s = listener();
        phrase(&mut s, "click Options then check Spelling");
        s.control_event(Event::Review("1 of 2 · Click Options?".into()));
        phrase(&mut s, "confirm");
        s.control_event(Event::Advance);
        phrase(&mut s, "confirm"); // Microphone is off between reviews.
        assert_eq!(&s.agent.commands[1..], ["confirm", "next"]);
        s.control_event(Event::Review("2 of 2 · Check Spelling?".into()));
        assert!(matches!(s.agent.state, State::Review(_)));
        phrase(&mut s, "cancel");
        assert_eq!(s.agent.state, State::Idle);
        assert_eq!(&s.agent.commands[1..], ["confirm", "next"]);
    }

    #[test]
    fn invalid_or_late_step_transitions_never_resume() {
        for blocked in ["expired", "cancelled", "in review", "over limit"] {
            let mut s = listener();
            phrase(&mut s, "scroll down then click Options");
            match blocked {
                "expired" => s.agent.until = Some(Instant::now() - Duration::from_secs(1)),
                "cancelled" => s.engage(),
                "in review" => s.control_event(Event::Review("Click Options?".into())),
                _ => {
                    for _ in 1..MAX_STEPS {
                        s.control_event(Event::Advance);
                    }
                }
            }
            let before = s.agent.commands.len();
            s.control_event(Event::Advance);
            assert_eq!(before, s.agent.commands.len());
            assert!(s.mic == Mic::Off);
            assert!(!matches!(s.agent.state, State::Thinking | State::Applying));
        }
    }

    #[test]
    fn correction_starts_a_fresh_request_and_needs_its_own_approval() {
        let mut s = listener();
        phrase(&mut s, "Click Export");
        s.control_event(Event::Review("Click Export?".into()));
        phrase(&mut s, "Actually, type Hello there!");
        phrase(&mut s, "confirm");
        assert_eq!(s.agent.commands, ["Click Export", "type Hello there!"]);
        assert_eq!(s.agent.state, State::Thinking);
        s.control_event(Event::Review("Insert Hello there!?".into()));
        phrase(&mut s, "confirm");
        assert_eq!(
            s.agent.commands,
            ["Click Export", "type Hello there!", "confirm"]
        );
        s.control_event(Event::Typing);
        assert_eq!(s.agent.state, State::Applying);
    }

    #[test]
    fn a_correction_never_approves_a_stale_target() {
        for response in ["Cancel", "Actually no", "do it later", "don't confirm"] {
            let mut s = listener();
            phrase(&mut s, "click Start");
            s.control_event(Event::Review("Click Start?".into()));
            phrase(&mut s, response);
            phrase(&mut s, "confirm");
            assert_eq!(s.agent.commands, ["click Start"]);
            assert!(s.mic == Mic::Off);
        }
    }

    #[test]
    fn click_starts_and_cancels_while_dragging_never_listens() {
        let mut idle = Panel::default();
        idle.agent.compact = true;
        let mut rt = Runtime::new(
            idle,
            crate::ui::view,
            SMALL,
            Env {
                scale: 1.,
                system_dark: true,
            },
        );
        rt.frame(0.);
        assert!(rt.find("draft").is_none() && rt.find("apps").is_none());
        let (x, y) = rt.find("logo").unwrap();
        rt.pointer_down(x, y);
        rt.pointer_move(x + 10., y + 2.);
        rt.pointer_up(x + 10., y + 2.);
        rt.frame(0.1);
        assert_eq!(rt.state.agent.state, State::Idle);
        assert!(rt.state.mic == Mic::Off);
        rt.pointer_down(x, y);
        rt.pointer_up(x, y);
        rt.frame(0.2);
        assert_eq!(rt.state.agent.state, State::Listening);
        assert!(rt.state.mic == Mic::Listening);
        rt.pointer_down(x, y);
        rt.pointer_up(x, y);
        rt.frame(0.3);
        assert_eq!(rt.state.agent.state, State::Idle);
        assert_eq!(rt.state.agent.size(), SMALL);
    }

    #[test]
    fn draft_stays_available_without_polluting_commands() {
        let mut s = listener();
        s.draft.dictate("Keep me.");
        phrase(&mut s, "Show draft.");
        assert_eq!(s.agent.size(), EDITOR);
        s.collapse();
        assert_eq!(s.agent.size(), SMALL);
        assert_eq!(s.draft.input.text, "Keep me.");
    }

    #[test]
    fn idle_timeout_drops_audio_without_executing() {
        let mut s = listener();
        s.agent.until = Some(Instant::now() - Duration::from_secs(1));
        phrase(&mut s, "Open Calendar");
        assert_eq!(s.agent.state, State::Idle);
        assert!(s.agent.commands.is_empty());
        assert!(s.mic == Mic::Off);
    }

    #[test]
    #[ignore = "requires the speech model and generated audio fixtures"]
    fn synthetic_voice_logo() {
        let path = std::env::var_os("CUEGLIDE_TEST_HELPER")
            .unwrap_or_else(|| "target/debug/cueglide-helper".into());
        let run = |args: &[&str]| {
            let result = std::process::Command::new(&path)
                .args(args)
                .env_remove("OPENAI_API_KEY")
                .output()
                .unwrap();
            assert!(result.status.success());
            String::from_utf8(result.stdout)
                .unwrap()
                .lines()
                .map(|l| serde_json::from_str::<Event>(l).unwrap())
                .collect::<Vec<_>>()
        };
        assert!(matches!(run(&["--standby"]).as_slice(), [Event::Warm]));
        // The microphone's buffer size must not change the command we hear.
        for (fixture, frames) in [
            ("room", "341"),
            ("noisy", "256"),
            ("noisy", "341"),
            ("noisy", "1024"),
        ] {
            let mut s = listener();
            for event in run(&[
                "--command-file",
                "--frames",
                frames,
                &format!("target/voice-fixtures/{fixture}.wav"),
            ]) {
                s.speech(event);
            }
            if fixture == "room" {
                assert!(s.agent.commands.is_empty());
            } else {
                assert_eq!(s.agent.commands.len(), 1);
                assert_eq!(
                    command(&s.agent.commands[0]).to_lowercase(),
                    "open calculator"
                );
            }
        }

        let mut hands_free = listener();
        for event in run(&[
            "--command-file",
            "target/voice-fixtures/live.aiff",
            "target/voice-fixtures/click.aiff",
            "target/voice-fixtures/stop.aiff",
        ]) {
            hands_free.speech(event);
        }
        assert_eq!(hands_free.agent.commands.len(), 1);
        assert_eq!(
            command(&hands_free.agent.commands[0]).to_lowercase(),
            "click export"
        );
        assert_eq!(hands_free.agent.state, State::Idle);
        assert!(hands_free.mic == Mic::Off);

        let mut task = listener();
        for event in run(&["--command-file", "target/voice-fixtures/task.aiff"]) {
            task.speech(event);
        }
        assert_eq!(task.agent.commands.len(), 1);
        assert_eq!(
            command(&task.agent.commands[0])
                .to_lowercase()
                .replace(',', ""),
            "focus search then type summer holidays"
        );
        task.control_event(Event::Advance);
        task.control_event(Event::Review("2 of 2 · Insert in Sample?".into()));
        for event in run(&["--command-file", "target/voice-fixtures/approve.aiff"]) {
            task.speech(event);
        }
        assert_eq!(&task.agent.commands[1..], ["next", "confirm"]);
        task.control_event(Event::Done);
        assert_eq!(task.agent.state, State::Done);

        // Use separate speech streams on either side of the review.
        // The test records requests instead of sending them to macOS.
        for response in ["approve", "cancel"] {
            let mut s = listener();
            for event in run(&["--command-file", "target/voice-fixtures/click.aiff"]) {
                s.speech(event);
            }
            assert_eq!(s.agent.commands.len(), 1);
            assert_eq!(command(&s.agent.commands[0]).to_lowercase(), "click export");
            s.control_event(Event::Review("Click Export?".into()));
            for event in run(&[
                "--command-file",
                &format!("target/voice-fixtures/{response}.aiff"),
            ]) {
                s.speech(event);
            }
            if response == "approve" {
                assert_eq!(s.agent.commands.get(1).map(String::as_str), Some("confirm"));
                assert_eq!(s.agent.state, State::Applying);
            } else {
                assert_eq!(s.agent.commands.len(), 1);
                assert_eq!(s.agent.state, State::Idle);
            }
        }
    }
}
