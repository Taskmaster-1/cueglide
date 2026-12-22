use crate::{Mic, Panel, apps::Apps};
use rune::{
    Color, Cx, El, Icon, ScrollSpec, Spring, TextStyle, col, el, icon, row, text, text_input,
};

const BG: &str = "#1B1B20";
const SURFACE: &str = "#2C2C33";
const TEXT: &str = "#F7F6FB";
const SUB: &str = "#ADACBA";
const DIM: &str = "#858592";
const ACCENT: &str = "#C1B2FF";
const MINT: &str = "#83E4C4";
const WAVE: Icon = Icon {
    name: "cue-wave",
    view: 24.,
    body: r#"<path d="M2 10v4m5-8v12M12 3v18m5-13v8M22 10v4" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round"/>"#,
};
const MIC: Icon = Icon {
    name: "cue-mic",
    view: 24.,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><rect x="8.5" y="2" width="7" height="13" rx="3.5"/><path d="M5 11a7 7 0 0 0 14 0m-7 7v4"/></g>"#,
};
const STOP: Icon = Icon {
    name: "cue-stop",
    view: 24.,
    body: r#"<rect x="4" y="4" width="16" height="16" rx="4" fill="currentColor"/>"#,
};
const COPY: Icon = Icon {
    name: "cue-copy",
    view: 24.,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><rect x="8" y="8" width="12.5" height="13" rx="2.5"/><path d="M5 16H4.7A2 2 0 0 1 3 14V5a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2"/></g>"#,
};
const UNDO: Icon = Icon {
    name: "cue-undo",
    view: 24.,
    body: r#"<path d="m9 4-6 6 6 6M4 10h10a6 6 0 0 1 0 12" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linejoin="round" stroke-linecap="round"/>"#,
};
const OPEN: Icon = Icon {
    name: "cue-open",
    view: 24.,
    body: r#"<path d="M6 18 18 6M6 6h12v12" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>"#,
};
const GRID: Icon = Icon {
    name: "cue-apps",
    view: 24.,
    body: r#"<g stroke="currentColor" fill="none" stroke-width="1.8"><rect x="3" y="3" width="7" height="7" rx="2"/><rect x="14" y="3" width="7" height="7" rx="2"/><rect x="3" y="14" width="7" height="7" rx="2"/><rect x="14" y="14" width="7" height="7" rx="2"/></g>"#,
};
const SEARCH: Icon = Icon {
    name: "cue-find",
    view: 24.,
    body: r#"<g stroke="currentColor" fill="none" stroke-width="2" stroke-linecap="round"><circle cx="10.5" cy="10.5" r="7"/><path d="M16 16l5 5"/></g>"#,
};
fn c(hex: &str) -> Color {
    rune::color::hex(hex).unwrap()
}
fn label(value: &str, size: f32, weight: f32, color: &str) -> El {
    text(value.to_owned())
        .font(TextStyle::new(size, weight))
        .color(c(color))
}
fn space() -> El {
    el().grow(1.)
}

