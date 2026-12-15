use super::*;
use editor::{Chart, Legend, Plot};
use rune::{Env, Key, KeyEvent, Runtime};

fn window(size: (f32, f32)) -> Runtime<Cue> {
    let mut rt = Runtime::new(
        Cue::default(),
        ui::view,
        size,
        Env {
            scale: 1.,
            system_dark: false,
        },
    );
    rt.poll = Some(Cue::poll);
    rt.frame(0.);
    rt
}

fn click(rt: &mut Runtime<Cue>, key: &str) {
    let (x, y) = rt.find(key).unwrap_or_else(|| panic!("no {key}"));
    rt.pointer_down(x, y);
    rt.pointer_up(x, y);
    advance(rt, 10);
}
fn advance(rt: &mut Runtime<Cue>, frames: u32) {
    for _ in 0..frames {
        rt.frame(1. / 30.);
    }
}

#[test]
fn controls_correct_and_reset_at_minimum_size() {
    let mut rt = window((900., 665.));
    click(&mut rt, "first");
    assert_eq!(rt.state.editor.chart.plot, Plot::Bar);
    assert!(rt.state.editor.pending.is_some());
    click(&mut rt, "correction");
    advance(&mut rt, 180);
    assert_eq!(
        rt.state.editor.chart,
        Chart {
            plot: Plot::Bar,
            legend: Legend::Right
        }
    );
    click(&mut rt, "undo");
    assert_eq!(rt.state.editor.chart.legend, Legend::Top);
    click(&mut rt, "reset");
    assert_eq!(rt.state.editor.chart, Chart::default());
}

#[test]
fn text_entry_supersedes_work_before_return() {
    let mut rt = window((1040., 730.));
    click(&mut rt, "first");
    click(&mut rt, "command");
    rt.paste(CORRECTION);
    advance(&mut rt, 180);
    assert_eq!(rt.state.editor.chart.legend, Legend::Top);
    assert_eq!(rt.state.input.text, CORRECTION);
    rt.key(KeyEvent {
        key: Key::Enter,
        mods: Default::default(),
    });
    advance(&mut rt, 5);
    assert_eq!(rt.state.editor.chart.legend, Legend::Right);
    assert!(rt.state.input.text.is_empty());
}

#[test]
fn countdown_and_apply_now_change_legend_only_once() {
    let mut rt = window((1040., 730.));
    click(&mut rt, "first");
    assert_eq!(rt.state.remaining(), 5);
    advance(&mut rt, 150);
    assert_eq!(rt.state.editor.chart.legend, Legend::Bottom);
    click(&mut rt, "reset");
    click(&mut rt, "first");
    click(&mut rt, "apply");
    assert_eq!(rt.state.editor.chart.legend, Legend::Bottom);
    assert!(rt.state.editor.pending.is_none());
}

#[test]
fn stop_preserves_completed_work_and_clears_pending() {
    let mut rt = window((1040., 730.));
    click(&mut rt, "first");
    click(&mut rt, "stop");
    advance(&mut rt, 180);
    assert_eq!(
        rt.state.editor.chart,
        Chart {
            plot: Plot::Bar,
            legend: Legend::Top
        }
    );
    assert!(rt.state.editor.pending.is_none());
}

fn listening() -> Cue {
    let mut s = Cue {
        voice: Voice::Starting,
        ..Cue::default()
    };
    s.speech_event(Event::Ready);
    s
}

#[test]
fn detection_cancels_before_the_first_transcribed_word() {
    let mut s = listening();
    s.speech_event(Event::Onset);
    s.speech_event(Event::Final(FIRST.into()));
    assert!(s.editor.pending.is_some());
    s.tick(4.99);
    s.speech_event(Event::Onset);
    s.tick(5.1);
    assert_eq!(s.editor.chart.legend, Legend::Top);
    s.speech_event(Event::Partial("Actually".into()));
    s.speech_event(Event::Final(CORRECTION.into()));
    assert_eq!(
        s.editor.chart,
        Chart {
            plot: Plot::Bar,
            legend: Legend::Right
        }
    );
    s.speech_event(Event::Onset);
    s.speech_event(Event::Partial("stop".into()));
    s.speech_event(Event::Ready);
    s.speech_event(Event::Onset);
    s.speech_event(Event::Final("Line chart".into()));
    s.tick(12.);
    assert!(s.voice == Voice::Off);
    assert_eq!(s.editor.chart.plot, Plot::Bar);
}

