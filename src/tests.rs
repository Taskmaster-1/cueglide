use super::*;
use rune::{Env, Runtime};

fn listening() -> Panel {
    Panel {
        mic: Mic::Listening,
        ..Panel::default()
    }
}

fn say(s: &mut Panel, value: &str) {
    s.speech(Event::Onset);
    s.speech(Event::Final(value.into()));
}

#[test]
fn partial_speech_is_only_a_caption() {
    let mut s = listening();
    say(&mut s, "Lunch Friday.");
    s.speech(Event::Onset);
    s.speech(Event::Partial("Replace Friday with Tuesday.".into()));
    assert_eq!(s.draft.input.text, "Lunch Friday.");
    assert!(!s.ready());
    s.speech(Event::Final("Replace Friday with Monday!".into()));
    assert_eq!(s.draft.input.text, "Lunch Monday.");
    assert!(s.ready());
    assert!(s.caption.is_none());
    s.speech(Event::Final("Duplicate final.".into()));
    assert_eq!(s.draft.input.text, "Lunch Monday.");
}

#[test]
fn a_correction_is_one_undoable_edit() {
    let mut s = listening();
    for phrase in [
        "See you soon.",
        "Friday?",
        "Actually, Monday.",
        "Actually.",
        "Tuesday.",
    ] {
        say(&mut s, phrase);
    }
    assert_eq!(s.draft.input.text, "See you soon. Tuesday.");
    say(&mut s, "Undo that.");
    assert_eq!(s.draft.input.text, "See you soon. Monday.");
    say(&mut s, "Redo.");
    assert_eq!(s.draft.input.text, "See you soon. Tuesday.");
}

#[test]
fn replacement_requires_a_unique_whole_phrase_and_respects_utf8() {
    let mut s = listening();
    say(&mut s, "☕ Café. Friday lunch, Friday drinks. Fridays off.");
    let initial = s.draft.input.text.clone();
    for spoken in [
        "Replace Friday with Sunday",
        "Replace fri with ice",
        "Replace home with work",
    ] {
        say(&mut s, spoken);
        assert_eq!(s.draft.input.text, initial);
        assert!(!s.notice.is_empty());
    }
    say(&mut s, "replace friday drinks with monday dinner.");
    say(&mut s, "Replace Café with éclair.");
    assert_eq!(
        s.draft.input.text,
        "☕ Éclair. Friday lunch, Monday dinner. Fridays off."
    );
    s.undo();
    s.undo();
    assert_eq!(s.draft.input.text, initial);
}

#[test]
fn only_exact_commands_control_the_panel() {
    let mut s = listening();
    for phrase in [
        "Stop at the shop.",
        "New paragraph.",
        "Type stop.",
        "New line",
        "Open Calendar.",
    ] {
        say(&mut s, phrase);
    }
    assert_eq!(
        s.draft.input.text,
        "Stop at the shop.\n\nstop.\nOpen Calendar."
    );
    assert!(s.mic == Mic::Listening);
    say(&mut s, "Open in Text Edit.");
    assert!(s.mic == Mic::Off);
    assert!(s.sending.is_none());
    assert!(s.notice.contains("Review"));
}

#[test]
fn manual_edits_invalidate_a_pending_correction() {
    let mut s = listening();
    say(&mut s, "A note.");
    s.speech(Event::Onset);
    s.speech(Event::Partial("Actually,".into()));
    s.draft.input.insert(" User edit.");
    s.manual_edit();
    s.speech(Event::Final("Actually, replace everything.".into()));
    say(&mut s, "Actually, keep it.");
    assert_eq!(s.draft.input.text, "A note. User edit. Actually, keep it.");
}

#[test]
fn stop_discards_pending_speech_but_finishing_accepts_the_last_phrase() {
    let mut s = listening();
    s.speech(Event::Onset);
    s.speech(Event::Level(130));
    assert_eq!(s.levels[26], 100);
    s.stop();
    s.speech(Event::Final("Do not use.".into()));
    say(&mut s, "Late onset.");
    assert!(s.draft.input.text.is_empty());
    assert_eq!(s.levels, [0; 27]);
    s.mic = Mic::Finishing;
    say(&mut s, "Save this phrase.");
    s.speech(Event::Done);
    assert_eq!(s.draft.input.text, "Save this phrase.");
    assert!(s.mic == Mic::Off);
}

