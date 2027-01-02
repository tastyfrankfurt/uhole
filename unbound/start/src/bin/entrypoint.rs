//! Starts Unbound. Run as root, it first gives Unbound's files to UNBOUND_UID
//! and UNBOUND_GID and drops to them. It is process 1 of the container until
//! Unbound replaces it.

use std::env;
use std::error::Error;
use std::fs;
use std::io;
use std::os::unix::fs::{MetadataExt, lchown};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, ExitCode};
use std::sync::Arc;
use std::sync::atomic::AtomicBool;

use signal_hook::consts::{SIGINT, SIGTERM};
use signal_hook::flag::register_conditional_shutdown;

const ROOT: &str = "/usr/local/unbound";

/// Reads a user or group id. Without a value it is 1000.
fn parse_id(name: &str, value: &str) -> Result<u32, String> {
    if value.is_empty() {
        return Ok(1000);
    }
    match value.parse() {
        // The highest number means "leave unchanged" to chown and setuid.
        Ok(id) if id != u32::MAX => Ok(id),
        _ => Err(format!("{name} must be a number, not '{value}'")),
    }
}

fn id_from_env(name: &str) -> Result<u32, String> {
    parse_id(name, &env::var(name).unwrap_or_default())
}

/// Changes the owner of everything below a path. Skips what can't be changed,
/// such as read-only mounts.
fn give(path: &Path, uid: u32, gid: u32) {
    let _ = lchown(path, Some(uid), Some(gid));
    if path.is_symlink() {
        return;
    }
    for entry in fs::read_dir(path).into_iter().flatten().flatten() {
        give(&entry.path(), uid, gid);
    }
}

/// Replaces the _unbound line of a passwd or group file.
fn with_line(text: &str, line: &str) -> String {
    text.lines()
        .map(|old| {
            if old.starts_with("_unbound:") {
                line
            } else {
                old
            }
        })
        .flat_map(|line| [line, "\n"])
        .collect()
}

/// Makes the name _unbound match the ids: Unbound looks it up if the
/// configuration sets "username".
fn rename_ids(uid: u32, gid: u32) -> io::Result<()> {
    for (path, line) in [
        (
            "/etc/passwd",
            format!("_unbound:x:{uid}:{gid}:Unbound:{ROOT}:/sbin/nologin"),
        ),
        ("/etc/group", format!("_unbound:x:{gid}:")),
    ] {
        fs::write(path, with_line(&fs::read_to_string(path)?, &line))?;
    }
    Ok(())
}

/// Makes the program exit when the container is stopped. Linux ignores these
/// signals for process 1 unless it handles them. Unbound has its own handlers
/// once it has started.
fn exit_when_stopped() -> io::Result<()> {
    for signal in [SIGTERM, SIGINT] {
        register_conditional_shutdown(signal, 128 + signal, Arc::new(AtomicBool::new(true)))?;
    }
    Ok(())
}

fn run() -> Result<(), Box<dyn Error>> {
    exit_when_stopped()?;

    let sbin = format!("{ROOT}/unbound.d/sbin");
    let mut anchor = Command::new(format!("{sbin}/unbound-anchor"));
    anchor.args(["-a", &format!("{ROOT}/iana.d/root.key")]);
    let mut unbound = Command::new(format!("{sbin}/unbound"));
    unbound.args(["-d", "-c", &format!("{ROOT}/unbound.conf")]);

    let process = fs::metadata("/proc/self")?;
    if process.uid() == 0 && env::var("DISABLE_SET_PERMS").as_deref() != Ok("true") {
        let uid = id_from_env("UNBOUND_UID")?;
        let gid = id_from_env("UNBOUND_GID")?;

        let root = fs::metadata(ROOT)?;
        if (root.uid(), root.gid()) != (uid, gid) {
            give(Path::new(ROOT), uid, gid);
            // Not possible on a read-only filesystem.
            let _ = rename_ids(uid, gid);
        }

        // As root, this also drops the supplementary groups.
        anchor.uid(uid).gid(gid);
        unbound.uid(uid).gid(gid);
    }

    let version = env::var("UNBOUND_VERSION").unwrap_or_default();
    println!("Unbound {version} on Chainguard");

    // Updates the DNSSEC root key. The result doesn't matter: unbound-anchor
    // exits with 1 after an update, and without network the present key is used.
    let _ = anchor.status();

    // Only returns if it fails.
    Err(format!("cannot start Unbound: {}", unbound.exec()).into())
}

fn main() -> ExitCode {
    if let Err(error) = run() {
        eprintln!("entrypoint: {error}");
    }
    ExitCode::FAILURE
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_are_numbers_and_default_to_1000() {
        assert_eq!(parse_id("UNBOUND_UID", ""), Ok(1000));
        assert_eq!(parse_id("UNBOUND_UID", "0"), Ok(0));
        assert_eq!(parse_id("UNBOUND_UID", "4294967294"), Ok(u32::MAX - 1));
    }

    #[test]
    fn other_ids_are_refused() {
        for value in [
            "root",
            "-1",
            "1000 ",
            "1000:1000",
            "4294967295",
            "4294967296",
        ] {
            let error = parse_id("UNBOUND_UID", value).unwrap_err();
            assert_eq!(
                error,
                format!("UNBOUND_UID must be a number, not '{value}'")
            );
        }
    }

    #[test]
    fn only_the_line_of_unbound_is_replaced() {
        let text = "root:x:0:\n_unbound:x:1000:\n_unbound2:x:1001:\n";
        assert_eq!(
            with_line(text, "_unbound:x:1234:"),
            "root:x:0:\n_unbound:x:1234:\n_unbound2:x:1001:\n"
        );
    }

    #[test]
    fn links_are_not_followed_when_the_owner_changes() {
        let folder = env::temp_dir().join(format!("unbound-start-{}", std::process::id()));
        fs::create_dir_all(&folder).unwrap();
        // A loop: following it would never end.
        std::os::unix::fs::symlink(&folder, folder.join("loop")).unwrap();
        let owner = fs::metadata(&folder).unwrap();
        give(&folder, owner.uid(), owner.gid());
        fs::remove_dir_all(&folder).unwrap();
    }
}