fn header(s: &Panel) -> El {
    let live = s.mic == Mic::Listening;
    let right = if live {
        let mut wave = row().gap(2.).center_y();
        for (i, level) in s.levels.iter().enumerate() {
            wave = wave.child(
                el().key(format!("level{i}"))
                    .size(2., 3. + 19. * f32::from(*level) / 100.)
                    .radius(1.)
                    .fill(c(MINT))
                    .motion(Spring::new(0.12, 0.)),
            );
        }
        wave
    } else if s.apps.is_some() {
        button("back", "Back to draft", true)
            .h(26.)
            .px(9.)
            .child(label("←  Draft", 13., 520., SUB))
            .on_press(Panel::back)
    } else {
        row()
            .center_y()
            .gap(3.)
            .child(
                button("provider", "Screen control provider", s.mic == Mic::Off)
                    .h(27.)
                    .px(6.)
                    .no_window_drag()
                    .child(label("⚙", 17., 520., SUB))
                    .help("Choose a screen control provider")
                    .on_press(Panel::providers),
            )
            .child(
                button("apps", "Search Mac apps", true)
                    .h(27.)
                    .px(7.)
                    .gap(5.)
                    .child(icon(&GRID, 14.).color(c(ACCENT)))
                    .child(label("Apps", 12.5, 540., TEXT))
                    .help("Find apps on this Mac")
                    .on_press(Panel::show_apps),
            )
    };
    row()
        .h(48.)
        .w_full()
        .center_y()
        .window_drag()
        .child(
            row()
                .w(124.)
                .center_y()
                .gap(4.)
                .child(
                    button("collapse", "Return to logo", true)
                        .h(27.)
                        .px(7.)
                        .no_window_drag()
                        .child(label("−", 18., 600., TEXT))
                        .on_press(|s: &mut Panel| {
                            s.collapse();
                            s.warm()
                        }),
                )
                .child(
                    button("quit", "Quit Cueglide", true)
                        .h(27.)
                        .px(7.)
                        .no_window_drag()
                        .child(label("Quit", 12., 500., SUB))
                        .on_press(|_: &mut Panel, tx: &mut rune::Tx| tx.quit()),
                ),
        )
        .child(space())
        .child(
            row()
                .gap(8.)
                .center_y()
                .child(icon(&WAVE, 19.).color(c(if live { MINT } else { ACCENT })))
                .child(label(
                    if s.apps.is_some() {
                        "Mac apps"
                    } else {
                        "Cueglide"
                    },
                    14.5,
                    620.,
                    TEXT,
                )),
        )
        .child(space())
        .child(row().w(124.).center_y().child(space()).child(right))
}

fn button(key: &'static str, title: &'static str, enabled: bool) -> El {
    let base = row()
        .key(key)
        .h(36.)
        .center()
        .radius(10.)
        .gap(7.)
        .role("button")
        .label(title)
        .focusable(enabled)
        .disabled(!enabled);
    if enabled {
        base.hover(c("#3D3D46")).press_scale(0.96)
    } else {
        base.opacity(0.45)
    }
}

fn microphone(s: &Panel) -> El {
    let (title, tint) = match s.mic {
        Mic::Off => (if s.apps.is_some() { "Speak" } else { "Dictate" }, ACCENT),
        Mic::Starting => ("Starting…", MINT),
        Mic::Listening => ("Stop", MINT),
        Mic::Finishing => ("Finishing…", MINT),
    };
    let off = s.mic == Mic::Off;
    button(
        "mic",
        if off {
            "Start listening"
        } else {
            "Stop listening"
        },
        true,
    )
    .px(14.)
    .fill(c(tint))
    .hover(c(if off { "#D5CBFF" } else { "#AEF4DC" }))
    .on_press(|s: &mut Panel, tx: &mut rune::Tx| {
        s.toggle();
        if s.apps.is_some() {
            tx.focus("search", false)
        }
    })
    .child(icon(if off { &MIC } else { &STOP }, 17.).color(c(BG)))
    .child(label(title, 14., 620., BG))
}

fn controls(s: &Panel) -> El {
    let off = s.mic == Mic::Off;
    let ready = s.ready();
    let send = ready && s.sending.is_none();
    row()
        .w_full()
        .center_y()
        .gap(7.)
        .child(microphone(s))
        .child(label(if off { " ⇧⌘D" } else { " esc" }, 12.5, 510., SUB))
        .child(space())
        .child(
            button("undo", "Undo", s.draft.input.history_len().0 != 0)
                .w(36.)
                .help("Undo  ⌘Z")
                .on_press(Panel::undo)
                .child(icon(&UNDO, 17.).color(c(SUB))),
        )
        .child(
            button("copy", "Copy draft", ready)
                .w(36.)
                .help("Copy draft  ⇧⌘C")
                .on_press(Panel::copy)
                .child(icon(&COPY, 18.).color(c(TEXT))),
        )
        .child(
            button("send", "Open in TextEdit", send)
                .px(13.)
                .fill(c(SURFACE))
                .help("Open in TextEdit  ⌘↩")
                .on_press(Panel::send)
                .child(label(
                    if s.sending.is_some() {
                        "Opening…"
                    } else {
                        "Open in TextEdit"
                    },
                    13.5,
                    550.,
                    TEXT,
                ))
                .child(icon(&OPEN, 16.).color(c(TEXT))),
        )
}