fn panel() -> Runtime<Panel> {
    let mut rt = Runtime::new(
        Panel::default(),
        ui::view,
        (510., 232.),
        Env {
            scale: 1.,
            system_dark: true,
        },
    );
    rt.poll = Some(Panel::poll);
    rt.frame(0.);
    rt
}

fn click(rt: &mut Runtime<Panel>, key: &str) {
    let (x, y) = rt.find(key).unwrap_or_else(|| panic!("missing {key}"));
    assert!(
        (0.0..510.).contains(&x) && (0.0..232.).contains(&y),
        "{key} off screen at {x}, {y}"
    );
    rt.pointer_down(x, y);
    rt.pointer_up(x, y);
    rt.frame(0.1);
}

#[test]
fn minimum_window_supports_multiline_edits_and_voice_undo() {
    let mut rt = panel();
    click(&mut rt, "draft");
    rt.paste("Bring the prints.");
    rt.key(KeyEvent {
        key: Key::Enter,
        mods: Default::default(),
    });
    rt.paste("Friday afternoon.");
    rt.frame(0.1);
    assert_eq!(
        rt.state.draft.input.text,
        "Bring the prints.\nFriday afternoon."
    );
    rt.state.mic = Mic::Listening;
    say(&mut rt.state, "Replace Friday with Monday.");
    assert!(rt.state.draft.input.text.contains("Monday"));
    rt.frame(0.1);
    click(&mut rt, "undo");
    assert_eq!(
        rt.state.draft.input.text,
        "Bring the prints.\nFriday afternoon."
    );
    assert!(rt.find("mic").is_some() && rt.find("send").is_some() && rt.find("copy").is_some());
}

#[test]
fn a_long_draft_keeps_the_controls_reachable() {
    let mut rt = panel();
    click(&mut rt, "draft");
    rt.paste("A long section of notes.\n".repeat(200));
    rt.frame(0.1);
    for key in ["mic", "undo", "copy", "send"] {
        let (x, y) = rt.find(key).unwrap();
        assert!(
            (0.0..510.).contains(&x) && (0.0..232.).contains(&y),
            "{key} at {x}, {y}"
        );
    }
}

#[test]
#[ignore = "requires Moonshine and locally synthesized English audio"]
fn synthetic_voice_draft() {
    let helper = std::env::var_os("CUEGLIDE_TEST_HELPER")
        .unwrap_or_else(|| "target/debug/cueglide-helper".into());
    let audio = std::process::Command::new(helper)
        .env_remove("OPENAI_API_KEY")
        .arg("--draft-file")
        .args(["draft", "change", "stop"].map(|name| format!("target/voice-fixtures/{name}.aiff")))
        .output()
        .unwrap();
    assert!(audio.status.success());
    let mut s = Panel {
        mic: Mic::Starting,
        ..Panel::default()
    };
    let mut partials = 0;
    let mut signal = false;
    let mut spoken_stop = false;
    for line in String::from_utf8(audio.stdout).unwrap().lines() {
        let event: Event = serde_json::from_str(line).unwrap();
        if matches!(event, Event::Partial(_)) {
            partials += 1;
        }
        if let Event::Final(t) = &event {
            println!("Heard {t:?}");
        }
        signal |= matches!(event, Event::Level(1..=100));
        if matches!(event, Event::Done) {
            spoken_stop = s.mic == Mic::Off;
        }
        s.speech(event);
    }
    assert!(spoken_stop && signal);
    assert!(partials > 0);
    assert!(s.mic == Mic::Off);
    assert_eq!(command(&s.draft.input.text), "Let's meet on Monday");
    s.undo();
    assert_eq!(command(&s.draft.input.text), "Let's meet on Friday");
}