#[test]
fn partial_or_superseded_speech_never_commits() {
    let mut s = listening();
    s.speech_event(Event::Onset);
    s.speech_event(Event::Partial(FIRST.into()));
    s.tick(20.);
    assert_eq!(s.editor.chart, Chart::default());
    s.command(CORRECTION, false);
    s.speech_event(Event::Final(FIRST.into()));
    assert_eq!(
        s.editor.chart,
        Chart {
            plot: Plot::Line,
            legend: Legend::Right
        }
    );
}

#[test]
fn instant_mode_applies_both_steps_and_preserves_undo() {
    let mut rt = window((900., 665.));
    click(&mut rt, "speed");
    click(&mut rt, "first");
    assert_eq!(
        rt.state.editor.chart,
        Chart {
            plot: Plot::Bar,
            legend: Legend::Bottom
        }
    );
    assert!(rt.state.editor.pending.is_none());
    click(&mut rt, "undo");
    assert_eq!(rt.state.editor.chart, Chart::default());
}

#[test]
fn interruption_timing_sweep() {
    for step in 0..1000 {
        let mut s = listening();
        s.command(FIRST, false);
        let late = s.editor.pending.unwrap();
        s.tick(DELAY * step as f64 / 1000.);
        s.speech_event(Event::Onset);
        if step % 2 == 0 {
            s.stop();
        } else {
            s.speech_event(Event::Final(CORRECTION.into()));
        }
        s.tick(20.);
        assert!(!s.editor.finish(late));
        assert_eq!(
            s.editor.chart.legend,
            if step % 2 == 0 {
                Legend::Top
            } else {
                Legend::Right
            }
        );
    }
}