fn status(s: &Panel) -> El {
    let (message, color) = if !s.error.is_empty() {
        (s.error.as_str(), "#FFB29F")
    } else if let Some(partial) = &s.caption {
        (
            if partial.is_empty() {
                "Listening…"
            } else {
                partial.as_str()
            },
            MINT,
        )
    } else if !s.notice.is_empty() {
        (s.notice, ACCENT)
    } else {
        match s.mic {
            Mic::Starting => ("Preparing the microphone…", SUB),
            Mic::Finishing => ("Finishing your last phrase…", MINT),
            Mic::Listening => ("Listening  ·  Say “stop” to finish", MINT),
            Mic::Off if s.draft.input.text.is_empty() => {
                ("Speak in English. Pause between phrases.", SUB)
            }
            Mic::Off if s.draft.can_correct() => ("Say “actually” to revise the last phrase", SUB),
            Mic::Off => ("Draft clears when you quit Cueglide", SUB),
        }
    };
    let footer = row().h(24.).w_full().center_y().child(
        label(message, 13., 450., color)
            .grow(1.)
            .min_w(0.)
            .truncate_fade()
            .help_when_truncated(message),
    );
    if s.mic == Mic::Off && s.ready() && s.error.is_empty() {
        let count = s.draft.input.text.split_whitespace().count();
        let unit = if count == 1 { "word" } else { "words" };
        footer.child(label(&format!("{count} {unit}"), 12.5, 450., SUB))
    } else {
        footer
    }
}

fn app_result(apps: &Apps) -> El {
    let mut result = row().w_full().center_y().gap(12.);
    if let Some(app) = apps.target() {
        let glyph = if let Some(pixels) = &apps.icon {
            el().pixels(pixels).size(46., 46.)
        } else {
            row()
                .size(46., 46.)
                .center()
                .child(icon(&GRID, 26.).color(c(ACCENT)))
        };
        let detail = if apps.count() > 1 {
            &app.folder
        } else if app.running {
            "Running"
        } else {
            "Installed on this Mac"
        };
        result = result.child(glyph).child(
            col()
                .grow(1.)
                .min_w(0.)
                .gap(3.)
                .child(
                    label(&app.name, 18., 580., TEXT)
                        .truncate_fade()
                        .help(&app.identifier),
                )
                .child(label(detail, 12.5, 420., SUB).truncate_fade()),
        );
        if apps.count() > 1 {
            result = result
                .child(
                    button("previous", "Previous match", true)
                        .w(28.)
                        .child(label("↑", 16., 500., TEXT))
                        .on_press(|s: &mut Panel| s.apps.as_mut().unwrap().step(-1)),
                )
                .child(label(
                    &format!("{} / {}", apps.number(), apps.count()),
                    12.,
                    510.,
                    SUB,
                ))
                .child(
                    button("next", "Next match", true)
                        .w(28.)
                        .child(label("↓", 16., 500., TEXT))
                        .on_press(|s: &mut Panel| s.apps.as_mut().unwrap().step(1)),
                );
        }
    } else {
        let summary = apps.summary();
        let (title, detail) = if apps.loading() {
            ("Finding your apps…", "Reading application names from macOS")
        } else if apps.search.text.is_empty() {
            (
                summary.as_str(),
                "Say “open” or “switch to” followed by an app name.",
            )
        } else {
            ("No matching app", "Check the name or type part of it.")
        };
        result = result
            .child(
                row()
                    .size(46., 46.)
                    .center()
                    .child(icon(&GRID, 26.).color(c(ACCENT))),
            )
            .child(
                col()
                    .gap(3.)
                    .grow(1.)
                    .min_w(0.)
                    .child(label(title, 16., 550., TEXT))
                    .child(label(detail, 13., 430., SUB).truncate_fade()),
            );
    }
    result
}

