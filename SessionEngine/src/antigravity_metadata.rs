//! Antigravity CLI transcripts, bound through the process itself. While it shows a conversation
//! the CLI holds `presence/<conversation>.lock` open for writing, and it appends every finished
//! step to `brain/<conversation>/.system_generated/logs/transcript.jsonl` as it happens. The
//! SQLite store beside them lags by up to half a minute and is not read.
use crate::{
    model::Session,
    process::{self, Provider},
    session_data::{self, TranscriptCache},
};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
};

pub fn read(
    sessions: &[&Session],
    cache: &mut TranscriptCache,
) -> HashMap<String, session_data::Metadata> {
    let targets: Vec<_> = sessions
        .iter()
        .filter(|s| s.provider == Provider::Antigravity)
        .collect();
    if targets.is_empty() {
        return HashMap::new();
    }
    let Some(home) = std::env::var_os("HOME").map(PathBuf::from) else {
        return HashMap::new();
    };
    let native = std::fs::canonicalize(home.join(".gemini/antigravity-cli")).ok();
    let profiles = std::fs::canonicalize(
        home.join("Library/Application Support/AI Fleet/ProviderProfiles/antigravity"),
    )
    .ok();
    if native.is_none() && profiles.is_none() {
        return HashMap::new();
    }
    targets
        .into_iter()
        .filter_map(|s| {
            let opened = process::writable_files(s.pid, s.started)?;
            let (root, conversation) = only_conversation(
                opened.iter().map(|file| file.path.as_path()),
                native.as_deref(),
                profiles.as_deref(),
            )?;
            let directory = root.join("brain").join(&conversation);
            let transcript =
                std::fs::canonicalize(directory.join(".system_generated/logs/transcript.jsonl"))
                    .ok()?;
            if !transcript.starts_with(&directory) {
                return None;
            }
            let metadata = cache.read(
                &transcript,
                None,
                Provider::Antigravity,
                &conversation,
                |text| session_data::parse(text, Provider::Antigravity, &conversation),
            )?;
            Some((s.id.clone(), metadata))
        })
        .collect()
}

/// Two distinct writable presence locks leave the active conversation ambiguous.
fn only_conversation<'a>(
    paths: impl Iterator<Item = &'a Path>,
    native: Option<&Path>,
    profiles: Option<&Path>,
) -> Option<(PathBuf, String)> {
    let mut matches = paths.filter_map(|file| presence_lock(file, native, profiles));
    let first = matches.next()?;
    matches.all(|other| other == first).then_some(first)
}

fn presence_lock(
    file: &Path,
    native: Option<&Path>,
    profiles: Option<&Path>,
) -> Option<(PathBuf, String)> {
    let presence = file
        .parent()
        .filter(|dir| dir.file_name().is_some_and(|name| name == "presence"))?;
    let root = presence.parent()?;
    let private = profiles
        .and_then(|profiles| {
            let profile = root.parent()?;
            profile.strip_prefix(profiles).ok()?.to_str()
        })
        .is_some_and(|id| {
            (uuid(id) || id == "default")
                && root
                    .file_name()
                    .is_some_and(|name| name == "antigravity-cli")
        });
    if Some(root) != native && !private {
        return None;
    }
    let id = file
        .file_name()?
        .to_str()?
        .strip_suffix(".lock")
        .filter(|id| uuid(id))?;
    Some((root.to_owned(), id.to_owned()))
}

/// The id becomes a path component, so it must be nothing but a UUID.
fn uuid(id: &str) -> bool {
    id.len() == 36
        && id.bytes().enumerate().all(|(i, c)| {
            if [8, 13, 18, 23].contains(&i) {
                c == b'-'
            } else {
                c.is_ascii_hexdigit()
            }
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_single_presence_lock_names_the_conversation() {
        let root = Path::new("/Users/me/.gemini/antigravity-cli");
        let id = "61c12e25-0a39-48f9-be84-33f837dce041";
        let other = "e939662f-e855-4dac-bc94-0b884c2c97a6";
        let valid = root.join(format!("presence/{id}.lock"));
        let other = root.join(format!("presence/{other}.lock"));
        let log = root.join("log/cli.log");
        let invalid = root.join("presence/placeholder.lock");
        let bind = |files: &[&PathBuf]| {
            only_conversation(files.iter().map(|file| file.as_path()), Some(root), None)
        };
        assert_eq!(
            bind(&[&valid, &log, &valid]),
            Some((root.to_owned(), id.to_owned()))
        );
        assert_eq!(bind(&[&invalid, &log]), None);
        assert_eq!(bind(&[&valid, &other]), None);
    }

    #[test]
    fn a_private_presence_lock_points_to_its_own_transcript_root() {
        let profiles = Path::new(
            "/Users/me/Library/Application Support/AI Fleet/ProviderProfiles/antigravity",
        );
        let root = profiles.join("61c12e25-0a39-48f9-be84-33f837dce041/antigravity-cli");
        let id = "e939662f-e855-4dac-bc94-0b884c2c97a6";
        let file = root.join("presence").join(format!("{id}.lock"));
        assert_eq!(
            presence_lock(&file, None, Some(profiles)),
            Some((root, id.to_owned()))
        );
        let outside = profiles
            .join("not-a-profile/antigravity-cli/presence")
            .join(format!("{id}.lock"));
        assert!(presence_lock(&outside, None, Some(profiles)).is_none());
    }
}
