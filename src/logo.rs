use crate::{
    Mic, Panel, answer,
    companion::{self, State},
};
use rune::{
    Color, Drag, El, Icon, Phase, ScrollSpec, Spring, TextStyle, Tx, col, el, icon, row, text,
};

const CHECK: Icon = Icon {
    name: "cue-done",
    view: 24.,
    body: r#"<path d="m4 12 5 5L20 6" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round"/>"#,
};

fn c(code: &str) -> Color {
    rune::color::hex(code).unwrap()
}
fn label(s: &str, color: &str) -> El {
    text(s.to_string())
        .font(TextStyle::new(13., 490.))
        .color(c(color))
}

fn pill(words: &str) -> El {
    row()
        .key("pill")
        .grow(1.)
        .min_w(0.)
        .h(46.)
        .center_y()
        .px(16.)
        .radius(23.)
        .fill(c("#19181F"))
        .child(label(words, "#F8F7FD").truncate_fade())
}

// Words that take more than one line, over the sites they came from.
fn note(words: &str, links: Vec<(String, String)>) -> El {
    let sites = links.into_iter().enumerate().map(|(i, (site, address))| {
        row()
            .key(format!("source{i}"))
            .role("link")
            .label(format!("Open {site}"))
            .help(address.clone())
            .center_y()
            .min_w(0.)
            .h(20.)
            .child(label(&site, "#C5B7FF").truncate_fade())
            .on_press(move |_: &mut Panel, tx: &mut Tx| {
                let _ = tx.open_url(&address);
            })
    });
    let sites: Vec<El> = sites.collect();
    let mut note = col()
        .key("notice")
        .grow(1.)
        .min_w(0.)
        .h_full()
        .px(14.)
        .py(10.)
        .gap(5.)
        .radius(16.)
        .fill(c("#19181F"))
        .child(
            col()
                .key("notice-scroll")
                .grow(1.)
                .min_h(0.)
                .w_full()
                .scroll(ScrollSpec {
                    stick_bottom: false,
                })
                .child(label(words, "#F8F7FD").wrap().w_full()),
        );
    if !sites.is_empty() {
        note = note.child(row().key("sources").w_full().gap(12.).children(sites));
    }
    note
}

fn mark(s: &Panel, scale: f32) -> El {
    let (tint, help) = match s.agent.state {
        State::Idle => ("#C5B7FF", "Click to speak · Right-click for your draft"),
        State::Listening if s.mic == Mic::Starting => ("#FAE6AB", "Starting · Click to cancel"),
        State::Listening if s.agent.live() => ("#87F4CF", "Hands-free · Say stop to finish"),
        State::Listening => ("#87F4CF", "Listening · Click to cancel"),
        State::Review(_) => ("#FBE1A1", "Say confirm or cancel"),
        State::Thinking | State::Applying if s.agent.live() => {
            ("#EDDBFF", "Working · Say stop or actually to interrupt")
        }
        State::Thinking | State::Applying => ("#EDDBFF", "Working · Click to stop waiting"),
        State::Screen(_) => ("#EDDBFF", "Working · Speak to change course, click to stop"),
        State::Answer(_) => ("#87F4CF", "Say what’s next · Click to dismiss"),
        State::Done if s.mic == Mic::Listening => ("#87F4CF", "Done · Say what’s next"),
        State::Done => ("#87F4CF", "Done"),
        State::Notice(_) => ("#F9B8A4", "Click to try again"),
    };
    let mut glyph = row().center().gap(2.8);
    if s.agent.state == State::Done {
        glyph = glyph.child(icon(&CHECK, 23.).color(c(tint)));
    } else {
        for (i, base) in [5., 15., 23., 11., 6.].into_iter().enumerate() {
            let height = match s.agent.state {
                State::Listening | State::Answer(_) if s.mic == Mic::Listening => {
                    4. + base * (0.27 + f32::from(s.levels[22 + i]) / 105.)
                }
                // Quiet dots that rise when the user speaks up.
                State::Screen(_) => 3.5 + base * f32::from(s.levels[22 + i]) / 105.,
                State::Thinking | State::Applying => 3.5,
                _ => base,
            };
            glyph = glyph.child(
                el().key(format!("bar{i}"))
                    .size(3.1, height)
                    .radius(1.6)
                    .fill(c(tint))
                    .motion(Spring::new(0.12, 0.)),
            );
        }
    }
    row()
        .size(46., 46.)
        .center()
        .key("logo")
        .role("button")
        .label(help)
        .help(help)
        .radius(23.)
        .fill(c("#19181F"))
        .hover(c("#282636"))
        .border(
            1.4,
            c(if s.agent.live() && s.mic == Mic::Listening {
                "#87F4CF"
            } else if s.mic == Mic::Listening {
                tint
            } else {
                "#4A4659"
            }),
        )
        .on_secondary_press(|s: &mut Panel, _, _| s.editor())
        .on_drag(move |s: &mut Panel, d: &mut Drag, _| match d.phase {
            Phase::Down => d.set_data_xy(d.window_point()),
            Phase::Move => {
                if d.dx.hypot(d.dy) > 4. {
                    d.data = 1.;
                }
                if d.data != 0.
                    && let (Some((x, y)), Some(handle)) = (d.screen_point(), &s.handle)
                {
                    let [px, py] = d.data_xy();
                    handle.set_position((x - (px * scale) as i32, y - (py * scale) as i32));
                }
            }
            Phase::Up if d.data == 0. && !d.cancelled() => s.engage(),
            _ => {}
        })
        .child(glyph)
}

pub fn view(s: &Panel, scale: f32) -> El {
    let root = row()
        .key("companion")
        .w_full()
        .h_full()
        .center()
        .gap(7.)
        .px(4.);
    let detail = match &s.agent.state {
        State::Review(message) => col()
            .key("proposal")
            .grow(1.)
            .min_w(0.)
            .h_full()
            .py(10.)
            .px(13.)
            .gap(7.)
            .radius(16.)
            .fill(c("#19181F"))
            .child(
                col()
                    .key("review-scroll")
                    .grow(1.)
                    .min_h(0.)
                    .w_full()
                    .scroll(ScrollSpec {
                        stick_bottom: false,
                    })
                    .child(label(message, "#F8F7FD").wrap().w_full()),
            )
            .child(
                row()
                    .center_y()
                    .gap(9.)
                    .child(label("Say “confirm” or “cancel”", "#C5C2D0"))
                    .child(el().grow(1.))
                    .child(
                        row()
                            .center()
                            .radius(8.)
                            .h(26.)
                            .px(9.)
                            .key("confirm")
                            .role("button")
                            .label("Confirm action")
                            .fill(c("#C5B7FF"))
                            .hover(c("#D7CEFF"))
                            .child(label("Confirm", "#17151D"))
                            .on_press(Panel::approve),
                    ),
            ),
        State::Screen(step) => pill(step),
        State::Answer(raw) => {
            let answer = answer::read(raw);
            if s.agent.size().1 == companion::SMALL.1 {
                pill(&answer.text)
            } else {
                note(&answer.text, answer.links)
            }
        }
        State::Notice(message) => note(message, vec![]),
        _ => return root.child(mark(s, scale)),
    };
    root.child(detail).child(mark(s, scale))
}
