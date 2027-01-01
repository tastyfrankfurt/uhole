//! Starts Unbound. Run as root, it first gives Unbound's files to UNBOUND_UID
//! and UNBOUND_GID and drops to them.

use std::env;
use std::error::Error;
use std::fs;
use std::io;
use std::os::unix::fs::{lchown, MetadataExt};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{exit, Command};

const ROOT: &str = "/usr/local/unbound";

fn id_from_env(name: &str) -> Result<u32, String> {
    let value = env::var(name).unwrap_or_default();
    if value.is_empty() {
        return Ok(1000);
    }
    match value.parse() {
        // The highest number means "leave unchanged" to chown and setuid.
        Ok(id) if id != u32::MAX => Ok(id),
        _ => Err(format!("{name} must be a number, not '{value}'")),
    }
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

/// Replaces the _unbound line, so that the name matches the ids: Unbound looks
/// it up if the configuration sets "username".
fn rename_ids(path: &str, line: &str) -> io::Result<()> {
    let text: String = fs::read_to_string(path)?
        .lines()
        .map(|old| {
            if old.starts_with("_unbound:") {
                line
            } else {
                old
            }
        })
        .flat_map(|line| [line, "\n"])
        .collect();
    fs::write(path, text)
}

fn run() -> Result<(), Box<dyn Error>> {
    let sbin = format!("{ROOT}/unbound.d/sbin");
    let mut anchor = Command::new(format!("{sbin}/unbound-anchor"));
    anchor.args(["-a", &format!("{ROOT}/iana.d/root.key")]);
    let mut unbound = Command::new(format!("{sbin}/unbound"));
    unbound.args(["-d", "-c", &format!("{ROOT}/unbound.conf")]);

    let process = fs::metadata("/proc/self")?;
    let (mut uid, mut gid) = (process.uid(), process.gid());

    if uid == 0 && env::var("DISABLE_SET_PERMS").as_deref() != Ok("true") {
        uid = id_from_env("UNBOUND_UID")?;
        gid = id_from_env("UNBOUND_GID")?;

        let root = fs::metadata(ROOT)?;
        if (root.uid(), root.gid()) != (uid, gid) {
            give(Path::new(ROOT), uid, gid);
            // Not possible on a read-only filesystem.
            let _ = rename_ids(
                "/etc/passwd",
                &format!("_unbound:x:{uid}:{gid}:Unbound:{ROOT}:/sbin/nologin"),
            );
            let _ = rename_ids("/etc/group", &format!("_unbound:x:{gid}:"));
        }

        // As root, this also drops the supplementary groups.
        anchor.uid(uid).gid(gid);
        unbound.uid(uid).gid(gid);
    }

    let version = env::var("UNBOUND_VERSION").unwrap_or_default();
    println!("Unbound {version} on Chainguard, running as {uid}:{gid}");

    // Updates the DNSSEC root key. The result doesn't matter: unbound-anchor
    // exits with 1 after an update, and without network the present key is used.
    let _ = anchor.status();

    // Only returns if it fails.
    Err(format!("cannot start Unbound: {}", unbound.exec()).into())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("entrypoint: {error}");
        exit(1);
    }
}
