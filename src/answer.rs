//! An answer can name its sources as Markdown links. The panel shows the words,
//! and below them each link under the name of the site it really opens.

const MOST: usize = 3;

#[derive(Debug, Default, PartialEq)]
pub struct Answer {
    pub text: String,
    /// The site to show, and the address to open.
    pub links: Vec<(String, String)>,
}

pub fn read(raw: &str) -> Answer {
    let mut answer = Answer::default();
    let mut rest = raw;
    while let Some(start) = rest.find('[') {
        answer.text.push_str(&rest[..start]);
        let Some((name, address, end)) = link(&rest[start..]) else {
            answer.text.push('[');
            rest = &rest[start + 1..];
            continue;
        };
        rest = &rest[start + end..];
        if !is_source(&answer.text, name, rest) {
            answer.text.push_str(name);
        }
        if let Some(site) = site(address)
            && answer.links.len() < MOST
            && !answer.links.iter().any(|(known, _)| *known == site)
        {
            answer.links.push((site, address.to_owned()));
        }
    }
    answer.text.push_str(rest);
    answer.text = tidy(&answer.text);
    answer
}

// “[name](https://…)” at the start of the text, and where it ends.
fn link(text: &str) -> Option<(&str, &str, usize)> {
    let middle = text.find("](")?;
    let name = &text[1..middle];
    let address = &text[middle + 2..];
    if name.contains(['\n', '['])
        || !["https://", "http://"]
            .iter()
            .any(|s| address.starts_with(s))
    {
        return None;
    }
    // An address can hold parentheses of its own, in pairs.
    let mut depth = 0;
    for (i, c) in address.char_indices() {
        match c {
            '(' => depth += 1,
            ')' if depth == 0 => return Some((name, &address[..i], middle + 2 + i + 1)),
            ')' => depth -= 1,
            _ if c.is_whitespace() => return None,
            _ => {}
        }
    }
    None
}

// The site, whatever the link says about itself.
fn site(address: &str) -> Option<String> {
    let host = address.split_once("://")?.1;
    let host = host.split(['/', '?', '#', ':']).next()?.to_lowercase();
    let host = host.strip_prefix("www.").unwrap_or(&host);
    (host.contains('.') && !host.contains('@')).then(|| host.to_owned())
}

// A source stands apart from the sentence. Any other link is part of it, so
// its words stay.
fn is_source(before: &str, name: &str, after: &str) -> bool {
    let before = before.trim_end_matches(' ');
    let last = before.chars().last();
    let stands_apart = last.is_none_or(|c| ".!?:(\n,;”\"".contains(c));
    let ends = after
        .trim_start_matches(' ')
        .chars()
        .next()
        .is_none_or(|c| ".!?),;\n[".contains(c));
    let is_site = name.contains('.') && !name.contains(' ');
    let after_comma = last.is_some_and(|c| ",;".contains(c));
    ends && (stands_apart && !after_comma || is_site)
}

