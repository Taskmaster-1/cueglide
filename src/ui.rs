use crate::{
    CORRECTION, Cue, FIRST, Voice,
    apps::{APPS, App},
    editor::{Chart, Legend, Plot},
};
use rune::{
    Color, Cx, El, Icon, Shape, Spring, TextStyle, canvas, col, el, icon, row, text, text_input,
};

const BG: &str = "#F4F5F9";
const WHITE: &str = "#FFFFFF";
const INK: &str = "#1A2039";
const GRAY: &str = "#626B83";
const EDGE: &str = "#E3E6F0";
const INDIGO: &str = "#5547DA";
const TINT: &str = "#EFEDFF";
const PURPLE: &str = "#7060F2";
const TEAL: &str = "#18AC96";
const SPRING: Spring = Spring::new(0.38, 0.06);

const WAVE: Icon = Icon {
    name: "cg-wave",
    view: 24.,
    body: r#"<path d="M3 10v4m4.5-8v12M12 3v18m4.5-13v8M21 10v4" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round"/>"#,
};
const MIC: Icon = Icon {
    name: "cg-mic",
    view: 24.,
    body: r#"<g stroke="currentColor" stroke-width="2" fill="none" stroke-linecap="round"><rect x="9" y="2" width="6" height="13" rx="3"/><path d="M5 11a7 7 0 0 0 14 0m-7 7v4"/></g>"#,
};
const SEND: Icon = Icon {
    name: "cg-send",
    view: 24.,
    body: r#"<path d="M12 20V4m-7 7 7-7 7 7" stroke="currentColor" stroke-width="2.4" fill="none" stroke-linecap="round" stroke-linejoin="round"/>"#,
};
const STOP: Icon = Icon {
    name: "cg-stop",
    view: 24.,
    body: r#"<rect x="4" y="4" width="16" height="16" rx="3" fill="currentColor"/>"#,
};
const CHEVRON: Icon = Icon {
    name: "cg-chevron",
    view: 24.,
    body: r#"<path d="m9 5 7 7-7 7" stroke="currentColor" stroke-width="2.3" fill="none" stroke-linecap="round" stroke-linejoin="round"/>"#,
};

fn c(s: &str) -> Color {
    rune::color::hex(s).unwrap()
}
fn label(value: impl Into<String>, size: f32, weight: f32, color: &str) -> El {
    text(value.into())
        .font(TextStyle::new(size, weight))
        .color(c(color))
}
fn dot(color: &str) -> El {
    el().size(9., 9.).radius(5.).fill(c(color))
}
fn space() -> El {
    el().grow(1.)
}
fn panel() -> El {
    col().radius(20.).fill(c(WHITE)).border(1., c(EDGE))
}
fn action(key: &'static str, name: &str, call: impl Fn(&mut Cue) + 'static) -> El {
    row()
        .key(key)
        .label(name.to_owned())
        .role("button")
        .focusable(true)
        .center()
        .gap(7.)
        .h(34.)
        .px(13.)
        .radius(10.)
        .press_scale(0.97)
        .on_press(call)
}
fn button(key: &'static str, name: &str, call: impl Fn(&mut Cue) + 'static) -> El {
    action(key, name, call)
        .fill(c(BG))
        .hover(c(EDGE))
        .child(label(name, 13., 590., INK))
}
fn header(s: &Cue) -> El {
    let mut bar = row()
        .h(44.)
        .w_full()
        .center_y()
        .gap(11.)
        .child(
            row()
                .size(38., 38.)
                .center()
                .radius(12.)
                .fill(c(INDIGO))
                .child(icon(&WAVE, 26.).color(c(WHITE))),
        )
        .child(
            text("Cueglide")
                .font(TextStyle::new(23., 720.).tracking(-0.7))
                .color(c(INK)),
        )
        .child(label("  /  ", 15., 490., GRAY))
        .child(
            button("chart-page", "Chart studio", |s| {
                if s.desktop.visible {
                    s.switch_page()
                }
            })
            .fill(c(if s.desktop.visible { BG } else { WHITE })),
        )
        .child(
            button("apps-page", "Mac apps", |s| {
                if !s.desktop.visible {
                    s.switch_page()
                }
            })
            .fill(c(if s.desktop.visible { WHITE } else { BG })),
        )
        .child(space());
    if s.desktop.visible {
        return bar.child(label("Local shortcuts", 13., 560., GRAY));
    }
    bar = bar.child(
        button(
            "speed",
            if s.instant {
                "Instant edits"
            } else {
                "Guided edits"
            },
            |s| {
                s.instant = !s.instant;
                if s.instant {
                    s.finish();
                }
                s.notice = if s.instant {
                    "Edits apply immediately."
                } else {
                    "Five seconds between steps."
                }
                .into();
            },
        )
        .fill(c(TINT)),
    );
    if s.editor.can_undo() {
        bar = bar.child(button("undo", "Undo", |s| s.command("Undo", false)).fill(c(WHITE)));
    }
    bar.child(button("reset", "Reset chart", |s| s.command("Reset", false)).fill(c(WHITE)))
}

