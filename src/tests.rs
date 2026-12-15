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

use crate::apps::Apps;
use cueglide::helper::Application;

fn app(name: &str, running: bool) -> Application {
    Application {
        name: name.into(),
        identifier: format!("org.sample.{name}"),
        aliases: vec![],
        folder: "/Applications".into(),
        running,
    }
}

fn commands(list: Vec<Application>) -> Panel {
    let mut apps = Apps::default();
    apps.load(list);
    Panel {
        apps: Some(apps),
        ..listening()
    }
}

#[test]
fn app_names_and_aliases_come_from_the_current_catalog() {
    let mut custom = app("Fjord Sketch β", false);
    custom.aliases.push("FjordSketch".into());
    let mut s = commands(vec![custom]);
    say(&mut s, "Open Calendar");
    assert!(s.apps.as_ref().unwrap().selection().is_none());
    say(&mut s, "Please open Fjord Sketch.");
    assert_eq!(
        s.apps.as_ref().unwrap().target().unwrap().name,
        "Fjord Sketch β"
    );
    say(&mut s, "Open it.");
    assert_eq!(
        s.apps.as_ref().unwrap().dispatched.as_deref(),
        Some("open 0")
    );
    assert!(s.mic == Mic::Off);
}

#[test]
fn switch_only_targets_running_instances() {
    let mut s = commands(vec![app("Canvas", false), app("Canvas Studio", true)]);
    say(&mut s, "Switch to Canvas.");
    assert!(s.apps.as_ref().unwrap().selection().is_none());
    say(&mut s, "Open it.");
    assert!(s.apps.as_ref().unwrap().dispatched.is_none());
    say(&mut s, "Switch to Canvas Studio.");
    say(&mut s, "Switch to it.");
    assert_eq!(
        s.apps.as_ref().unwrap().dispatched.as_deref(),
        Some("switch 1")
    );
}

#[test]
fn corrections_revoke_old_approvals_and_dispatch_once() {
    let mut s = commands(vec![app("One", false), app("Two", false)]);
    say(&mut s, "Open One.");
    let old = s.apps.as_ref().unwrap().selection().unwrap();
    s.speech(Event::Onset);
    s.speech(Event::Partial("Open it".into()));
    s.confirm_app(old, false);
    assert!(s.apps.as_ref().unwrap().dispatched.is_none());
    s.speech(Event::Final("Actually".into()));
    s.confirm_app(old, false);
    assert!(s.apps.as_ref().unwrap().selection().is_none());
    say(&mut s, "Actually, open Two instead.");
    s.confirm_app(old, false);
    assert!(s.apps.as_ref().unwrap().dispatched.is_none());
    let current = s.apps.as_ref().unwrap().selection().unwrap();
    say(&mut s, "Open it.");
    assert_eq!(
        s.apps.as_ref().unwrap().dispatched.as_deref(),
        Some("open 1")
    );
    s.apps.as_mut().unwrap().dispatched = None;
    s.confirm_app(current, false);
    assert!(s.apps.as_ref().unwrap().dispatched.is_none());
}

#[test]
fn ambiguous_names_need_a_manual_choice() {
    let mut s = commands(vec![app("Paper", false), app("Paper", true)]);
    say(&mut s, "Open Paper");
    say(&mut s, "Open it");
    let apps = s.apps.as_mut().unwrap();
    assert!(apps.dispatched.is_none());
    assert_eq!(apps.count(), 2);
    let old = apps.selection().unwrap();
    apps.step(1);
    let selected = apps.selection().unwrap();
    s.confirm_app(old, false);
    assert!(s.apps.as_ref().unwrap().dispatched.is_none());
    s.confirm_app(selected, false);
    assert_eq!(
        s.apps.as_ref().unwrap().dispatched.as_deref(),
        Some("switch 1")
    );
}

#[test]
fn commands_never_interpret_paths_urls_arguments_or_partial_names() {
    for phrase in [
        "Open /tmp/Sky.app",
        "Open https://example.org",
        "Open Sky --help",
        "Open Sky; date",
        "Open Sk",
        "Open Sky and open it",
    ] {
        let mut s = commands(vec![app("Sky", false)]);
        say(&mut s, "Open Sky");
        say(&mut s, phrase);
        say(&mut s, "Open it");
        let a = s.apps.as_ref().unwrap();
        assert!(a.target().is_none() && a.dispatched.is_none(), "{phrase}");
    }
}

