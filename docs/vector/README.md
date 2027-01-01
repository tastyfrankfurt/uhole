# Pi-hole and Unbound logs in OpenObserve

This example runs Pi-hole, Unbound, [OpenObserve](https://openobserve.ai) and
[Vector](https://vector.dev) with Docker Compose. Vector runs as a sidecar: it
reads the query logs of Pi-hole and Unbound, splits each line into fields such
as `query`, `src_ip` and `action`, and sends them to OpenObserve, where you can
search them.

| File | Purpose |
| --- | --- |
| `compose.yaml` | The four containers and their network |
| `.env.example` | All settings, to copy to `.env` |
| `vector.yaml` | The log parsers |
| `unbound-logging.conf` | Turns on Unbound's query log |

You need a Linux host with Docker Compose 2.24 or newer and a wired network
card. macvlan doesn't work on most Wi-Fi cards or in Docker Desktop.

## Set up

1. Get the files:

   ```sh
   git clone https://github.com/tastyfrankfurt/uhole.git
   cd uhole/docs/vector
   ```

2. Copy the settings, then change them in `.env`. Set at least the passwords,
   the email address, the network and the four IP addresses. Git ignores `.env`.

   ```sh
   cp .env.example .env
   chmod 600 .env
   nano .env
   ```

3. Copy Unbound's configuration and turn on its line that includes `conf.d`.
   Without that line Unbound doesn't load `unbound-logging.conf` and writes no
   query log.

   ```sh
   sed 's|^#\(include-toplevel: .*/conf\.d/\)|\1|' ../../unbound/unbound.conf > unbound.conf
   grep include-toplevel unbound.conf
   ```

   The line with `conf.d` must have no `#` in front.

4. Create the folders that Unbound and Vector write to. If Docker creates them,
   they belong to root and the containers can't write there.

   ```sh
   set -a; . ./.env; set +a
   sudo install -d -o "$UNBOUND_UID" -g "$LOG_GID" -m 750 "$CONFIG_PATH/unbound/log.d"
   sudo install -d -o "$VECTOR_UID" -g "$LOG_GID" -m 750 "$CONFIG_PATH/vector"
   ```

   Pi-hole and OpenObserve set up their own folders.

5. Start it:

   ```sh
   docker compose up -d
   docker compose logs -f vector
   ```

   The first start takes a few minutes, because Pi-hole downloads its blocklists.

From another device on your network, open Pi-hole at `http://<PIHOLE_IP>/admin`
and OpenObserve at `http://<OPENOBSERVE_IP>:5080`. Sign in to OpenObserve with
`ADMIN_EMAIL` and `ADMIN_PASSWORD`. Under Logs, the streams are `pihole` and
`unbound`. They appear after the first query.

To use Pi-hole, set `PIHOLE_IP` as the DNS server in your router.

## The network

With macvlan, every container has its own address on your network, like a
separate device. This has two effects:

- `ports:` does nothing. Every port that a container listens on can be reached
  at its address.
- The Docker host can't reach the containers, and they can't reach the host.
  Test from another device, and don't use Pi-hole as the host's own DNS server.

## Fields

| Field | Pi-hole | Unbound |
| --- | --- | --- |
| `query` | Name asked for | Name asked for, without the dot at the end |
| `record_type` | Such as `A` or `AAAA` | The same |
| `src_ip` | Device that asked | Pi-hole's address |
| `action` | See below | |
| `log_type` | | `query`, `reply` or `error` |
| `answer` | Address or other answer | |
| `rcode`, `resolve_s`, `from_cache` | | Result, seconds taken, and whether it was cached |

`query`, `record_type`, `src_ip` and `answer` are the names that
[Sigma](https://sigmahq.io) rules use. The same values are also in `domain`,
`qtype`, `client` and `reply`.

Pi-hole's `action` is `query`, `forwarded`, `reply`, `cached`, `nxdomain`,
`blocked`, `cname_blocked`, `upstream_error`, `dnssec`, `dnssec_validation`,
`dnssec_bogus`, `local_config`, `local_hosts` or `pihole_hostname`. For `blocked`,
`block_type` gives the reason:

| `block_type` | Blocked by |
| --- | --- |
| `gravity` | A blocklist |
| `exact` | An exact entry on your deny list |
| `regex` | A regex entry on your deny list |
| `special` | A Pi-hole setting, such as the one for iCloud Private Relay |
| `upstream` | The upstream server |

A name can also be blocked because it is an alias of a blocked name. Pi-hole then
logs `blocked` for the name that was asked for and `cname_blocked` for the
blocked name behind it. If the name is asked for again soon after, there is only
the `blocked` event, with `cname` set to `true`.

This example finds all requests that a device had blocked:

```sql
SELECT query, block_type FROM "pihole" WHERE action = 'blocked' AND src_ip = '192.0.2.7'
```

## Files that keep growing

Pi-hole rotates its own log every night. These files grow until you remove them:

- **`unbound/log.d/unbound.log`:** let the host's `logrotate` do it. Put this in
  `/etc/logrotate.d/unbound-docker`, with the full path of your `CONFIG_PATH`:

  ```logrotate
  /path/to/data/unbound/log.d/unbound.log {
      daily
      rotate 5
      compress
      delaycompress
      missingok
      notifempty
      copytruncate
  }
  ```

  `copytruncate` is needed because Unbound keeps writing to the same file.
- **`vector/pihole_dropped_*.log` and `vector/unbound_dropped_*.log`:** one file
  a day with the lines that a parser doesn't know, and Unbound's DNSSEC failures.
  Routine lines, such as those written at startup, are left out.
  This deletes those older than a week:

  ```sh
  sudo find "$CONFIG_PATH/vector" -name '*_dropped_*.log' -mtime +7 -delete
  ```

OpenObserve also keeps its data for a while. Set the retention of each stream in
its settings.

## Tests

`test/run.sh` follows the steps above on a bridge network, and
[a workflow](../../.github/workflows/vector.yml) runs it on GitHub with the
published images. macvlan needs a real network, so it isn't part of the test.
`test/parsers.yaml` checks the parsers against sample lines.