fn legend_at(side: Legend, w: f32, h: f32) -> El {
    let (x, y, vertical) = match side {
        Legend::Top => ((w - 174.) / 2., 0., false),
        Legend::Bottom => ((w - 174.) / 2., h - 22., false),
        Legend::Left => (0., h / 2. - 32., true),
        Legend::Right => (w - 84., h / 2. - 32., true),
        Legend::Hidden => return el().absolute(0., 0.),
    };
    let mut group = if vertical {
        col().gap(12.)
    } else {
        row().gap(20.)
    };
    for (name, color) in [("Online", PURPLE), ("In store", TEAL)] {
        group = group.child(
            row()
                .center_y()
                .gap(7.)
                .child(dot(color))
                .child(label(name, 13., 530., GRAY)),
        );
    }
    group.key("legend").absolute(x, y).motion(SPRING)
}

fn plot(chart: Chart, w: f32, h: f32) -> El {
    let mut area = el().size(w, h).key("plot");
    let x0 = 41.
        + if chart.legend == Legend::Left {
            92.
        } else {
            0.
        };
    let x1 = w
        - 10.
        - if chart.legend == Legend::Right {
            102.
        } else {
            0.
        };
    let y0 = 13. + if chart.legend == Legend::Top { 34. } else { 0. };
    let y1 = h
        - 34.
        - if chart.legend == Legend::Bottom {
            36.
        } else {
            0.
        };
    let dx = (x1 - x0) / 6.;
    let x = |i: usize| x0 + dx * (i as f32 + 0.5);
    let y = |value: f32| y1 - (y1 - y0) * value / 800.;
    for n in 0..=4 {
        let value = 200 * n;
        let top = y(value as f32);
        area = area
            .child(
                el().key(format!("rule-{n}"))
                    .size(x1 - x0, 1.)
                    .absolute(x0, top)
                    .fill(c(EDGE))
                    .motion(SPRING),
            )
            .child(
                row()
                    .key(format!("y-{n}"))
                    .size(29., 18.)
                    .absolute(x0 - 40., top - 9.)
                    .justify_end()
                    .motion(SPRING)
                    .child(label(value.to_string(), 12., 470., GRAY)),
            );
    }
    for (i, name) in ["Jan", "Feb", "Mar", "Apr", "May", "Jun"]
        .iter()
        .enumerate()
    {
        area = area.child(
            row()
                .key(format!("month-{i}"))
                .size(dx, 22.)
                .center()
                .absolute(x(i) - dx / 2., y1 + 9.)
                .motion(SPRING)
                .child(label(*name, 13., 510., GRAY)),
        );
    }
    for (k, (values, color)) in [
        ([305., 490., 390., 575., 530., 735.], PURPLE),
        ([145., 245., 202., 350., 315., 465.], TEAL),
    ]
    .iter()
    .enumerate()
    {
        let points: Vec<_> = values
            .iter()
            .enumerate()
            .map(|(i, &v)| [x(i), y(v)])
            .collect();
        let bars = chart.plot == Plot::Bar;
        if !bars {
            let path = Shape::new().stroke(points.clone(), 3.5, c(color));
            area = area.child(canvas(path).size(w, h).absolute(0., 0.));
        }
        for (i, [px, py]) in points.into_iter().enumerate() {
            let mark = el()
                .key(format!("mark-{k}-{i}"))
                .fill(c(color))
                .motion(SPRING);
            let width = (dx * 0.28).min(38.);
            area = area.child(if bars {
                let shift = if k == 0 { -width - 2. } else { 2. };
                mark.size(width, y1 - py)
                    .absolute(px + shift, py)
                    .radius(5.)
            } else {
                mark.size(11., 11.)
                    .radius(6.)
                    .border(2.2, c(WHITE))
                    .absolute(px - 5.5, py - 5.5)
            });
        }
    }
    area.child(legend_at(chart.legend, w, h))
}