#[test]
fn helper_protocol_accepts_optional_text_and_rejects_unknown_events() {
    assert!(matches!(
        serde_json::from_str::<Event>(r#"{"type":"ready"}"#),
        Ok(Event::Ready)
    ));
    assert!(
        matches!(serde_json::from_str::<Event>(r#"{"type":"partial","text":"stop"}"#),Ok(Event::Partial(s)) if s=="stop")
    );
    assert!(serde_json::from_str::<Event>(r#"{"type":"click"}"#).is_err());
}

fn recognize(names: [&str; 3]) -> Vec<Event> {
    let helper = std::env::var_os("CUEGLIDE_TEST_HELPER")
        .unwrap_or_else(|| "target/debug/cueglide-helper".into());
    let audio = std::process::Command::new(helper)
        .env_remove("OPENAI_API_KEY")
        .arg("--file")
        .args(names.map(|name| format!("target/voice-fixtures/{name}.aiff")))
        .output()
        .unwrap();
    assert!(
        audio.status.success(),
        "{}",
        String::from_utf8_lossy(&audio.stdout)
    );
    String::from_utf8(audio.stdout)
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect()
}

// Run with scripts/test-voice after scripts/check. One real, warm model consumes
// all three fixtures. Only the input source differs from microphone mode.
#[test]
#[ignore = "requires Moonshine and locally synthesized English audio"]
fn synthetic_voice_session() {
    let mut cue = Cue {
        voice: Voice::Starting,
        ..Cue::default()
    };
    let mut snapshots = Vec::new();
    let mut partials = 0;
    for event in recognize(["first", "correction", "stop"]) {
        let before = cue.editor.chart;
        let partial = matches!(event, Event::Partial(_));
        if partial {
            partials += 1;
        }
        if let Event::Final(text) = &event {
            println!("Recognized {text:?}");
        }
        cue.speech_event(event);
        if partial {
            assert_eq!(before, cue.editor.chart);
        }
        if before != cue.editor.chart {
            snapshots.push(cue.editor.chart);
            if snapshots.len() == 1 {
                assert_eq!(cue.editor.pending.unwrap().target, Legend::Bottom);
            }
        }
    }
    assert!(partials > 0);
    assert_eq!(
        snapshots,
        [
            Chart {
                plot: Plot::Bar,
                legend: Legend::Top
            },
            Chart {
                plot: Plot::Bar,
                legend: Legend::Right
            },
        ]
    );
    assert!(cue.voice == Voice::Off);
    cue.tick(30.);
    assert_eq!(cue.editor.chart.legend, Legend::Right);
    assert!(cue.editor.pending.is_none());
}
#[test]
fn preview_expires_and_cannot_be_replayed() {
    let mut s = Cue::default();
    s.command("Open Calculator", false);
    let stale = s.desktop.preview.unwrap();
    s.tick(12.);
    s.command("Open it", false);
    s.confirm_app(stale);
    assert!(s.desktop.dispatched.is_empty());
    s.command("Open Calculator", false);
    s.command("Actually, open Calendar instead.", false);
    let current = s.desktop.preview.unwrap();
    s.confirm_app(stale);
    assert!(s.desktop.dispatched.is_empty());
    s.confirm_app(current);
    s.confirm_app(current);
    assert_eq!(s.desktop.dispatched, [apps::App::Calendar]);
}

#[test]
fn app_confirmation_requires_a_fresh_final_phrase() {
    let mut s = listening();
    s.speech_event(Event::Onset);
    s.speech_event(Event::Final("Open Notes.".into()));
    let p = s.desktop.preview.unwrap();
    s.speech_event(Event::Onset);
    s.speech_event(Event::Partial("Open it".into()));
    s.confirm_app(p);
    assert!(s.desktop.dispatched.is_empty());
    s.speech_event(Event::Final("Open it.".into()));
    assert_eq!(s.desktop.dispatched, [apps::App::Notes]);
    assert!(s.voice == Voice::Off);
    s.speech_event(Event::Partial("Open Music".into()));
    assert!(s.desktop.preview.is_none());
}

#[test]
fn app_surface_rejects_unknown_compound_and_path_requests() {
    for command in [
        "Open /tmp/Calculator.app",
        "Open Notes and type hello",
        "Open it",
        "Launch stuff",
        "Open https://example.org",
        "Open Calculator; say hello",
    ] {
        let mut s = Cue::default();
        s.command(command, true);
        assert!(s.desktop.preview.is_none() && s.desktop.dispatched.is_empty());
        assert!(s.planning.is_none());
    }
    for app in apps::APPS {
        let mut s = Cue::default();
        s.command(&format!("Open {}", app.name()), false);
        assert_eq!(s.desktop.preview.unwrap().app, app);
        assert!(app.path().starts_with("/System/Applications/"));
        s.stop();
        s.command("Open it", false);
        assert!(s.desktop.dispatched.is_empty());
    }
}

#[test]
fn mac_apps_controls_work_at_minimum_size() {
    let mut rt = window((900., 665.));
    click(&mut rt, "first");
    click(&mut rt, "apps-page");
    assert!(rt.state.editor.pending.is_none());
    click(&mut rt, "Calculator");
    click(&mut rt, "cancel-open");
    assert!(rt.state.desktop.dispatched.is_empty());
    click(&mut rt, "Music");
    click(&mut rt, "confirm-open");
    assert_eq!(rt.state.desktop.dispatched, [apps::App::Music]);
    click(&mut rt, "chart-page");
    assert!(!rt.state.desktop.visible);
    assert_eq!(rt.state.editor.chart.plot, Plot::Bar);
}

#[test]
#[ignore = "requires Moonshine and locally synthesized English audio"]
fn synthetic_voice_app_change() {
    let mut cue = Cue {
        voice: Voice::Starting,
        ..Cue::default()
    };
    let mut previews = Vec::new();
    for event in recognize(["calculator", "calendar", "confirm"]) {
        let final_phrase = matches!(event, Event::Final(_));
        if let Event::Final(text) = &event {
            println!("Recognized {text:?}");
        }
        cue.speech_event(event);
        if final_phrase && let Some(p) = cue.desktop.preview {
            assert!(cue.desktop.dispatched.is_empty());
            previews.push(p.app);
        }
    }
    assert_eq!(previews, [apps::App::Calculator, apps::App::Calendar]);
    assert_eq!(cue.desktop.dispatched, [apps::App::Calendar]);
    assert!(cue.voice == Voice::Off);
}

#[test]
fn pause_during_correction_cancels_the_old_preview() {
    let mut cue = listening();
    cue.command("Open Calculator", false);
    cue.speech_event(Event::Onset);
    cue.speech_event(Event::Final("Actually,".into()));
    cue.speech_event(Event::Onset);
    cue.speech_event(Event::Final("Open it".into()));
    assert!(cue.desktop.dispatched.is_empty());
}
