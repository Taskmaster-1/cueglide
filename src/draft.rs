use rune::TextEdit;
use std::ops::Range;

#[derive(Default)]
pub struct Draft {
    pub input: TextEdit,
    // Only an unmodified dictated phrase can be the target of "actually".
    last: Option<Range<usize>>,
    correcting: bool,
}

impl Draft {
    pub fn can_correct(&self) -> bool {
        self.last.is_some()
    }

    pub fn manual_change(&mut self) {
        self.last = None;
        self.correcting = false;
    }

    pub fn undo(&mut self) {
        self.manual_change();
        self.input.undo();
    }

    pub fn cancel_correction(&mut self) {
        self.correcting = false;
    }

    pub fn dictate(&mut self, text: &str) -> &'static str {
        let text = text.trim();
        if text.is_empty() {
            return "";
        }
        let words = command(text);
        let lower = words.to_ascii_lowercase();
        let correcting = std::mem::take(&mut self.correcting);
        match lower.as_str() {
            "undo" | "undo that" | "scratch that" => {
                self.undo();
                return "";
            }
            "redo" | "redo that" => {
                self.manual_change();
                self.input.redo();
                return "";
            }
            "new paragraph" | "new line" => {
                self.manual_change();
                self.append(if lower == "new line" { "\n" } else { "\n\n" });
                return "";
            }
            "actually" if self.last.is_some() => {
                self.correcting = true;
                return "Say the new phrase";
            }
            _ => {}
        }
        if let Some(edit) = lower.strip_prefix("replace ") {
            let Some((from, _)) = edit.split_once(" with ") else {
                return "Try “replace Friday with Monday”";
            };
            // ASCII case conversion preserves byte offsets into the source.
            let original = &words["replace ".len()..];
            let to = original[from.len() + " with ".len()..].trim();
            return self.replace(original[..from.len()].trim(), to);
        }
        let correction = lower
            .strip_prefix("actually")
            .filter(|s| s.starts_with([' ', ',', ':', '—']))
            .map(|_| text["actually".len()..].trim_start_matches([' ', ',', ':', '—']));
        let literal = lower
            .strip_prefix("type ")
            .map(|_| text["type ".len()..].trim());
        if let (Some(range), Some(value)) =
            (self.last.clone(), correction.or(correcting.then_some(text)))
            && !value.is_empty()
        {
            self.input.set_selection(range.start, range.end);
            self.input.insert(value);
            self.last = Some(range.start..range.start + value.len());
            return "Last phrase corrected";
        }
        let value = literal.unwrap_or(text);
        let space = !self.input.text.is_empty() && !self.input.text.ends_with(char::is_whitespace);
        if space {
            self.append(&format!(" {value}"));
        } else {
            self.append(value);
        }
        self.last = Some(self.input.text.len() - value.len()..self.input.text.len());
        ""
    }

    fn append(&mut self, text: &str) {
        let end = self.input.text.len();
        self.input.set_selection(end, end);
        self.input.insert(text);
    }

    fn replace(&mut self, from: &str, to: &str) -> &'static str {
        if from.is_empty() || to.is_empty() {
            return "Say both the original and the replacement";
        }
        let draft = &self.input.text;
        let is_word = |c: char| c.is_alphanumeric() || c == '_';
        let mut matches = draft.char_indices().filter_map(|(start, _)| {
            let end = start + from.len();
            let candidate = draft.get(start..end)?;
            (candidate.eq_ignore_ascii_case(from)
                && !draft[..start].ends_with(is_word)
                && !draft[end..].starts_with(is_word))
            .then_some(start..end)
        });
        let Some(range) = matches.next() else {
            return "No match found. Try a different phrase";
        };
        if matches.next().is_some() {
            return "More than one match. Say a longer phrase";
        }
        let mut value = to.to_owned();
        if draft[range.clone()].starts_with(char::is_uppercase)
            && let Some(first) = value.chars().next()
        {
            value.replace_range(..first.len_utf8(), &first.to_uppercase().to_string());
        }
        self.manual_change();
        self.input.set_selection(range.start, range.end);
        self.input.insert(&value);
        "Replaced one phrase"
    }
}

pub fn command(text: &str) -> &str {
    text.trim()
        .trim_end_matches(['.', '!', '?', ','])
        .trim_end()
}