fn chart(s: &Cue, w: f32, h: f32) -> El {
    let chart = s.editor.chart;
    let kind = if chart.plot == Plot::Line {
        "Line chart"
    } else {
        "Bar chart"
    };
    panel()
        .size(w, h)
        .padding(24.)
        .gap(20.)
        .child(
            row()
                .w_full()
                .h(50.)
                .center_y()
                .justify_between()
                .child(
                    col()
                        .gap(4.)
                        .child(label("Monthly orders", 22., 680., INK))
                        .child(label("January – June   /   Sample data", 13., 460., GRAY)),
                )
                .child(
                    row()
                        .h(28.)
                        .px(11.)
                        .center()
                        .radius(8.)
                        .fill(c(TINT))
                        .child(label(kind, 12.5, 580., INDIGO)),
                ),
        )
        .child(plot(chart, w - 48., h - 118.))
}

fn example(key: &'static str, number: &str, instruction: &'static str, active: bool) -> El {
    action(key, instruction, move |s| s.command(instruction, false))
        .w_full()
        .h(78.)
        .gap(10.)
        .px(12.)
        .radius(13.)
        .fill(c(if active { TINT } else { BG }))
        .hover(c("#E8E6FF"))
        .child(
            row()
                .size(24., 24.)
                .radius(12.)
                .center()
                .fill(c(if active { INDIGO } else { WHITE }))
                .child(label(
                    number,
                    12.,
                    690.,
                    if active { WHITE } else { INDIGO },
                )),
        )
        .child(label(instruction, 14., 540., INK).w(161.).wrap())
        .child(icon(&CHEVRON, 14.).color(c(INDIGO)))
}

fn guide(s: &Cue, h: f32) -> El {
    let pending = s.editor.pending.is_some();
    let tip = if s.instant {
        "Edits apply immediately. Switch to Guided edits for a 5-second pause."
    } else if s.editor.chart.plot == Plot::Bar && s.editor.chart.legend == Legend::Right {
        "Correction applied. The bars stayed in place."
    } else if pending {
        "Try the second command now."
    } else {
        "You have 5 seconds to correct the second step."
    };
    panel()
        .size(296., h)
        .padding(20.)
        .gap(12.)
        .child(label("Try a correction", 18., 670., INK))
        .child(label("Say or click these in order.", 13.5, 460., GRAY))
        .child(example("first", "1", FIRST, !pending))
        .child(example("correction", "2", CORRECTION, pending))
        .child(
            label(tip, 13., 500., if pending { INDIGO } else { GRAY })
                .w(250.)
                .wrap(),
        )
        .child(space())
        .child(
            row()
                .gap(7.)
                .child(button("lines", "Line chart", |s| {
                    s.command("Line chart", false)
                }))
                .child(button(
                    "legend",
                    if s.editor.chart.legend == Legend::Hidden {
                        "Show legend"
                    } else {
                        "Hide legend"
                    },
                    |s| {
                        let cmd = if s.editor.chart.legend == Legend::Hidden {
                            "Show legend"
                        } else {
                            "Hide legend"
                        };
                        s.command(cmd, false)
                    },
                )),
        )
}

fn status(s: &Cue) -> El {
    let mut line = row().w_full().h(30.).center_y().gap(11.);
    if s.confirm {
        return line
            .child(
                label(
                    "Send unmatched commands and chart settings to OpenAI? API charges apply.",
                    14.,
                    540.,
                    INK,
                )
                .grow(1.)
                .truncate(),
            )
            .child(button("decline", "Cancel", |s| s.confirm = false))
            .child(button("accept", "Enable Terra", |s| {
                s.stop();
                s.notice.clear();
                s.cloud = true;
                s.confirm = false;
            }));
    }
    let live = s.in_phrase;
    let value = if live && s.phrase.is_empty() {
        "Hearing you…"
    } else if live {
        &s.phrase
    } else if !s.last.is_empty() {
        &s.last
    } else if s.desktop.visible {
        "Which app would you like to open?"
    } else {
        "What would you like to change?"
    };
    line = line.child(icon(&WAVE, 20.).color(c(INDIGO))).child(
        label(value, 15., 540., if live { INDIGO } else { INK })
            .grow(1.)
            .min_w(0.)
            .truncate(),
    );
    if let Some(step) = s.editor.pending {
        line.child(label(
            format!("Legend {} in {}s", step.target.position(), s.remaining()),
            13.,
            570.,
            INDIGO,
        ))
        .child(
            button("apply", "Apply now", Cue::finish)
                .h(30.)
                .fill(c(TINT)),
        )
    } else {
        let notice = if s.planning.is_some() {
            "Asking Terra…"
        } else {
            &s.notice
        };
        line.child(label(notice, 13., 500., GRAY).truncate())
    }
}