// Takes out what the links leave behind.
fn tidy(text: &str) -> String {
    let mut lines: Vec<String> = vec![];
    for line in text.replace("**", "").lines() {
        let mut line = line.to_owned();
        while let Some(start) = line.find('(')
            && let Some(length) = line[start..].find(')')
            && line[start + 1..start + length]
                .chars()
                .all(|c| " ,;".contains(c))
        {
            line.replace_range(start..=start + length, "");
        }
        let mut clean = String::new();
        for word in line.split(' ').filter(|w| !w.is_empty()) {
            let is_mark = word.chars().all(|c| ".,;!?".contains(c));
            if !clean.is_empty() && !is_mark {
                clean.push(' ');
            }
            // “It rained. .” ended twice.
            if !(is_mark && clean.ends_with(['.', '!', '?', ':'])) {
                clean.push_str(word);
            }
        }
        let is_label = ["source:", "sources:"].contains(&clean.to_lowercase().as_str());
        if !is_label && !(clean.is_empty() && lines.last().is_none_or(String::is_empty)) {
            lines.push(clean);
        }
    }
    let text = lines.join("\n");
    let text = text.trim_end();
    let lower = text.to_lowercase();
    ["sources:", "source:"]
        .iter()
        .find(|label| lower.ends_with(*label))
        .map_or(text, |label| text[..text.len() - label.len()].trim_end())
        .to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shown(raw: &str) -> (String, Vec<String>) {
        let answer = read(raw);
        let sites = answer.links.into_iter().map(|(site, _)| site).collect();
        (answer.text, sites)
    }

    #[test]
    fn sources_move_below_the_words() {
        for raw in [
            "Goa will be sunny, 31°. [imd.gov.in](https://mausam.imd.gov.in/goa)",
            "Goa will be sunny, 31° ([imd.gov.in](https://mausam.imd.gov.in/goa)).",
            "Goa will be sunny, 31° [mausam.imd.gov.in](https://mausam.imd.gov.in/goa).",
            "Goa will be sunny, 31°.\n\nSource: [IMD Goa](https://mausam.imd.gov.in/goa)",
            "Goa will be sunny, 31°.\n[IMD](https://mausam.imd.gov.in/goa)\n",
            "Goa will be sunny, 31°. Sources: [IMD](https://mausam.imd.gov.in/goa).",
        ] {
            let (text, sites) = shown(raw);
            assert_eq!(
                text.trim_end_matches('.'),
                "Goa will be sunny, 31°",
                "{raw}"
            );
            assert_eq!(sites, ["mausam.imd.gov.in"], "{raw}");
        }
        let two = "Spain won 2–1 ([bbc.com](https://www.bbc.com/a), [fifa.com](https://fifa.com)).";
        assert_eq!(
            shown(two),
            (
                "Spain won 2–1.".into(),
                vec!["bbc.com".into(), "fifa.com".into()]
            )
        );
        assert_eq!(
            read(two).links[0].1,
            "https://www.bbc.com/a",
            "it opens the whole address"
        );
    }

    #[test]
    fn links_inside_a_sentence_keep_their_words() {
        let (text, sites) = shown(
            "Read [the guide](https://example.com/Goa_(state)?a=1#b) first, then ask [Sam](https://sam.dev) about it.",
        );
        assert_eq!(text, "Read the guide first, then ask Sam about it.");
        assert_eq!(sites, ["example.com", "sam.dev"]);
        assert_eq!(
            read("See [it](https://en.wikipedia.org/wiki/Goa_(state)) now.").links[0].1,
            "https://en.wikipedia.org/wiki/Goa_(state)"
        );
    }

    #[test]
    fn only_plain_web_addresses_become_links() {
        for raw in [
            "Press [here](javascript:alert(1)) now",
            "Open [it](file:///etc/hosts) now",
            "An [aside] and (another)",
            "Unfinished [link](https://example.com",
            "Two [words](https://exa mple.com) apart",
        ] {
            assert_eq!(shown(raw), (raw.to_owned(), vec![]), "{raw}");
        }
        // The name can't pretend to be another site.
        let trick = read("Done. [apple.com](https://apple.com@evil.example/login)");
        assert!(trick.links.is_empty(), "{trick:?}");
        let other = read("Done. [apple.com](https://evil.example/apple.com)");
        assert_eq!(other.links[0].0, "evil.example");
        // One name for each site, and only a few of them.
        let many: String = ["a.com", "a.com", "b.com", "c.com", "d.com"]
            .iter()
            .map(|s| format!(" [{s}](https://{s})"))
            .collect();
        assert_eq!(
            shown(&format!("Done.{many}")).1,
            ["a.com", "b.com", "c.com"]
        );
    }

    #[test]
    fn plain_answers_stay_as_they_are() {
        for raw in [
            "It’s 4 pm.",
            "Your reply to Sam is written. Want me to send it?",
            "First line.\nSecond line, with 1,000 (one thousand) items.",
        ] {
            assert_eq!(shown(raw), (raw.to_owned(), vec![]));
        }
        assert_eq!(shown("**Lima** is the capital.").0, "Lima is the capital.");
    }
}
