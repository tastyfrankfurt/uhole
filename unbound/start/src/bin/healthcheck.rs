//! Succeeds if something listens on HEALTHCHECK_PORT and, with
//! EXTENDED_HEALTHCHECK=true, EXTENDED_HEALTHCHECK_DOMAIN resolves. With
//! ENABLE_STATS=true it also writes Unbound's statistics to log.d.

use std::env;
use std::error::Error;
use std::fs::{self, File};
use std::io::Read;
use std::net::{Ipv4Addr, UdpSocket};
use std::process::{Command, ExitCode, Stdio};
use std::thread;
use std::time::{Duration, Instant};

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

/// Puts the totals on one line, separated by commas.
fn one_line(stats: &str) -> String {
    let totals: Vec<&str> = stats
        .lines()
        .filter(|line| !line.contains("histogram") && !line.contains("thread"))
        .collect();
    totals.join(",") + "\n"
}

/// Runs a command and returns what it prints. Always waits for its end, and
/// ends it if it takes too long: Unbound is process 1 of the container, and
/// doesn't clean up processes that are left behind.
fn output_within(limit: Duration, command: &mut Command) -> Result<String, Box<dyn Error>> {
    let mut child = command
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    let mut stdout = child.stdout.take().ok_or("no output")?;
    let reader = thread::spawn(move || {
        let mut text = String::new();
        stdout.read_to_string(&mut text).map(|_| text)
    });

    let start = Instant::now();
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        if start.elapsed() > limit {
            child.kill()?;
            child.wait()?;
            return Err("it takes too long".into());
        }
        thread::sleep(Duration::from_millis(20));
    };
    if !status.success() {
        return Err(format!("it failed with {status}").into());
    }
    Ok(reader.join().map_err(|_| "cannot read the output")??)
}

fn write_stats() -> Result<(), Box<dyn Error>> {
    let stats = output_within(
        Duration::from_secs(5),
        Command::new(format!("{ROOT}/unbound.d/sbin/unbound-control")).args([
            "-c",
            &format!("{ROOT}/unbound.conf"),
            "stats_noreset",
        ]),
    )
    .map_err(|error| format!("unbound-control: {error}. Is remote-control enabled?"))?;
    fs::write(format!("{ROOT}/log.d/unbound-stats.log"), one_line(&stats))?;
    Ok(())
}

/// Looks for the port among the local ports in one of the kernel's tables.
fn lists(table: &str, port: u16) -> bool {
    let suffix = format!(":{port:04X}");
    table
        .lines()
        .filter_map(|line| line.split_whitespace().nth(1))
        .any(|local| local.ends_with(&suffix))
}

fn is_open(port: u16) -> bool {
    ["udp", "udp6", "tcp", "tcp6"].iter().any(|table| {
        fs::read_to_string(format!("/proc/net/{table}")).is_ok_and(|table| lists(&table, port))
    })
}

