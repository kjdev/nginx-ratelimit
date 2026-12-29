# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

This module is a fork of
[weserv/rate-limit-nginx-module](https://github.com/weserv/rate-limit-nginx-module)
(BSD-3-Clause); see [`NOTICE`](NOTICE) for provenance and the full list of
changes from upstream.

## [Unreleased]

## [0.3.2] - 2026-12-29

### Dependencies

- Update the bundled `nxe-phase` submodule to 0.2.0

## [0.3.1] - 2026-09-04

### Fixed

- GitHub's auto-generated release archives (source tarball/zip) exclude
  submodules, so the `nxe-phase` submodule (used for shared PREACCESS
  phase ordering) was missing from the 0.3.0 release archives, breaking a
  build from that source. CI now also uploads a full source archive
  (submodules included) as a release asset.

## [0.3.0] - 2026-09-03

### Fixed

- The PREACCESS handler returned `NGX_OK` on allow (both the normal-allow
  path and the `ratelimit_on_error allow` fail-open path). `NGX_OK` from a
  PREACCESS handler tells `ngx_http_core_generic_phase()` to cut the whole
  phase short and jump to the next phase, not "this handler succeeded" —
  every other PREACCESS handler queued behind ratelimit (`limit_req`,
  `limit_conn`, `realip`, sibling auth modules) was silently skipped for
  every request ratelimit allowed. It now returns `NGX_DECLINED`.

### Changed

- The PREACCESS handler now registers through the shared `nxe-phase`
  submodule at an explicit priority (800) instead of via a raw array push.
  Previously, execution order among dynamically loaded PREACCESS modules
  was the reverse of `load_module` order, an implicit and easy-to-get-wrong
  dependency; a fixed priority lets `ratelimit_key` reliably reference
  variables resolved by a sibling authentication module regardless of load
  order.

## [0.2.1] - 2026-07-03

### Fixed

- A Redis reply that died mid-parse right after the status integer (e.g. a
  corrupted or MITM'd `*5\r\n:1\r\nX`) could still surface
  `X-RateLimit-Limit`/`X-RateLimit-Remaining`/`X-RateLimit-Reset`/`Retry-After`
  built from unparsed (zeroed) counters, because the header-emission gate
  checked `u->state->status` (set as soon as the status byte was read) before
  the later remap to `500` ran. The response was still correctly fail-closed
  (`500`); only the advertised counters were bogus. The gate now also
  requires that the 5-integer reply parsed to completion.
- The completion finalize for a Redis reply that arrived split across
  multiple reads passed `NGX_OK` instead of `NGX_DONE`, unlike the sibling
  single-read completion path. `NGX_OK` triggers nginx core side effects
  (marking the request done, tearing down the client's read/write timers)
  before the phase re-entry that emits the real verdict, so `$request_completion`
  could read `"OK"` before the response was actually sent and the client
  could briefly lose its timeout.
- Raw Redis reply bytes (AUTH/SELECT error, EVALSHA/EVAL error, invalid
  response) were written to the error log verbatim via `%V`; a compromised
  or MITM'd Redis peer could embed CR/LF to forge extra log lines or escape
  sequences aimed at a terminal log viewer. These three log sites now go
  through a sanitizer that strips non-printable bytes and caps the logged
  length.
- The stack `ngx_url_t` built from `ratelimit_pass` was left with its
  `default_port` field uninitialized; nginx < 1.11.6 compares it when
  matching an existing upstream, so an unlucky stack value could cause a
  spurious upstream mismatch. It is now `ngx_memzero`'d before use.
- `ngx_http_ratelimit_send_eval()`, the write side of the `-NOSCRIPT`
  EVAL resend, never armed a send timer on a partial write, so
  `ratelimit_send_timeout` did not bound the resend. It now arms/clears
  `c->write`'s timer like the original send, and the write handler checks
  `c->write->timedout` to fail closed with `504` like the read path does.
- `requests + burst` is returned verbatim as the "limit"/"capacity" reply
  field by every built-in algorithm, but Redis's embedded Lua (5.1)
  represents all numbers as IEEE-754 doubles, which lose integer precision
  beyond 2^53-1 (9007199254740991). A sum past that bound silently
  corrupted in Lua's `tonumber()` and in Redis's RESP integer conversion.
  Config load now rejects a `ratelimit_zone` (or a per-location `ratelimit
  ... burst=` override) whose effective `requests + burst` would exceed
  this limit.

## [0.2.0] - 2026-07-01

### Added

- A `custom` algorithm: `ratelimit_zone ... algo=custom script=<path>` loads a
  user-supplied Lua script. It receives the same `KEYS[1]` / `ARGV[1..4]`
  (`requests`, `period`, `burst`, `quantity`) contract as the built-ins and must
  return the same 5-integer reply; a script that breaks the contract fails
  closed. The body is loaded at config time (rejecting a missing, empty, or
  oversized file), and `EVALSHA` with `NOSCRIPT` → `EVAL` fallback works as for
  the built-in algorithms. See [`docs/CUSTOM_SCRIPT.md`](docs/CUSTOM_SCRIPT.md).
- `ratelimit_on_error deny | allow` selects the behaviour when Redis is
  unreachable. The default `deny` keeps the safe fail-closed behaviour;
  `allow` fails open and lets the request through (logging a `warn` line).
  Only transport failures (`502`/`503`/`504`) honour `allow`; an internal or
  contract error (`500`) always fails closed.

### Changed

- The `X-RateLimit-*` headers are no longer emitted on an error response (they
  previously carried a misleading `0` since no counter was read); they are now
  emitted only on a `429` or an allowed request with `ratelimit_headers on`.

### Fixed

- Treat a Redis reply truncated before the verdict was fully parsed (the
  connection closing mid-RESP) as a transport failure (`502`) instead of
  silently allowing the request. This closes a fail-open hole where a
  half-read reply bypassed limiting, and lets `ratelimit_on_error` govern the
  outcome.

## [0.1.0] - 2026-06-24

The entries below describe the work done since the fork.

### Added

- Redis-backed distributed rate limiting enforced in the `PREACCESS` phase,
  with the counter living in Redis so the limit is shared across every NGINX
  instance pointed at the same server.
- `limit_req`-style named zones: `ratelimit_zone` defines a rate
  (`key=`, `rate=`/`requests=`+`period=`, `burst=`, `algo=`) and `ratelimit`
  applies it to a context. No shared memory is allocated.
- Four algorithms selectable via `algo=`: fixed window, token bucket, GCRA, and
  sliding window. All share a fixed 5-integer Lua return contract
  `{status, limit, remaining, retry_after, reset}`.
- A `quantity=0` peek mode (`ratelimit_quantity`) that reports current state
  without consuming.
- Atomic counters via Lua `EVALSHA`, with transparent `-NOSCRIPT` fallback that
  resends once as `EVAL` on the same connection and keeps using `EVALSHA`
  afterwards. Works against stock/managed Redis with no server-side module.
- Native `ngx_http_upstream` Redis transport (fully asynchronous, connection
  keepalive), with RESP encoded and decoded in-module — no `hiredis`
  dependency.
- Managed-Redis credentials: `ratelimit_password` (`AUTH`) and
  `ratelimit_database` (`SELECT`).
- Directives `ratelimit_pass`, `ratelimit_prefix`, `ratelimit_headers`
  (`X-RateLimit-*` on allowed responses), `ratelimit_status`,
  `ratelimit_log_level`, `ratelimit_buffer_size`, and
  `ratelimit_connect_timeout` / `_send_timeout` / `_read_timeout`.
- Documentation: `README.md`, `docs/INSTALL.md`, `docs/DIRECTIVES.md`,
  `docs/EXAMPLES.md`, and a `Dockerfile` for building against stock NGINX.
- Benchmark harness (`benchmark/`): a comparison against stock `limit_req` and
  the weserv fork, plus an upstream keepalive isolation test.
- Integration and unit tests covering window rollover, concurrency atomicity,
  the `NOSCRIPT` → `EVAL` fallback, AUTH/SELECT, per-algorithm peek/admit/limit
  behaviour, burst, empty-key decline, and the Redis-down path.

### Changed

- **Breaking:** redesigned the directives from the upstream `rate_limit*` shape
  into `limit_req`-style named zones (`ratelimit_zone` + `ratelimit`).
- Replaced the upstream `RATER.LIMIT` Redis-module command with a Lua `EVALSHA`
  command layer, removing the dependency on a loadable Redis module.
- Renamed the module identity and all internal symbols to a single-layer
  `ngx_http_ratelimit_*` prefix; directives use the `ratelimit_*` prefix.
- `AUTH` / `SELECT` are sent only on a freshly opened connection; a reused
  keepalive connection goes straight to `EVALSHA`.

### Fixed

- Fail closed (`503`) when Redis is unreachable or returns an error, so an
  outage cannot silently disable limiting.
- Limit once per main request across internal redirects.
- Guard the RESP reply parser against integer-accumulation overflow and against
  a partial reply left over from the header read.
- Wipe the `AUTH` password via pool cleanup on early-error paths.
- Reject, at config load, an active zone with no `ratelimit_pass` target and a
  duplicate `ratelimit_pass` with a variable target.
- Align each algorithm's peek status with its consume threshold; report GCRA and
  sliding-window peek from current state without advancing it.
- Emit the hard-error response once, and log the zone name rather than the raw
  rate key on a rate-limit-exceeded event.
