# Building on a box with no C toolchain (no root, no apt)

Findings from bootstrapping this project (2 Dec 2026):

1. Rust: `curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal` works unprivileged.
2. Laravel CLI: the official `curl -fsSL https://laravel.com/install.sh | sh` needs `xz`. Without it, download
   `laravel-cli-x86_64-unknown-linux-gnu.tar.xz` from https://github.com/laravel/cli-releases/releases and unpack it with Python's `tarfile`, then put `laravel` in `~/.laravel/bin`.
3. Node: `laravel new --rust` needs `npm`. Use the Node 22 LTS `.tar.gz` (Node 26 needs `libatomic`).
4. No `cc`/`ar`: `uv tool install ziglang`, then wrapper scripts `cc`, `c++`, `ar`, `ranlib` that call `python-zig cc|c++|ar|ranlib`.
   The `cc` wrapper must rewrite `--target=x86_64-unknown-linux-gnu` to `--target=x86_64-linux-gnu`. Export `CC=cc CXX=c++ AR=ar`.
   Result: `cargo build` of the scaffold succeeds (about 5 minutes cold).
5. Conclusion: build in CI (GitHub Actions / GitLab CI), not on the server. Ship the binary.