fn apps_view(s: &Panel, apps: &Apps) -> El {
    let selected = apps.selection();
    let action = if apps.target().is_some_and(|t| t.running) {
        "Switch"
    } else {
        "Open"
    };
    let can_confirm = selected.is_some()
        && !apps.pending
        && s.caption.is_none()
        && matches!(s.mic, Mic::Listening | Mic::Off);
    let (message, tint) = if apps.pending {
        ("Waiting for macOS…", SUB)
    } else if !s.error.is_empty() {
        (s.error.as_str(), "#FFB29F")
    } else if let Some(partial) = &s.caption {
        (
            if partial.is_empty() {
                "Listening…"
            } else {
                partial.as_str()
            },
            MINT,
        )
    } else if s.mic == Mic::Starting {
        ("Preparing the microphone…", SUB)
    } else if !apps.hint.is_empty() {
        (
            if s.mic == Mic::Off && apps.count() == 1 {
                "Press Return to confirm."
            } else {
                apps.hint
            },
            ACCENT,
        )
    } else if s.mic == Mic::Listening {
        ("Listening  ·  Say “cancel” to go back", MINT)
    } else {
        ("On device  ·  Your draft stays in Cueglide", SUB)
    };
    col()
        .w_full()
        .h_full()
        .radius(18.)
        .fill(c(BG))
        .px(20.)
        .child(header(s))
        .child(
            row()
                .h(40.)
                .w_full()
                .px(12.)
                .center_y()
                .gap(10.)
                .fill(c(SURFACE))
                .radius(10.)
                .child(icon(&SEARCH, 18.).color(c(SUB)))
                .child(
                    text_input(&apps.search, TextStyle::new(16., 430.))
                        .key("search")
                        .label("Find an app")
                        .grow(1.)
                        .min_w(0.)
                        .single_line()
                        .color(c(TEXT))
                        .disabled(apps.pending)
                        .placeholder("Search this Mac…", c(SUB))
                        .on_edit(|s: &mut Panel| &mut s.apps.as_mut().unwrap().search)
                        .on_input_change(|s: &mut Panel, _| s.typed())
                        .on_submit(move |s: &mut Panel, _| {
                            if let Some(choice) = selected {
                                s.confirm_app(choice, false)
                            }
                        }),
                ),
        )
        .child(space())
        .child(app_result(apps))
        .child(space())
        .child(
            label(message, 13., 450., tint)
                .truncate_fade()
                .help_when_truncated(message),
        )
        .child(el().h(12.))
        .child(
            row()
                .w_full()
                .center_y()
                .gap(9.)
                .child(microphone(s).disabled(apps.pending))
                .child(space())
                .child(
                    button("cancel", "Cancel", !apps.pending)
                        .px(12.)
                        .on_press(Panel::back)
                        .child(label("Cancel", 13.5, 490., SUB)),
                )
                .child(
                    button("confirm-app", action, can_confirm)
                        .px(16.)
                        .fill(c(SURFACE))
                        .on_press(move |s: &mut Panel| {
                            if let Some(selection) = selected {
                                s.confirm_app(selection, false)
                            }
                        })
                        .child(label(action, 14., 580., TEXT))
                        .child(label("↵", 15., 540., SUB)),
                ),
        )
        .child(el().h(16.))
}

pub fn view(s: &Panel, cx: &mut Cx<Panel>) -> El {
    if s.agent.compact {
        return crate::logo::view(s, cx.env().scale);
    }
    if let Some(apps) = &s.apps {
        return apps_view(s, apps).key("app-search");
    }
    let (_, height) = cx.window_size();
    let editor_height = (height - 166.).max(0.);
    col()
        .key("editor")
        .w_full()
        .h_full()
        .radius(18.)
        .fill(c(BG))
        .px(20.)
        .child(header(s))
        .child(el().w_full().h(1.).fill(c("#35353C")))
        .child(el().h(16.))
        .child(
            col()
                .key("scroll")
                .w_full()
                .h(editor_height)
                .scroll(ScrollSpec { stick_bottom: true })
                .child(
                    text_input(&s.draft.input, TextStyle::new(19., 400.))
                        .key("draft")
                        .label("Draft")
                        .w_full()
                        .min_h(editor_height)
                        .color(c(TEXT))
                        .return_inserts_newline(true)
                        .placeholder("Dictate a note or paste text here…".to_string(), c(DIM))
                        .on_edit(|s: &mut Panel| &mut s.draft.input)
                        .on_input_change(|s: &mut Panel, _| s.manual_edit()),
                ),
        )
        .child(status(s))
        .child(space())
        .child(el().h(1.).fill(c("#35353C")).w_full())
        .child(el().h(13.))
        .child(controls(s))
        .child(el().h(18.))
}
