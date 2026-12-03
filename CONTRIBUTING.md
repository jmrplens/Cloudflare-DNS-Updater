# Contributing to Cloudflare DNS Updater

Thank you for your interest in contributing! This document provides technical details on how to develop, test, and build the project.

## 📂 Project Structure

*   `src/`: Source files for the script.
    *   `main.sh`: Entry point and logic coordinator.
    *   `cloudflare.sh`: API interaction logic.
    *   `ip.sh`: IP detection logic (local and external).
    *   `config.sh`: Configuration parsing.
    *   `logger.sh`: Logging utilities.
*   `tools/`: Build and validation scripts.
    *   `build-all.sh`: Main build orchestrator for the Linux and macOS binaries.
    *   `bundle.sh`: Combines `src/` files into a single script.
    *   `launcher.c`: C wrapper for creating standalone binaries.
    *   `smoke-test.sh`: Runs a binary (or the source launcher) for real and checks what it does.
*   `cloudflare-dns-updater.sh`: A dev-friendly wrapper to run the code from source without building.

## 🛠️ Development Environment

To fully work on this project, you will need the following tools:

### Core Dependencies
*   `bash` (4.0+)
*   `curl` (the program itself also runs with GNU Wget or PowerShell, but `tools/install-bashunit.sh` and `tools/build-all.sh` download with curl)
*   `jq`

### Dev Tools (for Building & Validating)
*   **ShellCheck**: For static analysis of Bash scripts.
*   **shfmt**: For code formatting.
*   **yamllint**: For validating `config.yaml` and GitHub workflows.
*   **actionlint**: For validating GitHub Actions workflows.
*   **A C compiler**: For compiling the C launcher (required for `build-all.sh`). On Linux, GCC, plus `aarch64-linux-gnu-gcc` to build the aarch64 binary on x86_64. On macOS, `cc` from the Xcode Command Line Tools.

## ✅ Validation

Before submitting a Pull Request, please ensure the code passes all checks. We use a unified validation script:

```bash
./tools/validate.sh
```

This script performs:
1.  **Static Analysis**: Runs `shellcheck` on all `.sh` files.
2.  **Syntax Check**: Runs `bash -n` to catch syntax errors.
3.  **Formatting**: Checks style compliance using `shfmt`.
4.  **Linting**: Checks YAML files and GitHub Actions workflows.

## 🏗️ Build System

This project uses a custom build system to generate "standalone" binaries for Linux and macOS that carry their own Bash and jq. There is no Windows binary: on Windows the program runs from source under Git Bash, MSYS2 or WSL.

### 1. Monolith Generation
The project is split into multiple files in `src/`. To distribute it as a single script, we "bundle" it:

```bash
./tools/bundle.sh
```
This creates `dist/cloudflare-dns-updater-monolith.sh`.

### 2. Standalone Binaries
To create the standalone binaries (like `cf-updater-linux-x86_64`), we use `tools/build-all.sh`.

**How it works:**
1.  Downloads static versions of `bash` and `jq` for the target architecture and checks each against a recorded SHA-256.
2.  Bundles them into a directory structure along with the script.
3.  Compiles `tools/launcher.c`. This C program acts as a self-extracting runner: it extracts the tools to a temp dir and executes the script.
4.  Appends a `.tar.gz` payload of the tools+script to the compiled C binary.

The HTTP client (curl, GNU Wget or PowerShell) and the usual command line tools (`tail`, `tar`, `sed`, `grep`) are taken from the host.

**To build both Linux targets (x86_64 and aarch64):**
```bash
./tools/build-all.sh --all
```

**To build for a specific platform:**
```bash
./tools/build-all.sh linux x86_64
./tools/build-all.sh macos aarch64
```

## 🧪 Testing

### Unit Tests

Unit tests are written with [bashunit](https://bashunit.com) and live in `tests/` (one file per `src/` module, fixtures under `tests/fixtures/`).

```bash
# One-time setup: installs a pinned bashunit release into lib/ (gitignored)
./tools/install-bashunit.sh

# Run the whole suite
./lib/bashunit --parallel tests/

# Run a single file or filter by test name
./lib/bashunit tests/config_test.sh
./lib/bashunit tests/ --filter "cache_lookup"
```

Tests are plain Bash functions named `test_*`. External commands and functions (e.g. `curl`, `http_request`) are replaced with `bashunit::mock`/`bashunit::spy` — tests never hit the network. `./tools/validate.sh` also runs the suite when bashunit is installed, and CI runs it on every push/PR via `.github/workflows/test.yml`.

The client paths of `src/network.sh` run against stub `curl`, `wget`, `wget2` and `pwsh` executables on a `PATH` that holds nothing else, so the tests see what each client gets on its command line, on its standard input and in wget's startup file; the tests that run the real PowerShell script are skipped where `pwsh` is not installed.

### Manual Testing

You can run the script directly from the source during development (it uses the `cloudflare-dns.yaml` next to the launcher):

```bash
./cloudflare-dns-updater.sh --debug
```

*   `--debug`: Enables verbose output (showing API calls).
*   `--force`: Forces an update even if IP hasn't changed (useful for testing API logic).

## 📖 Documentation Site

The user documentation (English and Spanish) lives in `docs/` as an [Astro Starlight](https://starlight.astro.build/) site, deployed to GitHub Pages on every push to `main` that touches `docs/`.

```bash
cd docs
pnpm install
pnpm dev     # local dev server with live reload
pnpm build   # production build (validates all content)
```

Content lives in `docs/src/content/docs/` (English at the root, Spanish under `es/`). When you change behavior, update both languages.
