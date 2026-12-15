use serde::{Deserialize, Serialize};

#[derive(Default, Debug, PartialEq, Eq, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Plot {
    #[default]
    Line,
    Bar,
}

#[derive(Default, Debug, PartialEq, Eq, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Legend {
    #[default]
    Top,
    Bottom,
    Right,
    Left,
    Hidden,
}

impl Legend {
    pub fn position(self) -> &'static str {
        match self {
            Self::Top => "at the top",
            Self::Bottom => "below the chart",
            Self::Right => "on the right",
            Self::Left => "on the left",
            Self::Hidden => "hidden",
        }
    }
}

#[derive(Default, Debug, PartialEq, Eq, Clone, Copy, Serialize)]
pub struct Chart {
    pub plot: Plot,
    pub legend: Legend,
}

#[derive(Debug, PartialEq, Eq, Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Plan {
    pub plot: Option<Plot>,
    pub legend: Option<Legend>,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Command {
    Edit(Plan),
    Undo,
    Reset,
    Stop,
    Unknown,
}

pub fn parse(input: &str) -> Command {
    let lower = input.to_lowercase().replace(['’', '\''], "");
    let words: Vec<_> = lower
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect();
    let has = |s| words.contains(&s);
    if has("stop") || has("cancel") || has("enough") {
        return Command::Stop;
    }
    if has("dont") || has("not") || has("never") || has("without") {
        return Command::Unknown;
    }
    if has("undo") || words.ends_with(&["go", "back"]) {
        return Command::Undo;
    }
    if has("reset") || words.ends_with(&["start", "over"]) {
        return Command::Reset;
    }
    let plot = words.iter().rev().find_map(|&word| match word {
        "bar" | "bars" | "barchart" | "columns" | "column" => Some(Plot::Bar),
        "line" | "lines" | "linechart" => Some(Plot::Line),
        _ => None,
    });
    let placement = words.iter().rev().find_map(|&word| match word {
        "bottom" | "below" | "under" | "underneath" | "down" => Some(Legend::Bottom),
        "top" | "above" | "up" => Some(Legend::Top),
        "right" => Some(Legend::Right),
        "left" => Some(Legend::Left),
        _ => None,
    });
    let legend = if has("legend") || has("key") {
        if has("hide") || has("remove") {
            Some(Legend::Hidden)
        } else {
            placement.or_else(|| has("show").then_some(Legend::Top))
        }
    } else if words.len() <= 2 || has("actually") || has("instead") || has("move") || has("put") {
        placement
    } else {
        None
    };
    if plot.is_some() || legend.is_some() {
        Command::Edit(Plan { plot, legend })
    } else {
        Command::Unknown
    }
}

// A reply must still match both the latest instruction and the visible chart.
#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub struct Ticket {
    generation: u64,
    pub chart: Chart,
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub struct Move {
    ticket: Ticket,
    pub target: Legend,
}

#[derive(Default)]
pub struct Editor {
    generation: u64,
    pub chart: Chart,
    pub pending: Option<Move>,
    previous: Option<Chart>,
}

impl Editor {
    fn ticket(&self) -> Ticket {
        Ticket {
            generation: self.generation,
            chart: self.chart,
        }
    }
    pub fn interrupt(&mut self) -> Ticket {
        self.generation += 1;
        self.pending = None;
        self.ticket()
    }
    pub fn apply(&mut self, ticket: Ticket, plan: Plan) -> bool {
        if ticket != self.ticket() {
            return false;
        }
        self.interrupt();
        let before = self.chart;
        let next = Chart {
            plot: plan.plot.unwrap_or(before.plot),
            legend: plan.legend.unwrap_or(before.legend),
        };
        if next == before {
            return true;
        }
        self.previous = Some(before);
        self.chart.plot = next.plot;
        if before.plot != next.plot && before.legend != next.legend {
            self.pending = Some(Move {
                ticket: self.ticket(),
                target: next.legend,
            });
        } else {
            self.chart.legend = next.legend;
        }
        true
    }
    pub fn finish(&mut self, step: Move) -> bool {
        if self.pending != Some(step) {
            return false;
        }
        let valid = step.ticket == self.ticket();
        self.interrupt();
        if valid {
            self.chart.legend = step.target;
        }
        valid
    }
    pub fn can_undo(&self) -> bool {
        self.previous.is_some()
    }
    pub fn undo(&mut self) {
        self.interrupt();
        if let Some(previous) = self.previous.take() {
            self.chart = previous;
        }
    }
    pub fn reset(&mut self) {
        self.interrupt();
        self.chart = Chart::default();
        self.previous = None;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn begin(e: &mut Editor) -> Move {
        let Command::Edit(plan) = parse("Make this a bar chart and move the legend below.") else {
            panic!()
        };
        let request = e.interrupt();
        assert!(e.apply(request, plan));
        assert_eq!(
            e.chart,
            Chart {
                plot: Plot::Bar,
                legend: Legend::Top
            }
        );
        e.pending.unwrap()
    }

    #[test]
    fn correction_skips_bottom_even_after_late_delivery() {
        let mut e = Editor::default();
        let stale = begin(&mut e);
        let correction = e.interrupt();
        assert!(!e.finish(stale));
        let Command::Edit(plan) = parse("Actually, put the legend on the right.") else {
            panic!()
        };
        assert!(e.apply(correction, plan));
        assert!(!e.finish(stale));
        assert_eq!(
            e.chart,
            Chart {
                plot: Plot::Bar,
                legend: Legend::Right
            }
        );
    }

    #[test]
    fn stop_or_reset_cannot_resurrect_a_move_or_reply() {
        let mut e = Editor::default();
        let stale = begin(&mut e);
        let waiting = e.interrupt();
        e.reset();
        assert!(!e.apply(
            waiting,
            Plan {
                plot: Some(Plot::Bar),
                legend: None
            }
        ));
        let fresh = begin(&mut e);
        assert!(!e.finish(stale));
        assert!(e.finish(fresh));
        assert!(!e.finish(fresh));
        assert_eq!(e.chart.legend, Legend::Bottom);
        e.undo();
        assert_eq!(e.chart, Chart::default());
    }

    #[test]
    fn external_change_blocks_move_and_model_reply() {
        let mut e = Editor::default();
        let step = begin(&mut e);
        e.chart.legend = Legend::Hidden;
        assert!(!e.finish(step));
        let ticket = e.interrupt();
        e.chart.legend = Legend::Left;
        assert!(!e.apply(
            ticket,
            Plan {
                plot: None,
                legend: Some(Legend::Right)
            }
        ));
    }

    #[test]
    fn language_and_controls() {
        assert_eq!(
            parse("Actually, put it on the RIGHT!"),
            Command::Edit(Plan {
                plot: None,
                legend: Some(Legend::Right)
            })
        );
        assert_eq!(
            parse("please hide the legend"),
            Command::Edit(Plan {
                plot: None,
                legend: Some(Legend::Hidden)
            })
        );
        assert_eq!(parse("Bar chart, stop."), Command::Stop);
        assert_eq!(parse("Don’t move the legend left"), Command::Unknown);
        assert_eq!(parse("open my calendar"), Command::Unknown);
        assert_eq!(parse("Undo"), Command::Undo);
        assert_eq!(parse("reset"), Command::Reset);
    }

    #[test]
    fn response_is_limited_to_editor_controls() {
        for bad in [
            r#"{"plot":"area","legend":null}"#,
            r#"{"plot":null,"legend":"send"}"#,
            r#"{"plot":"line","legend":"top","url":"example"}"#,
        ] {
            assert!(serde_json::from_str::<Plan>(bad).is_err());
        }
    }
}