/// Builds a DNS query for the A record of a name.
fn build_query(id: [u8; 2], domain: &str) -> Result<Vec<u8>, String> {
    let name = domain.trim_end_matches('.');
    if name.len() > 253 {
        return Err("the name is too long".into());
    }
    let mut query = id.to_vec();
    // Recursion desired, one question
    query.extend([1, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for label in name.split('.') {
        match u8::try_from(label.len()) {
            Ok(length @ 1..=63) => query.push(length),
            _ => return Err("not a valid name".into()),
        }
        query.extend(label.as_bytes());
    }
    // End of the name, type A, class IN
    query.extend([0, 0, 1, 0, 1]);
    Ok(query)
}

/// Checks that an answer has no error and at least one record. None if it is
/// not an answer to the query with this id.
fn check_answer(id: [u8; 2], answer: &[u8]) -> Option<Result<(), String>> {
    let header: &[u8; 12] = answer.first_chunk()?;
    let [id0, id1, flags, code, _, _, count0, count1, ..] = *header;
    if [id0, id1] != id || flags & 0x80 == 0 {
        return None;
    }
    Some(match (code & 0x0f, u16::from_be_bytes([count0, count1])) {
        (0, 0) => Err("no address".into()),
        (0, _) => Ok(()),
        (code, _) => Err(format!("DNS error {code}")),
    })
}

fn resolve(domain: &str, port: u16) -> Result<(), Box<dyn Error>> {
    let mut id = [0; 2];
    File::open("/dev/urandom")?.read_exact(&mut id)?;
    let query = build_query(id, domain)?;

    let socket = UdpSocket::bind((Ipv4Addr::LOCALHOST, 0))?;
    socket.connect((Ipv4Addr::LOCALHOST, port))?;
    socket.set_read_timeout(Some(Duration::from_secs(5)))?;

    let mut buffer = [0; 4096];
    for _ in 0..3 {
        socket.send(&query)?;
        let length = socket.recv(&mut buffer).unwrap_or(0);
        if let Some(result) = check_answer(id, buffer.get(..length).unwrap_or_default()) {
            return Ok(result?);
        }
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

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            println!("{error}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: [u8; 2] = [0xab, 0xcd];

    /// The start of an answer with these flags and number of records.
    fn answer(flags: [u8; 2], records: u8) -> Vec<u8> {
        [&ID[..], &flags, &[0, 1, 0, records, 0, 0, 0, 0]].concat()
    }

    #[test]
    fn statistics_are_one_line_without_threads_and_histogram() {
        let stats = "thread0.num.queries=1\ntotal.num.queries=2\n\
                     histogram.000000.000000.to.000000.000001=0\ntime.up=3.5\n";
        assert_eq!(one_line(stats), "total.num.queries=2,time.up=3.5\n");
    }

    #[test]
    fn commands_end_in_time() {
        let second = Duration::from_secs(1);
        let output = output_within(second, Command::new("echo").arg("hello"));
        assert_eq!(output.unwrap(), "hello\n");
        assert!(output_within(second, &mut Command::new("false")).is_err());

        let start = Instant::now();
        let error = output_within(second, Command::new("sleep").arg("60")).unwrap_err();
        assert_eq!(error.to_string(), "it takes too long");
        assert!(start.elapsed() < Duration::from_secs(10));
    }

    #[test]
    fn only_local_ports_count() {
        // Port 5335 is 14D7. The second address is the other end.
        let header = "  sl  local_address rem_address   st\n";
        let local = format!("{header}   0: 00000000:14D7 00000000:0000 0A\n");
        let remote = format!("{header}   0: 0100007F:A001 0100007F:14D7 01\n");
        assert!(lists(&local, 5335));
        assert!(!lists(&local, 53));
        assert!(!lists(&remote, 5335));
        assert!(!lists("", 5335));
    }

    #[test]
    fn query_has_the_format_of_rfc_1035() {
        let expected = [
            &ID[..],
            &[1, 0, 0, 1, 0, 0, 0, 0, 0, 0],
            b"\x07example\x03net\x00",
            &[0, 1, 0, 1],
        ]
        .concat();
        assert_eq!(build_query(ID, "example.net").unwrap(), expected);
        assert_eq!(build_query(ID, "example.net.").unwrap(), expected);
    }

    #[test]
    fn invalid_names_are_refused() {
        let long_label = "a".repeat(64);
        let long_name = ["a"; 128].join(".");
        for name in ["", ".", "a..b", ".example.net", &long_label, &long_name] {
            assert!(build_query(ID, name).is_err(), "{name}");
        }
    }

    #[test]
    fn an_answer_needs_a_record_and_no_error() {
        assert_eq!(check_answer(ID, &answer([0x81, 0x80], 1)), Some(Ok(())));
        assert_eq!(
            check_answer(ID, &answer([0x81, 0x80], 0)),
            Some(Err("no address".into()))
        );
        assert_eq!(
            check_answer(ID, &answer([0x81, 0x82], 0)),
            Some(Err("DNS error 2".into()))
        );
    }

    #[test]
    fn other_packets_are_not_answers() {
        let good = answer([0x81, 0x80], 1);
        assert_eq!(check_answer([0, 0], &good), None);
        // The query itself
        assert_eq!(check_answer(ID, &answer([1, 0], 1)), None);
        for length in 0..good.len() {
            assert_eq!(check_answer(ID, &good[..length]), None);
        }
    }
}
