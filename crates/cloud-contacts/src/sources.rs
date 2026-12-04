//! What a command showed, said to an agent's harness that asked: where `GHOST_SOURCES` names a file, each contact
//! a command lists or shows is a line added to it, one JSON object a contact. Ghost draws them as cards under its
//! answer (its CONTRACTS.md, "Sources"). Nothing is written where the variable is not set, and a file that cannot
//! be written changes nothing the command does.
use std::io::Write;
use std::path::Path;

use serde_json::json;

use crate::book::Entry;
use crate::model::{Field, Multi};

/// The contacts of one command that are said: Ghost reads a file's first 400 lines and draws six cards, and a
/// whole address book listed is thousands.
const MOST: usize = 100;
/// The numbers and the addresses of a contact that are said, of each.
const FEW: usize = 3;
/// The characters of `text` that are said.
const TEXT: usize = 300;

/// Shown in full (`show`, an `export` of named contacts), or among a list's or a search's contacts.
#[derive(Clone, Copy)]
pub enum How {
    Read,
    Listed,
}

/// One line a contact: the app, the contact's ID, the name the list shows it under, the organisation it is of
/// (else the account it is in) and its first phone numbers and email addresses.
fn lines<'a>(how: How, entries: impl IntoIterator<Item = &'a Entry>) -> String {
    let how = match how {
        How::Read => "read",
        How::Listed => "listed",
    };
    let mut out = String::new();
    for e in entries.into_iter().take(MOST) {
        let c = &e.contact;
        let title = c.display_name();
        // A company card is shown under its company's name already.
        let company = c.field(Field::Company).trim();
        let from = if company.is_empty() || company == title {
            e.account.as_str()
        } else {
            company
        };
        let mut line = json!({ "app": "cloud-contacts", "id": e.id(), "how": how, "title": title });
        if !from.is_empty() {
            line["from"] = json!(from);
        }
        let text = [Multi::Phone, Multi::Email]
            .into_iter()
            .flat_map(|m| c.values(m).into_iter().take(FEW))
            .map(|l| l.value.trim().to_owned())
            .filter(|v| !v.is_empty())
            .collect::<Vec<_>>()
            .join(", ");
        if !text.is_empty() {
            line["text"] = json!(text.chars().take(TEXT).collect::<String>());
        }
        out.push_str(&line.to_string());
        out.push('\n');
    }
    out
}

fn say_to<'a>(file: &Path, how: How, entries: impl IntoIterator<Item = &'a Entry>) {
    let lines = lines(how, entries);
    if lines.is_empty() {
        return;
    }
    // Added to, never rewritten: other commands of the same turn say theirs in the same file.
    if let Ok(mut file) = std::fs::OpenOptions::new().append(true).create(true).open(file) {
        let _ = file.write_all(lines.as_bytes());
    }
}

/// Say the contacts a command showed, where a harness asked.
pub fn say<'a>(how: How, entries: impl IntoIterator<Item = &'a Entry>) {
    if let Some(file) = std::env::var_os("GHOST_SOURCES").filter(|file| !file.is_empty()) {
        say_to(Path::new(&file), how, entries);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Change, Contact, parse_labeled};

    fn entry(id: &str, changes: &[Change]) -> Entry {
        let mut contact = Contact::new(false);
        contact.0.insert("contactId".into(), json!(id));
        contact.apply(changes).unwrap();
        Entry {
            account: "icloud".into(),
            provider: "icloud".into(),
            contact,
            me: false,
        }
    }

    fn said(file: &Path) -> Vec<serde_json::Value> {
        std::fs::read_to_string(file)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect()
    }

    #[test]
    fn each_contact_a_command_showed_is_a_line_added_to_the_file() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("sources.jsonl");
        let ann = entry(
            "ANN",
            &[
                Change::Set(Field::First, "Ann".into()),
                Change::Set(Field::Last, "Lee".into()),
                Change::Set(Field::Company, "Acme".into()),
                Change::Add(Multi::Phone, parse_labeled("+1 555 010 0100", "MOBILE")),
                Change::Add(Multi::Email, parse_labeled("ann@acme.example", "HOME")),
            ],
        );
        let bare = entry("BARE", &[Change::Set(Field::Nickname, "Bo".into())]);
        say_to(&file, How::Listed, [&ann, &bare]);
        say_to(&file, How::Read, [&ann]);
        say_to(&file, How::Listed, []);
        let said = said(&file);
        assert_eq!(said.len(), 3);
        assert_eq!(
            said[0],
            json!({ "app": "cloud-contacts", "id": "icloud:ANN", "how": "listed", "title": "Ann Lee", "from": "Acme", "text": "+1 555 010 0100, ann@acme.example" })
        );
        // Nothing to say of it but its name and its account: no `text`, and never an `at`.
        assert_eq!(
            said[1],
            json!({ "app": "cloud-contacts", "id": "icloud:BARE", "how": "listed", "title": "Bo", "from": "icloud" })
        );
        assert_eq!(
            (said[2]["how"].as_str(), said[2]["id"].as_str()),
            (Some("read"), Some("icloud:ANN"))
        );
    }

    #[test]
    fn a_long_list_says_its_first_hundred_and_a_long_text_its_first_characters() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("sources.jsonl");
        let many: Vec<Entry> = (0..250)
            .map(|n| entry(&format!("C{n}"), &[Change::Set(Field::First, format!("Person {n}"))]))
            .collect();
        say_to(&file, How::Listed, &many);
        let said_many = said(&file);
        assert_eq!(said_many.len(), MOST);
        assert_eq!(said_many[99]["id"], "icloud:C99");

        // Cut between characters, not inside one.
        let long = format!("{}@example.com", "é".repeat(400));
        let wordy = entry("W", &[Change::Add(Multi::Email, parse_labeled(&long, "HOME"))]);
        let line = lines(How::Read, [&wordy]);
        let v: serde_json::Value = serde_json::from_str(line.trim_end()).unwrap();
        assert_eq!(v["text"].as_str().unwrap().chars().count(), TEXT);
    }
}