fn deck(s: &Cue, w: f32) -> El {
    let (mic, active) = match s.voice {
        Voice::Listening => ("Listening", true),
        Voice::Starting => ("Starting…", true),
        Voice::Off => ("Start voice", false),
    };
    let mode = if s.cloud {
        "Terra  ·  Use local"
    } else {
        "Local  ·  Try Terra"
    };
    let voice = action("voice", mic, Cue::start_voice)
        .h(48.)
        .px(18.)
        .radius(13.)
        .fill(c(if active { "#A82E54" } else { INDIGO }))
        .hover(c(if active { "#902041" } else { "#4636C7" }))
        .child(icon(&MIC, 19.).color(c(WHITE)))
        .child(label(mic, 15., 610., WHITE));
    let field = row()
        .grow(1.)
        .min_w(0.)
        .h(48.)
        .px(8.)
        .gap(8.)
        .center_y()
        .fill(c(BG))
        .border(1., c(EDGE))
        .radius(13.)
        .child(el().w(1.))
        .child(
            text_input(&s.input, TextStyle::new(15., 450.))
                .key("command")
                .label("Chart command")
                .grow(1.)
                .min_w(0.)
                .single_line()
                .placeholder("Type a command and press Return".to_string(), c(GRAY))
                .color(c(INK))
                .on_edit(|s: &mut Cue| &mut s.input)
                .on_input_change(|s: &mut Cue, _| {
                    if s.in_phrase || s.editor.pending.is_some() || s.planning.is_some() {
                        s.interrupt();
                        s.notice = "Waiting for your edit.".into();
                    }
                })
                .on_submit(|s: &mut Cue, _| s.submit()),
        )
        .child(
            action("send", "Run command", Cue::submit)
                .size(32., 32.)
                .px(0.)
                .fill(c(INK))
                .hover(c(INDIGO))
                .child(icon(&SEND, 19.).color(c(WHITE))),
        );
    let stop = action("stop", "Stop", Cue::stop)
        .h(48.)
        .radius(13.)
        .fill(c("#FFF0F2"))
        .hover(c("#FFE4E9"))
        .child(icon(&STOP, 16.).color(c("#BA3452")))
        .child(label("Stop", 14., 640., "#A72848"))
        .child(label("Esc", 12., 510., "#A72848"));
    let privacy = if s.cloud && !s.desktop.visible {
        "Unmatched commands sent to OpenAI"
    } else {
        "Moonshine on device"
    };
    let state = if active { "Voice active" } else { "Mic off" };
    panel()
        .size(w, 168.)
        .px(22.)
        .py(16.)
        .gap(12.)
        .child(status(s))
        .child(
            row()
                .w_full()
                .gap(12.)
                .center_y()
                .child(voice)
                .child(field)
                .child(stop),
        )
        .child(
            row()
                .w_full()
                .h(32.)
                .center_y()
                .gap(9.)
                .child(dot(if active { "#C23458" } else { "#A3AAC0" }))
                .child(
                    label(
                        format!("{state}    /    {privacy}    /    Screen capture off"),
                        12.5,
                        460.,
                        GRAY,
                    )
                    .grow(1.)
                    .truncate(),
                )
                .child(if s.desktop.visible {
                    label("Local only", 13., 590., INDIGO)
                } else {
                    action("mode", mode, Cue::toggle_cloud)
                        .h(28.)
                        .px(9.)
                        .hover(c(TINT))
                        .child(label(mode, 13., 590., INDIGO))
                }),
        )
}

