use std::{
    io::{self, Write},
    process::{Command, Stdio},
};

pub fn open(text: &str) -> io::Result<()> {
    let mut open = Command::new("/usr/bin/open");
    open.args(["-a", "/System/Applications/TextEdit.app", "-f"])
        .env_remove("OPENAI_API_KEY");
    pipe(&mut open, text)
}

// The draft is plain stdin. No shell, file name, script or command-line argument
// is ever constructed from speech. Wait for Launch Services on a worker thread.
fn pipe(command: &mut Command, text: &str) -> io::Result<()> {
    let mut child = command.stdin(Stdio::piped()).spawn()?;
    let written = child.stdin.take().unwrap().write_all(text.as_bytes());
    let status = child.wait()?;
    written?;
    if !status.success() {
        return Err(io::Error::other("TextEdit handoff failed"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sends_only_literal_utf8_and_checks_the_exit_code() {
        let text = "It’s café time.\n$(date) $HOME ; --help 🍰";
        let mut compare = Command::new("/usr/bin/grep");
        compare.args(["-Fqx", "--", "$(date) $HOME ; --help 🍰"]);
        pipe(&mut compare, text).unwrap();
        let mut fail = Command::new("/usr/bin/false");
        assert!(pipe(&mut fail, text).is_err());
    }
}