#[test]
fn cancel_returns_the_untouched_draft_and_drops_late_speech() {
    let mut s = commands(vec![app("Cloud", true)]);
    s.draft.dictate("Original draft.");
    say(&mut s, "Open Cloud");
    say(&mut s, "Cancel.");
    say(&mut s, "Open it");
    assert!(s.apps.is_none() && s.mic == Mic::Off);
    assert_eq!(s.draft.input.text, "Original draft.");
}

#[test]
fn keyboard_search_preempts_an_inflight_phrase() {
    let mut s = commands(vec![app("Stream", false), app("Studio", false)]);
    s.speech(Event::Onset);
    s.apps.as_mut().unwrap().search = rune::TextEdit::new("stu");
    s.typed();
    s.speech(Event::Final("Open Stream".into()));
    say(&mut s, "Open it.");
    let a = s.apps.as_ref().unwrap();
    assert_eq!(a.target().unwrap().name, "Studio");
    assert!(a.dispatched.is_none());
}

#[test]
fn apps_controls_work_at_minimum_size() {
    let mut rt = Runtime::new(
        commands(vec![app("North", false), app("North Gate", true)]),
        ui::view,
        (510., 232.),
        Env {
            scale: 1.,
            system_dark: true,
        },
    );
    rt.frame(0.);
    click(&mut rt, "search");
    rt.paste("nor");
    rt.frame(0.1);
    click(&mut rt, "next");
    assert_eq!(
        rt.state.apps.as_ref().unwrap().target().unwrap().name,
        "North Gate"
    );
    click(&mut rt, "confirm-app");
    assert_eq!(
        rt.state.apps.as_ref().unwrap().dispatched.as_deref(),
        Some("switch 1")
    );
}

#[test]
#[ignore = "requires the native catalog helper and synthetic audio"]
fn synthetic_voice_app_change() {
    let helper = std::env::var_os("CUEGLIDE_TEST_HELPER")
        .unwrap_or_else(|| "target/debug/cueglide-helper".into());
    // Discover real targets, then disconnect the native helper before replay.
    let catalog = std::process::Command::new(&helper)
        .env_remove("OPENAI_API_KEY")
        .arg("--apps")
        .output()
        .unwrap();
    assert!(catalog.status.success());
    let Event::Catalog(apps) = serde_json::from_slice(&catalog.stdout).unwrap() else {
        panic!("missing catalog")
    };
    let mut s = commands(apps);
    let audio = std::process::Command::new(helper)
        .env_remove("OPENAI_API_KEY")
        .arg("--draft-file")
        .args(
            ["calculator", "calendar", "confirm"]
                .map(|n| format!("target/voice-fixtures/{n}.aiff")),
        )
        .output()
        .unwrap();
    assert!(audio.status.success());
    let mut previews = vec![];
    for line in String::from_utf8(audio.stdout).unwrap().lines() {
        let event: Event = serde_json::from_str(line).unwrap();
        let finished = matches!(event, Event::Final(_));
        if let Event::Final(t) = &event {
            println!("Heard {t:?}");
        }
        s.speech(event);
        let apps = s.apps.as_ref().unwrap();
        if finished
            && !apps.pending
            && let Some(app) = apps.target()
        {
            previews.push(app.identifier.clone());
        }
    }
    assert_eq!(previews, ["com.apple.calculator", "com.apple.iCal"]);
    let apps = s.apps.as_ref().unwrap();
    assert!(apps.pending && apps.dispatched.is_some() && s.mic == Mic::Off);
    assert_eq!(apps.target().unwrap().identifier, "com.apple.iCal");
}

#[test]
fn return_confirms_only_when_search_has_focus() {
    for cancel in [false, true] {
        let mut rt = Runtime::new(
            commands(vec![app("Oak", false)]),
            ui::view,
            (510., 232.),
            Env {
                scale: 1.,
                system_dark: true,
            },
        );
        rt.frame(0.);
        click(&mut rt, "search");
        rt.paste("Oak");
        rt.frame(0.1);
        if cancel {
            rt.update(|_, tx| tx.focus("cancel", true));
            rt.frame(0.1);
        }
        rt.key(KeyEvent {
            key: Key::Enter,
            mods: Default::default(),
        });
        rt.frame(0.1);
        let sent = rt.state.apps.as_ref().and_then(|a| a.dispatched.as_deref());
        assert_eq!(sent, if cancel { None } else { Some("open 0") });
    }
}
