---
title: Building Binaries
description: Bundle the script and build standalone binaries.
---

## Project layout

```text
src/            program modules
├── main.sh          entry point and orchestration
├── cloudflare.sh    Cloudflare API interaction
├── config.sh        YAML config parsing
├── ip.sh            IP detection (local interface + external services)
├── network.sh       HTTP client wrapper (curl, GNU Wget or PowerShell)
├── logger.sh        console + file logging, secret redaction
└── notifications.sh Telegram / Discord

tools/          build & QA tooling
tests/          bashunit unit tests
cloudflare-dns-updater.sh   dev launcher (runs from source)
```

## Monolith

All `src/` modules merged into one self-contained script:

```bash
./tools/bundle.sh
# → dist/cloudflare-dns-updater-monolith.sh
```

## Standalone binaries

`tools/build-all.sh` builds the Linux and macOS binaries: it downloads static builds of bash and jq for the target architecture, verifies each against a recorded SHA-256, bundles them with the monolith, and compiles `tools/launcher.c` as a self-extracting runner. There is no Windows target, since the program needs a real Bash and none can be bundled as a single file.

```bash
# --all builds the Linux targets (x86_64 + aarch64)
./tools/build-all.sh --all

# Other targets are built by naming them explicitly
./tools/build-all.sh macos aarch64
```

Requires GCC on Linux, plus `aarch64-linux-gnu-gcc` to build the aarch64 binary on an x86_64 host. On macOS it requires `cc` from the Xcode Command Line Tools. Linux launchers are linked statically, so they start on old systems and on Alpine. Artifacts land in `dist/`.

To check that a binary works, run it through the smoke test. It answers for Cloudflare itself, so it needs no account and changes nothing:

```bash
./tools/smoke-test.sh dist/cf-updater-linux-x86_64
```

A download that fails, arrives truncated, is not an executable, or does not match its recorded digest aborts the build. Bumping a bundled tool means updating both the pinned version and its SHA-256 in `expected_sha256()`.

## Cutting a release

Releases are driven by the `VERSION` file at the repository root:

1. Bump the version in **both** the `VERSION` file and the `VERSION` constant in `src/main.sh` (a unit test fails if they differ).
2. Merge to `main`.

The **Build & Release Binaries** workflow builds the four binaries (Linux and macOS, each for x86_64 and aarch64), runs each one on its own system with `tools/smoke-test.sh`, and runs the program from source on Windows, macOS and Linux. Only if all of that passes does it create the `vX.Y.Z` tag and publish the GitHub release with auto-generated notes. Pull requests that touch the program or the build tools do everything except the release, and so does running the workflow manually (`workflow_dispatch`).