pub fn view(s: &Cue, cx: &mut Cx<Cue>) -> El {
    let (width, height) = cx.window_size();
    let w = width - 56.;
    let h = height - 48. - 44. - 36. - 168.;
    col()
        .w_full()
        .h_full()
        .fill(c(BG))
        .px(28.)
        .py(24.)
        .gap(18.)
        .child(header(s))
        .child(if s.desktop.visible {
            apps_page(s, w, h)
        } else {
            row()
                .size(w, h)
                .gap(18.)
                .child(chart(s, w - 314., h))
                .child(guide(s, h))
        })
        .child(deck(s, w))
}
fn app_badge(app: App, size: f32) -> El {
    let (tint, mark) = match app {
        App::Calculator => ("#353752", "±"),
        App::Calendar => ("#DD4B58", "31"),
        App::Notes => ("#CB8816", "≡"),
        App::Music => ("#C83574", "♫"),
        App::TextEdit => ("#2877D1", "Aa"),
        App::Reminders => ("#0B8E84", "✓"),
    };
    row()
        .size(size, size)
        .radius(size * 0.27)
        .center()
        .fill(c(tint))
        .child(label(mark, size * 0.49, 680., WHITE))
}

fn apps_page(s: &Cue, w: f32, h: f32) -> El {
    let left = w - 314.;
    let mut grid = panel()
        .size(left, h)
        .padding(24.)
        .gap(14.)
        .child(label("Open a Mac app", 22., 680., INK))
        .child(label(
            "Say “Open Calculator” or choose an app to preview.",
            14.,
            460.,
            GRAY,
        ));
    for group in APPS.chunks(3) {
        let mut line = row().gap(12.);
        for &app in group {
            let selected = s.desktop.preview.is_some_and(|p| p.app == app);
            let tile = action(app.name(), app.name(), move |s| {
                s.command(&format!("Open {}", app.name()), false)
            })
            .size((left - 72.) / 3., (h - 140.) / 2.)
            .radius(15.)
            .px(0.)
            .fill(c(if selected { TINT } else { BG }))
            .hover(c("#E8E6FF"))
            .border(1.5, c(if selected { PURPLE } else { BG }))
            .child(
                col()
                    .center()
                    .gap(10.)
                    .child(app_badge(app, 46.))
                    .child(label(
                        app.name(),
                        15.,
                        600.,
                        if selected { INDIGO } else { INK },
                    )),
            );
            line = line.child(tile);
        }
        grid = grid.child(line);
    }
    let mut card =
        panel()
            .size(296., h)
            .padding(22.)
            .gap(14.)
            .child(label("Action preview", 18., 660., INK));
    if let Some(preview) = s.desktop.preview {
        let title = format!("Open {}", preview.app.name());
        let can_dispatch =
            !s.in_phrase && s.voice != Voice::Starting && s.input.text.trim().is_empty();
        card = card
            .child(app_badge(preview.app, 45.))
            .child(label(format!("{title}?"), 20., 680., INK))
            .child(
                label(
                    "Say “Open it” or confirm below. Listening stops before the app opens.",
                    14.,
                    470.,
                    GRAY,
                )
                .w(250.)
                .wrap(),
            )
            .child(space())
            .child(label(
                format!("Expires in {}s", s.remaining()),
                13.,
                560.,
                GRAY,
            ))
            .child(if can_dispatch {
                action("confirm-open", &title, move |s| s.confirm_app(preview))
                    .h(42.)
                    .w_full()
                    .fill(c(INDIGO))
                    .hover(c("#4636C7"))
                    .child(label(title, 14., 650., WHITE))
            } else {
                row()
                    .w_full()
                    .h(42.)
                    .center()
                    .radius(10.)
                    .fill(c(BG))
                    .child(label("Waiting for input", 14., 540., GRAY))
            })
            .child(button("cancel-open", "Cancel", Cue::stop).w_full());
    } else {
        card=card.child(label("Nothing queued",15.,600.,INDIGO))
            .child(label("Choose a different app to replace a preview. Press Esc or say “Stop” to cancel.",14.,470.,GRAY).w(248.).wrap())
            .child(space())
            .child(label("Only these six apps can open. No screen access is needed.",13.,490.,GRAY).w(248.).wrap());
    }
    row().size(w, h).gap(18.).child(grid).child(card)
}
