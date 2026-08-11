# indeks

CLI to push URLs and sitemaps to search engines for indexing. Rust, GPL-3.0-only.

`spec/initial-functionality.md` is the requirements document; `spec/initial-implementation-plan.md`
is the plan that was worked through, and records the reasoning behind the choices below.

## Status

Feature-complete against the initial spec. Both engines submit and report, and there are
no `todo!`s left.

**Nothing has ever run against the live Google or Bing APIs.** Every test is against a
local mock server, so the request shapes match a reading of the two protocols rather
than confirmed real-world responses. Treat the first live run as the real test.

## Stack

Rust 1.97.1, edition 2024, `rust-version = "1.88"`.

Library plus binary: `src/lib.rs` holds every module and `src/main.rs` is a thin
wrapper, so each stage is unit-testable and nothing important hides in `main`.

HTTP is **blocking** (`reqwest`, `rustls`) by design — IndexNow batches an entire run
into one request per host and Google's Indexing API allows 200 URLs per day, so there
is no concurrency worth having.

## Shape of a run

`main::run` is the whole flow, in order:

1. `cli` parses arguments. Values stay `String`s here on purpose, so that `validate` can
   report every bad one rather than clap aborting on the first.
2. `http::init_tracing` — before validation, so `--verbose` covers everything.
3. `validate::validate(args, kind)` — all input checks, collecting every failure into
   one `ValidationErrors`. Engine-specific credential rules run here too, via
   `engine::Kind::check_credential`, so a bad key fails **before** any network call.
4. `--dry-run` stops here: `sitemap::preview` parses local sitemaps, `report::dry_run`
   describes what would happen, and nothing is contacted.
5. `engine::Kind::build` produces a `Box<dyn Submitter>`.
6. `targets::collect` fetches and expands sitemaps, then dedupes across all sources.
7. `Submitter::submit` returns one `Outcome` per URL, and `report::report` prints them
   and decides the exit code.

## Conventions worth keeping

- **Every request goes through `http::send`.** That single choke point is what makes
  `--verbose` cover sitemap fetches as well as submissions.
- **Formatting logic is pure and separate from printing** (`report::lines`,
  `report::summary`, `indexnow::failure`, `google::failure`). Printing lives in thin
  wrappers. This is deliberate: `.gitignore` carries a `cargo mutants` entry, and pure
  functions are what mutation testing can actually kill.
- **Errors carry the exit code**, via `Error::exit_code`: `2` for anything about input
  (including sitemaps), `1` for a submission that failed, `0` otherwise.
- Input problems are reported all at once, each on its own `error:` line.

## Secrets

- `Authorization` is redacted from logs unconditionally, verbose or not.
- `http::send_with` takes a `Redaction` for exchanges whose *body* is a secret. Google's
  token exchange uses it at both ends: the signed assertion is as good as a token for an
  hour, and the answer is the token itself.
- reqwest's `connection_verbose` wire dump is deliberately **off**. It prints raw bytes
  and bypasses all of the above; a test in `tests/cli.rs` pins that secrets stay out of
  verbose output. Do not re-enable it.
- An IndexNow key is **not** redacted: the protocol requires it to be published at
  `https://<host>/<key>.txt`, and showing it is what makes a 403 diagnosable.

## Tests

`cargo test` runs 121 tests: unit tests beside the code, plus four integration suites.

- `tests/cli.rs` — the real binary, end to end.
- `tests/engine_google.rs`, `tests/engine_indexnow.rs`, `tests/sitemap.rs` — network
  paths against `httpmock`.

Nothing reaches the public internet. Tests either use `--dry-run`, fail during
validation, or point `INDEKS_GOOGLE_ENDPOINT` / `INDEKS_INDEXNOW_ENDPOINT` at a mock.

Tests sign with a **real RSA key**, so JWT signing is genuinely exercised rather than
mocked — but the key is never committed. `tests/common/mod.rs` generates one per test
binary, from `rsa` and `rand` as **dev**-dependencies, and writes a service-account file
around it.

Dev-dependencies rather than a build script, and generation rather than a fixture, are
both deliberate:

- A build script would make every consumer of the published crate compile `rsa` and
  generate a key they never use.
- A committed key trips secret scanners and cannot be removed from history.
- A `testkey/` path crate was tried and rejected: cargo strips a path-only
  dev-dependency when publishing, so `tests/` would ship but no longer compile.

Because the key lives in `tests/`, **no unit test can depend on one**. Anything needing
a real key belongs in `tests/engine_google.rs`. `[profile.dev.package.rsa]` sets
`opt-level = 3` so generation takes under a second rather than close to a minute.

## Commands

```
cargo build
cargo test
cargo clippy --all-targets
cargo fmt
cargo mutants
cargo run -- <google|bing> --url <url> --credentials <token|path.json>
```

## Releasing

Pushing a `v*` tag runs `.github/workflows/release.yml`, and nothing else does. Its four
jobs run in a chain, and the order is the point — everything reversible happens before
the one thing that is not:

`verify` (tag matches `Cargo.toml`, then fmt, clippy, tests) → `binaries` (five targets,
uploaded as artifacts) → `publish` (crates.io) → `release` (`gh release create` with the
archives and a `SHA256SUMS`).

Binaries build *before* `cargo publish` so a target that fails to compile stops the
release, rather than leaving a version on crates.io with no downloads beside it.

- Targets: linux gnu and macOS on both architectures, plus `x86_64-pc-windows-msvc`.
  Intel macOS is cross-compiled from the Apple silicon runner; GitHub has retired its
  Intel macOS runners. Linux is built on 22.04 images, so glibc 2.35 is the floor.
- Windows installs NASM first: aws-lc-rs assembles its own primitives, and
  `AWS_LC_SYS_NO_ASM` is not allowed in a release build.
- Symbols are stripped with `RUSTFLAGS` in the workflow rather than
  `[profile.release]`, so a build from source keeps its debug info.
- Only the `release` job holds `contents: write`.
- `workflow_dispatch` runs the same workflow as a rehearsal: checks and all five
  binaries, then it stops — `publish` and `release` are gated on the ref being a tag.
  That is how to find out whether a target still compiles without spending a version.

`install.sh` is the `curl … | sh` one-liner, in POSIX sh, and is attached to each release
as well as living on `main`. It maps `uname` output onto the workflow's target triples —
**the two have to stay in step** — resolves the latest tag from the `/releases/latest`
redirect rather than the rate-limited API, verifies against `SHA256SUMS`, and installs to
`~/.local/bin` so that nothing needs `sudo`. A missing `SHA256SUMS` or checksum tool warns
and continues; a *mismatch* aborts. It is excluded from the published crate, and it is not
covered by `cargo test` — it was exercised against a fixture release served over
`http.server`, which is how to test a change to it.

macOS builds emit one linker warning about compact unwind data in `aws_lc_*` symbols.
It comes from `aws-lc-rs` (the rustls crypto provider, also used by `jsonwebtoken` via
its `aws_lc_rs` feature), not from this crate, and is harmless.

## Notes for future edits

- Rewrite the sections above to match what is actually there, rather than appending.
- Sitemap index files, retries and backoff are all deliberately out of scope; see the
  plan's closing section before adding them.
