//! Succeeds if something listens on HEALTHCHECK_PORT and, with
//! EXTENDED_HEALTHCHECK=true, EXTENDED_HEALTHCHECK_DOMAIN resolves. With
//! ENABLE_STATS=true it also writes Unbound's statistics to log.d.

use std::env;
use std::error::Error;
use std::fs::{self, File};
use std::io::Read;
use std::net::{Ipv4Addr, UdpSocket};
use std::process::{exit, Command};
use std::time::Duration;

const ROOT: &str = "/usr/local/unbound";

fn setting(name: &str, default: &str) -> String {
    env::var(name)
        .ok()
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| default.to_string())
}

fn enabled(name: &str) -> bool {
    setting(name, "false") == "true"
}

/// Writes the statistics as one line, separated by commas.
fn write_stats() -> Result<(), Box<dyn Error>> {
    let output = Command::new(format!("{ROOT}/unbound.d/sbin/unbound-control"))
        .args(["-c", &format!("{ROOT}/unbound.conf"), "stats_noreset"])
        .output()?;
    if !output.status.success() {
        return Err("unbound-control failed, is remote-control enabled?".into());
    }
    let text = String::from_utf8(output.stdout)?;
    let stats: Vec<&str> = text
        .lines()
        .filter(|line| !line.contains("histogram") && !line.contains("thread"))
        .collect();
    fs::write(
        format!("{ROOT}/log.d/unbound-stats.log"),
        stats.join(",") + "\n",
    )?;
    Ok(())
}

/// Looks for the port among the local ports in the kernel's socket tables.
fn is_open(port: u16) -> bool {
    let suffix = format!(":{port:04X}");
    ["udp", "udp6", "tcp", "tcp6"].iter().any(|table| {
        fs::read_to_string(format!("/proc/net/{table}"))
            .unwrap_or_default()
            .lines()
            .filter_map(|line| line.split_whitespace().nth(1))
            .any(|local| local.ends_with(&suffix))
    })
}

/// Asks for the A record of a name, and expects at least one answer.
fn resolve(domain: &str, port: u16) -> Result<(), Box<dyn Error>> {
    let mut query = vec![0; 2];
    File::open("/dev/urandom")?.read_exact(&mut query)?;
    // Recursion desired, one question
    query.extend([1, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for label in domain.trim_end_matches('.').split('.') {
        if label.is_empty() || label.len() > 63 {
            return Err("not a valid name".into());
        }
        query.push(label.len() as u8);
        query.extend(label.as_bytes());
    }
    // End of the name, type A, class IN
    query.extend([0, 0, 1, 0, 1]);

    let socket = UdpSocket::bind((Ipv4Addr::LOCALHOST, 0))?;
    socket.connect((Ipv4Addr::LOCALHOST, port))?;
    socket.set_read_timeout(Some(Duration::from_secs(5)))?;

    let mut answer = [0; 4096];
    for _ in 0..3 {
        socket.send(&query)?;
        let Ok(length) = socket.recv(&mut answer) else {
            continue;
        };
        if length < 12 || answer[..2] != query[..2] {
            continue;
        }
        return match (answer[3] & 0x0f, u16::from_be_bytes([answer[6], answer[7]])) {
            (0, 0) => Err("no address".into()),
            (0, _) => Ok(()),
            (code, _) => Err(format!("DNS error {code}").into()),
        };
    }
    Err("no answer".into())
}

fn run() -> Result<(), Box<dyn Error>> {
    if enabled("ENABLE_STATS") {
        // Statistics are an extra: Unbound is healthy without them.
        if let Err(error) = write_stats() {
            println!("No statistics: {error}");
        }
    }

    let port = setting("HEALTHCHECK_PORT", "5335");
    let port: u16 = port
        .parse()
        .map_err(|_| format!("HEALTHCHECK_PORT must be a port number, not '{port}'"))?;
    if !is_open(port) {
        return Err(format!("Port {port} is not open").into());
    }
    println!("Port {port} is open");

    if enabled("EXTENDED_HEALTHCHECK") {
        let domain = setting("EXTENDED_HEALTHCHECK_DOMAIN", "nlnetlabs.nl");
        resolve(&domain, port).map_err(|error| format!("{domain} does not resolve: {error}"))?;
        println!("{domain} resolves");
    }
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        println!("{error}");
        exit(1);
    }
}
