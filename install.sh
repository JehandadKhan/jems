#!/usr/bin/env bash
# Prerequisite installer for the neovim + LazyVim + Jupyter notebook stack.
# Tested on Ubuntu 22.04 (jammy) x86_64 / WSL2 and macOS 14+ (Apple Silicon
# and Intel).
#
# Scope: this script installs *only* the system-level prerequisites that
# can't be expressed as dotfiles — packages, language toolchains, the nvim
# binary, the Python venv that molten-nvim needs, and a couple of
# environment-specific symlinks under ~/.local/bin. All actual config
# files (~/.config/nvim/**, ~/.tmux.conf, ~/.bashrc, etc.) are managed by
# chezmoi out-of-band and are NOT touched here.
#
# Structure: this file (the driver) handles OS detection, preflight, env-
# var toggles, common shell helpers, and the final summary. Each install
# step lives in its own script under ./install.d/ and is sourced (not
# exec'd) so it sees the driver's variables and helpers. The driver is the
# single source of truth for everything that's shared across steps; if you
# find yourself copy-pasting between subscripts, lift the helper here
# instead.
#
# Usage (Linux): sudo bash ~/install.sh
#                If you're already root (containers, bare VPSs, WSL distros
#                where root is the only user, or after 'su -'), just run
#                'bash ~/install.sh' — the script will detect the missing
#                $SUDO_USER and install for root. Override with
#                TARGET_USER=<user> to install into someone else's home
#                while running as root.
# Usage (macOS): bash ~/install.sh
#                MUST NOT be invoked under sudo — Homebrew refuses to run as
#                root, and the script has no system-wide writes on macOS.
# Re-run:        the same command. The script is designed to be safely
#                re-run on any machine to bring tools up to date. Python
#                deps in the nvim venv are upgraded; brew/apt installs are
#                gated by a per-tool MIN_* floor (see the MIN_* block
#                below) — a tool that's already at-or-above the floor is
#                left alone, anything below is reinstalled or upgraded.
#                This is what prevents the old version-trap where a stale
#                pre-existing binary made the step a no-op forever.
#
# Prerequisite (macOS): Homebrew must be installed first (https://brew.sh).
#   Xcode Command Line Tools are pulled in by brew on first install.
#
# Persistent system changes this script makes (read before running):
#
#   Linux (Ubuntu/Debian, requires sudo):
#     - apt packages: build deps, ripgrep, fd-find, gnupg helpers, imagemagick,
#         poppler-utils (pdftotext/pdfinfo/pdftoppm, for PDF-in-nvim),
#         python3-venv / python3-pip / python3-dev, tmux (if INSTALL_TMUX=1)
#     - NodeSource apt repo + key (installed via 'curl | bash' from
#         deb.nodesource.com — a remote script piped to root bash)
#     - Node.js 24 from NodeSource (only if no Node >=24 is present)
#     - Neovim (stable) built from source -> /usr/local/bin/nvim
#     - apt.llvm.org as a persistent apt source for clangd-18 (every future
#         'apt update' will hit it; the GPG key is NOT fingerprint-pinned —
#         trusts whatever the URL serves at install time)
#     - cli.github.com as a persistent apt source for `gh` (same caveat:
#         every future 'apt update' will hit it; key not fingerprint-pinned).
#         Skipped if INSTALL_GH=0.
#     - apt.releases.hashicorp.com as a persistent apt source for
#         `terraform` and `terraform-ls` (same caveat: every future
#         'apt update' will hit it; key not fingerprint-pinned). `tflint`
#         is installed from the pinned GitHub release zip (TFLINT_VERSION)
#         to /usr/local/bin (no apt repo). All three skipped if
#         INSTALL_TERRAFORM=0.
#     - chezmoi binary at /usr/local/bin/chezmoi via get.chezmoi.io
#         (no apt repo). Skipped if INSTALL_CHEZMOI=0.
#     - /etc/apparmor.d/chrome-headless-shell — a named AppArmor profile
#         granting `userns` to puppeteer's headless Chromium, written only
#         when the box restricts unprivileged user namespaces (Ubuntu
#         23.10+, kernel.apparmor_restrict_unprivileged_userns=1) AND mmdc
#         fails its render smoke test. Lets Chromium keep its own sandbox
#         instead of running --no-sandbox or clearing the sysctl machine-
#         wide. Affects all users on the box. Skipped if INSTALL_MERMAID=0.
#         Undo: rm /etc/apparmor.d/chrome-headless-shell and run
#         'apparmor_parser -R' on it.
#     - Symlink ~/.local/bin/fd -> /usr/bin/fdfind (apt names the binary fdfind)
#     - update-alternatives entries for /usr/bin/clangd (and optionally
#         /usr/bin/{vim,vi} when LINK_VIM=1) — affects all users on the box
#
#   macOS (Homebrew, runs as your user):
#     - brew formulae installed if missing: neovim, node, ripgrep, fd, ninja,
#         cmake, gettext, imagemagick, poppler (for PDF-in-nvim), llvm
#         (for clangd), chezmoi, gh,
#         tmux, starship, hashicorp/tap/terraform, hashicorp/tap/terraform-ls.
#         Existing versions are left alone (the script does not
#         'brew upgrade'). chezmoi/gh/tmux/starship and the terraform
#         trio are gated on their respective INSTALL_* flags. terraform
#         and terraform-ls require the hashicorp/tap brew tap (added
#         automatically by step 16).
#     - Symlink ~/.local/bin/clangd -> $(brew --prefix llvm)/bin/clangd
#         (brew does not link llvm by default to avoid clobbering Apple's
#         clang). Remove the symlink to undo.
#     - Symlinks ~/.local/bin/{vim,vi} -> nvim when LINK_VIM=1 (default).
#         User-local; remove to undo. Requires ~/.local/bin on PATH (your
#         chezmoi'd shell rc is expected to set that up).
#
#   Both:
#     - basedpyright via 'npm i -g basedpyright' (Linux:
#         /usr/bin/basedpyright; macOS: $(brew --prefix)/bin/basedpyright).
#         Drop-in successor to pyright with stricter defaults and faster
#         indexing on big repos (e.g. JAX). The chezmoi'd lspconfig.lua is
#         expected to disable pyright so the two don't fight if LazyVim's
#         lang.python extra is later enabled. On re-run, any previously-
#         installed pyright is removed via 'npm uninstall -g pyright'.
#     - Claude Code CLI, native build via Anthropic's claude.ai/install.sh,
#         run as the user: binary under ~/.local/share/claude/versions/,
#         launcher symlink ~/.local/bin/claude. User-owned, so the built-in
#         auto-updater needs no sudo. Any older npm-global
#         @anthropic-ai/claude-code is uninstalled. Skipped if
#         INSTALL_CLAUDE=0. Uninstall with
#         'rm -rf ~/.local/bin/claude ~/.local/share/claude'.
#     - chezmoi (dotfile manager). Linux: official get.chezmoi.io install
#         script writes the binary to /usr/local/bin/chezmoi (no apt repo).
#         macOS: 'brew install chezmoi'. Skipped if INSTALL_CHEZMOI=0.
#     - gh (GitHub CLI). Linux: cli.github.com is added as a persistent apt
#         source (every future 'apt update' will hit it) and gh is installed
#         from there. macOS: 'brew install gh'. Skipped if INSTALL_GH=0.
#     - Bitwarden CLI ('bw'). Linux: 'npm i -g @bitwarden/cli'. macOS:
#         'brew install bitwarden-cli'. Pairs with chezmoi (chezmoi's
#         `bitwarden` template function shells out to it). Skipped if
#         INSTALL_BW=0.
#     - tmux (terminal multiplexer with bottom status line). Linux: apt
#         'tmux' if the apt candidate satisfies MIN_TMUX_VERSION; otherwise
#         built from source to /usr/local/bin/tmux (Ubuntu 22.04 jammy
#         ships 3.2a, but image.nvim's allow-passthrough needs >= 3.3).
#         Also installs clipboard helpers ('xclip' for X11, 'wl-clipboard'
#         for Wayland) so tmux copy-mode's 'y' lands in the system
#         clipboard. macOS: 'brew install tmux' (pbcopy is built in). The
#         chezmoi'd ~/.tmux.conf is expected to configure the status bar
#         and (per CLAUDE.md) set 'set -gq allow-passthrough on' for
#         image.nvim;
#         it also enables 'set -s set-clipboard on' so OSC 52 puts copies
#         on the system clipboard in modern terminals (kitty/wezterm/
#         ghostty/iTerm2) without needing the helpers at all. The helpers
#         are the fallback path for terminals that don't honor OSC 52
#         (xterm, some VTE-based emulators). Also git-clones TPM,
#         tmux-resurrect and tmux-continuum into ~/.tmux/plugins/ (both
#         OSes; undo: rm -rf ~/.tmux/plugins). Skipped if INSTALL_TMUX=0.
#     - starship (cross-shell prompt with git branch / user / context).
#         Linux: official sh.starship.rs installer drops a binary at
#         /usr/local/bin/starship. macOS: 'brew install starship'. The
#         chezmoi'd shell rc is expected to source it via
#         'eval "$(starship init bash)"' (or zsh). Skipped if
#         INSTALL_STARSHIP=0.
#     - JetBrainsMono Nerd Font (provides the glyphs starship/lualine/
#         tmux status icons use). macOS: 'brew install --cask
#         font-jetbrains-mono-nerd-font' (system-wide via brew cask).
#         Linux: downloads the official release zip from
#         github.com/ryanoasis/nerd-fonts into
#         ~/.local/share/fonts/JetBrainsMonoNerdFont/ and runs fc-cache
#         (user-local, no apt repo). On Linux the install also pulls in
#         'fontconfig' via apt so fc-cache is available. Idempotent: skips
#         the download if any JetBrainsMonoNerdFont*.ttf already exists
#         at the install path. Skipped if INSTALL_NERD_FONT=0. To actually
#         see the icons, set your terminal emulator's font to a
#         JetBrainsMono Nerd Font variant.
#     - terraform (HashiCorp's Terraform CLI) + terraform-ls (LSP) +
#         tflint (linter). Linux: terraform and terraform-ls from
#         apt.releases.hashicorp.com (persistent apt source); tflint from
#         the pinned GitHub release zip to /usr/local/bin.
#         macOS: 'brew install hashicorp/tap/terraform
#         hashicorp/tap/terraform-ls' (the tap is added automatically);
#         tflint from the same release zip to ~/.local/bin/tflint, since
#         homebrew-core no longer carries it. The chezmoi'd nvim config enables LazyVim's
#         lang.terraform extra and uses private_terraform.lua to disable
#         Mason for terraformls so this script's binaries are what nvim
#         picks up (mirrors the clangd pattern). Skipped if
#         INSTALL_TERRAFORM=0.
#     - carbonyl (Chromium-in-the-terminal browser). Linux only: the
#         release zip is extracted to ~/.local/share/carbonyl/ and
#         ~/.local/bin/carbonyl is symlinked there (same user-local
#         pattern as jupytext / bazel-compile-commands). ~150 MB
#         extracted. Skipped if INSTALL_CARBONYL=0. The chezmoi'd
#         bashrc aliases `carbonyl` to pin --user-data-dir so cookies
#         and logins persist across restarts. macOS no-op (no upstream
#         release; brew has no formula).
#     - Mermaid tooling (gated by INSTALL_MERMAID, default 1):
#         * mermaid-cli ('mmdc') via 'npm i -g @mermaid-js/mermaid-cli@<ver>'
#           (pinned). The official Mermaid->SVG/PNG/PDF renderer; bundles a
#           headless Chromium via puppeteer. Uninstall with
#           'npm uninstall -g @mermaid-js/mermaid-cli'. On Linux this may
#           also write an AppArmor profile — see the Linux list above.
#         * mmdflux (Mermaid->terminal text/SVG/JSON, no browser) built from
#           crates.io via 'cargo install mmdflux --version <ver> --locked',
#           landing in ~/.cargo/bin/mmdflux. ~/.cargo/bin must be on PATH
#           (chezmoi's shell rc, same as ~/.local/bin). If no cargo >=
#           the floor is present, a user-local Rust toolchain is installed
#           via rustup into ~/.rustup + ~/.cargo (pinned toolchain,
#           --profile minimal, --no-modify-path). Uninstall mmdflux with
#           'cargo uninstall mmdflux'; remove ~/.rustup + ~/.cargo to drop
#           the whole toolchain.
#     - fzf cloned to ~/.fzf and its install script run with
#         --no-update-rc (so no rc files are touched). Your chezmoi'd
#         bashrc/zshrc is expected to source ~/.fzf.bash / ~/.fzf.zsh.
#     - Python venv at ~/.local/share/nvim-venv with pynvim + jupyter deps,
#         built on a python >= MIN_PYTHON_VERSION (rebuilt from scratch on
#         re-run if the existing venv's interpreter is older or gone).
#         Your chezmoi'd nvim config should set
#         vim.g.python3_host_prog = "$HOME/.local/share/nvim-venv/bin/python"
#         so molten-nvim can find pynvim.
#     - Symlink ~/.local/bin/jupytext -> nvim-venv's jupytext CLI, so
#         jupytext.nvim can find it on PATH (remove the symlink to undo).
#     - ipykernel registered against the nvim venv so notebooks have a
#         default kernel out of the box.
#     - hedronvision/bazel-compile-commands-extractor cloned to
#         ~/.local/share/bazel-compile-commands-extractor (~50MB) plus a
#         helper at ~/.local/bin/bazel-compile-commands that wires it into
#         any Bazel workspace and produces compile_commands.json so clangd
#         gives accurate cross-references on Bazel-built C++ (XLA,
#         JAX/jaxlib, TF, etc.). Skipped if INSTALL_BAZEL_HELPER=0. Remove
#         the clone + helper symlink to undo; per-repo wiring can be
#         removed via 'bazel-compile-commands --clean'.
#
# Toggles (env vars; defaults shown — set to 0/1 as noted to flip):
#   LINK_VIM=0          Skip aliasing vim/vi to nvim. Default ON: vim and
#                         vi resolve to nvim. Linux: system-wide via
#                         update-alternatives (affects all users). macOS:
#                         user-local symlinks in ~/.local/bin.
#   SKIP_NVIM_BUILD=1   (Linux only) Skip rebuilding neovim from source
#                         even if the installed version is below the
#                         LazyVim minimum (see MIN_NVIM_VERSION). macOS
#                         always uses 'brew install/upgrade neovim'.
#                         Default OFF.
#   INSTALL_BAZEL_HELPER=0
#                       Skip cloning hedronvision/bazel-compile-commands-
#                         extractor (~50MB) and installing the
#                         ~/.local/bin/bazel-compile-commands helper.
#                         Set to 0 if you don't work in any Bazel C++ repos.
#                         Default ON.
#   INSTALL_CLAUDE=0    Skip installing the Claude Code CLI (native,
#                         user-local build under ~/.local). Default ON.
#   INSTALL_CHEZMOI=0   Skip installing chezmoi. Default ON. Linux: writes
#                         /usr/local/bin/chezmoi via get.chezmoi.io.
#                         macOS: 'brew install chezmoi'.
#   INSTALL_GH=0        Skip installing the GitHub CLI (`gh`). Default ON.
#                         Linux: adds cli.github.com as a persistent apt
#                         source. macOS: 'brew install gh'.
#   INSTALL_BW=0        Skip installing the Bitwarden CLI (`bw`). Default ON.
#                         Linux: 'npm i -g @bitwarden/cli'. macOS:
#                         'brew install bitwarden-cli'.
#   INSTALL_TMUX=0      Skip installing tmux. Default ON. Linux: apt 'tmux'.
#                         macOS: 'brew install tmux'. The chezmoi'd
#                         ~/.tmux.conf owns status-bar styling.
#   INSTALL_STARSHIP=0  Skip installing starship (shell prompt). Default ON.
#                         Linux: sh.starship.rs installer to /usr/local/bin.
#                         macOS: 'brew install starship'. The chezmoi'd
#                         shell rc must run 'eval "$(starship init <shell>)"'.
#   INSTALL_NERD_FONT=0 Skip installing JetBrainsMono Nerd Font. Default ON.
#                         Without a nerd font, the icons used by starship,
#                         lualine, and the tmux status bar render as tofu.
#                         Linux: ~/.local/share/fonts/. macOS: brew cask
#                         (system-wide). Override font choice with
#                         NERD_FONT_NAME (default: JetBrainsMono).
#   NERD_FONT_NAME=...  Which nerd font to install when INSTALL_NERD_FONT=1.
#                         Default: JetBrainsMono. Must match a release asset
#                         name at github.com/ryanoasis/nerd-fonts/releases
#                         (e.g. FiraCode, Hack, Meslo, Iosevka, CascadiaCode).
#                         On macOS the brew cask is
#                         'font-<lowercased>-nerd-font'.
#   INSTALL_CARBONYL=0  Skip installing carbonyl (Chromium-in-terminal browser).
#                         Default ON. Linux only — extracts the upstream
#                         release zip to ~/.local/share/carbonyl/ and
#                         symlinks ~/.local/bin/carbonyl. macOS is a no-op.
#   INSTALL_TERRAFORM=0 Skip installing terraform CLI + terraform-ls + tflint.
#                         Default ON. Linux: terraform and terraform-ls from
#                         apt.releases.hashicorp.com (adds it as a persistent
#                         apt source); tflint from the pinned GitHub
#                         release zip to /usr/local/bin. macOS:
#                         brew install hashicorp/tap/terraform +
#                         hashicorp/tap/terraform-ls; tflint from the same
#                         release zip to ~/.local/bin/tflint. The CLI is
#                         what `terraform init/plan/apply` uses; terraform-ls
#                         backs LazyVim's lang.terraform extra (enabled in
#                         the chezmoi'd lazyvim.json).
#   INSTALL_MERMAID=0   Skip installing Mermaid tooling (mermaid-cli 'mmdc'
#                         + mmdflux). Default ON. mmdc via npm (pinned);
#                         mmdflux via 'cargo install' (pinned), which also
#                         bootstraps a user-local rustup toolchain if cargo
#                         is missing. Both 'mmdc' (puppeteer/Chromium SVG
#                         renderer) and 'mmdflux' (terminal/JSON renderer)
#                         work on Linux and macOS. ~/.cargo/bin must be on
#                         PATH for mmdflux (chezmoi's shell rc).
#
# To uninstall the apt sources later (Linux; clangd-18 / gh / terraform /
# terraform-ls binaries remain):
#   sudo rm /etc/apt/sources.list.d/llvm-18.list /etc/apt/keyrings/llvm.gpg
#   sudo rm /etc/apt/sources.list.d/nodesource.list
#   sudo rm /etc/apt/sources.list.d/github-cli.list /etc/apt/keyrings/githubcli-archive-keyring.gpg
#   sudo rm /etc/apt/sources.list.d/hashicorp.list /etc/apt/keyrings/hashicorp.gpg

set -euo pipefail

# ---------- toggles ----------
LINK_VIM="${LINK_VIM:-1}"
SKIP_NVIM_BUILD="${SKIP_NVIM_BUILD:-0}"
INSTALL_BAZEL_HELPER="${INSTALL_BAZEL_HELPER:-1}"
INSTALL_CLAUDE="${INSTALL_CLAUDE:-1}"
INSTALL_CHEZMOI="${INSTALL_CHEZMOI:-1}"
INSTALL_GH="${INSTALL_GH:-1}"
INSTALL_BW="${INSTALL_BW:-1}"
INSTALL_TMUX="${INSTALL_TMUX:-1}"
INSTALL_STARSHIP="${INSTALL_STARSHIP:-1}"
INSTALL_NERD_FONT="${INSTALL_NERD_FONT:-1}"
NERD_FONT_NAME="${NERD_FONT_NAME:-JetBrainsMono}"
INSTALL_TERRAFORM="${INSTALL_TERRAFORM:-1}"
INSTALL_CARBONYL="${INSTALL_CARBONYL:-1}"
INSTALL_MERMAID="${INSTALL_MERMAID:-1}"

# LazyVim's minimum supported neovim. Below this, LazyVim aborts with a
# "Press any key to exit" prompt during startup, which makes plugin sync
# (headless or not) hang forever — so we treat anything older as needing
# an install/upgrade. Bump this when LazyVim bumps its requirement.
# See https://github.com/LazyVim/LazyVim/issues/6421 for the symptom.
MIN_NVIM_VERSION="0.11.2"

# Minimum tmux that supports `allow-passthrough`, which image.nvim's kitty
# backend requires when nvim runs inside tmux. Ubuntu 22.04 (jammy) ships
# 3.2a, so the tmux step builds from source on jammy and older. Bump if a
# downstream needs a newer feature.
MIN_TMUX_VERSION="3.3"

# Pinned tmux source tarball used when apt's candidate is too old. Built
# from the official github.com/tmux/tmux release.
TMUX_SOURCE_VERSION="3.5a"

# Pinned nerd-fonts release. Re-runs across machines land on the same
# version, and the installer doesn't randomly re-download when upstream
# publishes a new release.
NERD_FONT_TAG="v3.4.0"

# Pinned tflint release (step 16, both OSes). Upstream removed their
# curl|bash install_linux.sh and homebrew-core dropped the formula, so we
# fetch the release zip directly. Bump when you want a newer linter; asset
# names are tflint_{linux,darwin}_<arch>.zip.
TFLINT_VERSION="0.64.0"

# Mermaid tooling (step 18), all pinned so re-runs are reproducible:
#   - mermaid-cli (the 'mmdc' npm package) — bump when you want a newer
#     official renderer.
#   - mmdflux crate — built from crates.io via cargo; bump on a new release.
#   - Rust toolchain rustup installs when no usable cargo is present, plus
#     the floor an existing cargo must meet to be reused instead of
#     bootstrapping rustup.
MERMAID_CLI_VERSION="11.15.0"
MMDFLUX_VERSION="2.5.0"
RUST_TOOLCHAIN="1.95.0"
MIN_CARGO_VERSION="1.85.0"

# Minimum versions for tools whose "just present" gate used to let stale
# copies win. Below these floors the step force-reinstalls/upgrades rather
# than skipping. Bump these when chezmoi-side configs start relying on a
# newer feature, or when an upstream release fixes something we hit.
MIN_NODE_VERSION="24.0.0"
MIN_CLANGD_VERSION="18.0.0"
MIN_FZF_VERSION="0.48.0"
MIN_CHEZMOI_VERSION="2.50.0"
MIN_GH_VERSION="2.40.0"
MIN_BW_VERSION="2024.1.0"
MIN_STARSHIP_VERSION="1.18.0"

# Minimum Python for the nvim venv (step 15). molten-nvim's rplugin uses
# `match` statements (3.10+); on an older interpreter pynvim fails to
# import it with a SyntaxError, `:UpdateRemotePlugins` writes an empty
# python3 section into rplugin.vim, and `:MoltenInit` is never defined.
# macOS's Xcode CLT `python3` is 3.9, so a bare `python3` is not enough
# there — see find_python. A venv built below this floor is rebuilt.
MIN_PYTHON_VERSION="3.10"

# ---------- locate subscripts ----------
# resolve symlinks so install.d/ is found even when the script is invoked
# via a symlink (e.g. ~/bin/install.sh -> /path/to/jems/install.sh).
SCRIPT_PATH="${BASH_SOURCE[0]}"
while [ -L "$SCRIPT_PATH" ]; do
    SCRIPT_DIR_TMP="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
    SCRIPT_PATH="$(readlink "$SCRIPT_PATH")"
    case "$SCRIPT_PATH" in
        /*) ;;
        *) SCRIPT_PATH="$SCRIPT_DIR_TMP/$SCRIPT_PATH" ;;
    esac
done
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
STEPS_DIR="$SCRIPT_DIR/install.d"
if [ ! -d "$STEPS_DIR" ]; then
    echo "error: install steps directory not found at $STEPS_DIR" >&2
    echo "       this script expects ./install.d/ next to it." >&2
    exit 1
fi

# ---------- OS detection ----------
case "$(uname -s)" in
    Linux)  OS=linux ;;
    Darwin) OS=macos ;;
    *) echo "Unsupported OS: $(uname -s) — this script targets Linux (apt) and macOS (brew)." >&2; exit 1 ;;
esac

# ---------- preflight ----------
if [ "$OS" = "linux" ]; then
    if [ "$EUID" -ne 0 ]; then
        echo "Run as root: sudo bash $0" >&2
        exit 1
    fi
    # Determine the user we're installing for. Priority:
    #   1. Explicit TARGET_USER env var (use this when there's no $SUDO_USER,
    #      e.g. after `su -` to root, or to install for someone else).
    #   2. $SUDO_USER (set when invoked via 'sudo bash ...' from a real user).
    #   3. Fall back to 'root' itself: containers, bare VPSs, and WSL distros
    #      where root IS the user. Files end up root-owned, which is correct
    #      in that scenario.
    TARGET_USER="${TARGET_USER:-${SUDO_USER:-root}}"
    if [ "$TARGET_USER" = "root" ]; then
        echo "==> No non-root user detected (\$SUDO_USER empty); installing for root."
        echo "    Set TARGET_USER=<user> if the install should land in another user's home."
    fi
    USER_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
    if [ -z "$USER_HOME" ]; then
        echo "Could not resolve home directory for '$TARGET_USER' via getent." >&2
        echo "Set TARGET_USER to a user that exists in /etc/passwd." >&2
        exit 1
    fi

    # Bind-mount guard for the `drun` container workflow. drun runs the
    # container with `-v /etc/passwd:/etc/passwd:ro -v /etc/group:/etc/group:ro`
    # so Bazel resolves the host user. The catch: useradd/groupadd (called by
    # apt postinst scripts to create system users/groups, e.g. polkitd) don't
    # edit those files in place — they write a temp file and rename() it over
    # the target. You cannot rename() over a bind-mounted file, so the call
    # fails with EBUSY ("Device or resource busy") and the whole apt step
    # aborts. We've already dropped the package that triggered this
    # (software-properties-common -> packagekit -> polkitd), but any future
    # group-creating dependency would hit the same wall, so detect the mount
    # up front and explain it rather than leave a cryptic dpkg error.
    for f in /etc/group /etc/passwd; do
        # /proc/self/mountinfo field 5 is the mount point (field 2 is the
        # parent ID); prefer mountpoint(1) when present, fall back to awk.
        if mountpoint -q "$f" 2>/dev/null \
           || awk -v t="$f" '$5==t{found=1} END{exit !found}' /proc/self/mountinfo 2>/dev/null; then
            echo "==> WARNING: $f is a bind mount (read-only drun container?)." >&2
            echo "    apt postinst scripts that create a *new* system user/group will fail" >&2
            echo "    with 'rename(): Device or resource busy' (EBUSY) — you can't rename()" >&2
            echo "    over a bind-mounted file. If apt aborts on a missing user/group, the" >&2
            echo "    fix is to ensure that group/user already exists on the HOST (so the" >&2
            echo "    postinst finds it and skips creation), or drop the offending package." >&2
        fi
    done
else
    # macOS: brew refuses to run as root and we have no system-wide writes,
    # so insist on running as the actual user.
    if [ "$EUID" -eq 0 ]; then
        echo "On macOS this script must NOT be run as root (Homebrew refuses sudo)." >&2
        echo "Re-run as: bash $0" >&2
        exit 1
    fi
    if ! command -v brew >/dev/null 2>&1; then
        echo "Homebrew is required on macOS but was not found on PATH." >&2
        echo "Install it first from https://brew.sh and re-run this script." >&2
        exit 1
    fi
    # Homebrew 7 made "ask mode" the default: every install/upgrade stops
    # for a [Y/n] confirmation. This script is meant to run unattended, so
    # opt out for every brew call it (and its subscripts) make.
    export HOMEBREW_NO_ASK=1
    TARGET_USER="$USER"
    USER_HOME="$HOME"
    BREW_PREFIX="$(brew --prefix)"
fi
echo "==> Installing for user: $TARGET_USER on $OS (home: $USER_HOME)"

# ---------- common helpers ----------
# Anything reused by more than one subscript lives here so the steps stay
# focused on what's specific to their tool. Add new helpers here rather
# than copy-pasting into install.d/.

# Run argv as the target user. On Linux we usually drop privileges via sudo,
# but skip that when target == 'root' (installing for root in a container /
# WSL distro): there's no privilege to drop, and minimal images often don't
# even have sudo on PATH. macOS is always a passthrough since we already run
# as the user there.
if [ "$OS" = "linux" ] && [ "$TARGET_USER" != "root" ]; then
    run_as_user() { sudo -u "$TARGET_USER" -H -- "$@"; }
else
    run_as_user() { "$@"; }
fi

# version_ge CUR MIN [SEGMENTS] — returns 0 if CUR >= MIN by numeric
# major.minor.patch compare (default 3 segments). Strips non-digit chars
# from each segment so "3.5a", "v0.11.2", "1.25.1-foo" all work. awk-based
# so we don't depend on GNU sort -V (BSD sort on macOS lacks it). This is
# the one place version compares live; tool-specific helpers below call it.
version_ge() {
    local cur="$1" min="$2" segments="${3:-3}"
    [ -n "$cur" ] && [ -n "$min" ] || return 1
    awk -v cur="$cur" -v min="$min" -v seg="$segments" 'BEGIN {
        gsub(/^v/, "", cur); gsub(/^v/, "", min)
        n = split(cur, c, "."); split(min, m, ".")
        for (i = 1; i <= seg; i++) {
            cv = c[i]; mv = m[i]
            gsub(/[^0-9]/, "", cv); gsub(/[^0-9]/, "", mv)
            cv += 0; mv += 0
            if (cv > mv) exit 0
            if (cv < mv) exit 1
        }
        exit 0
    }'
}

# tool_version_ok CMD MIN [VERSION_ARGS...] — returns 0 if CMD is on PATH
# and its --version output (first whitespace-separated token containing a
# digit on the first line) is >= MIN. Used by steps that previously gated
# only on `command -v <tool>` and so let stale binaries win.
#
# Examples:
#   tool_version_ok fzf "$MIN_FZF_VERSION"          # "0.72.0 (6fefe...)"
#   tool_version_ok chezmoi "$MIN_CHEZMOI_VERSION"  # "chezmoi version v2.70.3, ..."
#
# When the standard `<cmd> --version` extraction doesn't work (e.g. the
# tool doesn't ship --version, or its output puts the version somewhere
# weird), call version_ge directly with a pre-extracted string instead.
tool_version_ok() {
    local cmd="$1" min="$2"; shift 2
    command -v "$cmd" >/dev/null 2>&1 || return 1
    local out cur
    out="$("$cmd" "${@:---version}" 2>/dev/null | head -1)" || return 1
    # First token that contains a digit — handles "fzf 0.72.0", "gh version 2.92.0",
    # "chezmoi version v2.70.3, commit ...", "starship 1.25.1", "2026.4.2", etc.
    cur="$(printf '%s\n' "$out" | awk '{
        for (i = 1; i <= NF; i++) if ($i ~ /[0-9]/) { print $i; exit }
    }')"
    version_ge "$cur" "$min"
}

# Print the path of a python3 on PATH that satisfies MIN_PYTHON_VERSION,
# or return 1. Versioned names are tried first (newest first) because on
# macOS the bare `python3` is usually Xcode CLT's 3.9 while brew's
# python@3.x only reliably links `python3.x`.
find_python() {
    local cand
    for cand in python3.14 python3.13 python3.12 python3.11 python3.10 python3; do
        if tool_version_ok "$cand" "$MIN_PYTHON_VERSION"; then
            command -v "$cand"
            return 0
        fi
    done
    return 1
}

# brew_ensure FORMULA [MIN_VER] — install a brew formula if missing,
# `brew upgrade` it if the installed version is below MIN_VER, otherwise
# leave it alone. Replaces the old brew_install_if_missing helper, which
# skipped purely on presence and let stale brew formulae win when they
# were below a feature floor we depend on. Pass no MIN_VER for the
# legacy "install if missing, never upgrade" behavior.
brew_ensure() {
    local f="$1" min="${2:-}"
    if ! brew list --formula "$f" >/dev/null 2>&1; then
        echo "    installing $f"
        brew install "$f"
        return
    fi
    if [ -z "$min" ]; then
        echo "    $f already installed"
        return
    fi
    # `brew list --versions FORMULA` -> "neovim 0.11.2" (multiple if several
    # kegs are installed; pick the highest by taking the last field of the
    # last line — brew lists oldest-first).
    local cur
    cur="$(brew list --versions "$f" 2>/dev/null | tail -1 | awk '{print $NF}')"
    if version_ge "$cur" "$min"; then
        echo "    $f $cur already satisfies >= $min"
    else
        echo "    upgrading $f ($cur -> latest; need >= $min)"
        brew upgrade "$f"
    fi
}

# Back-compat shim so any out-of-tree caller keeps working; new code
# should use brew_ensure directly.
brew_install_if_missing() { brew_ensure "$1"; }

# Thin wrappers that the steps and the summary use. These exist so callers
# read naturally ("if nvim_version_ok") rather than threading the floor
# through every call site, and so a single MIN_* bump propagates without
# touching the step.
nvim_version_ok() {
    command -v nvim >/dev/null 2>&1 || return 1
    local cur
    cur="$(nvim --version 2>/dev/null | head -1 | awk '{print $2}')"
    version_ge "$cur" "$MIN_NVIM_VERSION"
}

# tmux's version line is "tmux 3.5a" / "tmux next-3.6"; accepts a string
# from the caller because the apt-candidate path checks `apt-cache policy`
# output, not a running tmux. Two-segment compare since tmux doesn't use
# patch numbers.
tmux_version_ok() {
    version_ge "$1" "$MIN_TMUX_VERSION" 2
}

# Map a CamelCase nerd-font name (e.g. JetBrainsMono) to a brew cask name
# (font-jetbrains-mono-nerd-font). Used by the nerd-font step and by the
# summary's status line so they agree on the cask name.
#
# There is no rule that derives the cask name from the release-asset name:
# homebrew keeps JetBrainsMono whole (font-jetbrains-mono-nerd-font) but
# splits DroidSansMono fully (font-droid-sans-mono-nerd-font). Inserting a
# dash at every camel-case boundary -- which this used to do -- produces
# font-jet-brains-mono-nerd-font, which does not exist, and the step then
# failed with "No available cask" on the default font. So ask brew for the
# list of nerd-font casks and match on letters+digits only, which is stable
# under whatever dashing homebrew chose.
nerd_font_cask() {
    local want cask
    want="font$(echo "$1" | tr '[:upper:]' '[:lower:]' | tr -cd '[:alnum:]')nerdfont"
    while read -r cask; do
        [ -n "$cask" ] || continue
        if [ "$(echo "$cask" | tr -cd '[:alnum:]')" = "$want" ]; then
            printf '%s' "$cask"
            return 0
        fi
    done < <(brew search --cask '/-nerd-font$/' 2>/dev/null)
    # brew unavailable or no match: fall back to the camel-split guess so the
    # caller still has a name to try and to print in its warning.
    printf 'font-%s-nerd-font' \
        "$(echo "$1" | sed -E 's/([a-z0-9])([A-Z])/\1-\2/g' | tr '[:upper:]' '[:lower:]')"
}

# Path constants reused across steps and the summary.
NVIM_VENV="$USER_HOME/.local/share/nvim-venv"
HEDRON_DIR="$USER_HOME/.local/share/bazel-compile-commands-extractor"
HELPER_BIN="$USER_HOME/.local/bin/bazel-compile-commands"

# ---------- run install steps ----------
# Each step is a separate file in install.d/, sourced (not exec'd) so it
# sees the helpers and toggles above. Ordering matters in a couple of
# places (node before basedpyright/bw; nvim before vim/vi symlinks)
# and is captured by the numeric prefix.
run_step() {
    local step="$STEPS_DIR/$1"
    if [ ! -f "$step" ]; then
        echo "error: install step not found: $step" >&2
        exit 1
    fi
    # shellcheck source=/dev/null
    source "$step"
}

run_step 01-system-prereqs.sh
run_step 02-node.sh
run_step 03-nvim.sh
run_step 04-fzf.sh
run_step 05-clangd.sh
run_step 06-bazel-helper.sh
run_step 07-basedpyright.sh
run_step 08-claude.sh
run_step 09-chezmoi.sh
run_step 10-gh.sh
run_step 11-bw.sh
run_step 12-tmux.sh
run_step 13-starship.sh
run_step 14-nerd-font.sh
run_step 15-nvim-venv.sh
run_step 16-terraform.sh
run_step 17-carbonyl.sh
run_step 18-mermaid.sh

# ---------- summary ----------
# Resolve the clangd we actually wired up — on macOS that's brew's keg-only
# llvm, which won't be on root's PATH if we'd looked it up there.
if [ "$OS" = "macos" ]; then
    CLANGD_VERSION="$("$USER_HOME/.local/bin/clangd" --version 2>/dev/null | head -1 || echo missing)"
else
    CLANGD_VERSION="$(clangd --version 2>/dev/null | head -1 || echo missing)"
fi

if [ "$INSTALL_BAZEL_HELPER" = "1" ] && [ -x "$HELPER_BIN" ]; then
    BAZEL_HELPER_STATUS="$HELPER_BIN"
else
    BAZEL_HELPER_STATUS="(skipped: INSTALL_BAZEL_HELPER=$INSTALL_BAZEL_HELPER)"
fi

if [ "$INSTALL_CLAUDE" = "1" ]; then
    CLAUDE_STATUS="$(run_as_user "$USER_HOME/.local/bin/claude" --version 2>/dev/null || echo missing)"
else
    CLAUDE_STATUS="(skipped: INSTALL_CLAUDE=0)"
fi

if [ "$INSTALL_CHEZMOI" = "1" ]; then
    CHEZMOI_STATUS="$(chezmoi --version 2>/dev/null | head -1 || echo missing)"
else
    CHEZMOI_STATUS="(skipped: INSTALL_CHEZMOI=0)"
fi

if [ "$INSTALL_GH" = "1" ]; then
    GH_STATUS="$(gh --version 2>/dev/null | head -1 || echo missing)"
else
    GH_STATUS="(skipped: INSTALL_GH=0)"
fi

if [ "$INSTALL_BW" = "1" ]; then
    # run_as_user: a bare `bw` as root would create ~/.config/Bitwarden CLI
    # root-owned and break the user's later `bw login` (see install.d/11-bw.sh).
    BW_STATUS="$(run_as_user bw --version 2>/dev/null || echo missing)"
else
    BW_STATUS="(skipped: INSTALL_BW=0)"
fi

if [ "$INSTALL_TMUX" = "1" ]; then
    TMUX_STATUS="$(tmux -V 2>/dev/null || echo missing)"
else
    TMUX_STATUS="(skipped: INSTALL_TMUX=0)"
fi

if [ "$INSTALL_STARSHIP" = "1" ]; then
    STARSHIP_STATUS="$(starship --version 2>/dev/null | head -1 || echo missing)"
else
    STARSHIP_STATUS="(skipped: INSTALL_STARSHIP=0)"
fi

if [ "$INSTALL_TERRAFORM" = "1" ]; then
    TERRAFORM_STATUS="$(terraform --version 2>/dev/null | head -1 || echo missing)"
    TERRAFORM_LS_STATUS="$(terraform-ls --version 2>/dev/null | head -1 || echo missing)"
    TFLINT_STATUS="$("$USER_HOME/.local/bin/tflint" --version 2>/dev/null | head -1 || tflint --version 2>/dev/null | head -1 || echo missing)"
else
    TERRAFORM_STATUS="(skipped: INSTALL_TERRAFORM=0)"
    TERRAFORM_LS_STATUS="(skipped: INSTALL_TERRAFORM=0)"
    TFLINT_STATUS="(skipped: INSTALL_TERRAFORM=0)"
fi

if [ "$INSTALL_CARBONYL" = "1" ] && [ "$OS" = "linux" ]; then
    CARBONYL_STATUS="$("$USER_HOME/.local/bin/carbonyl" --version 2>/dev/null || echo missing)"
elif [ "$OS" = "macos" ]; then
    CARBONYL_STATUS="(skipped on macOS)"
else
    CARBONYL_STATUS="(skipped: INSTALL_CARBONYL=0)"
fi

if [ "$INSTALL_MERMAID" = "1" ]; then
    MMDC_STATUS="$(mmdc --version 2>/dev/null || echo missing)"
    MMDFLUX_STATUS="$(run_as_user "$USER_HOME/.cargo/bin/mmdflux" --version 2>/dev/null || echo missing)"
else
    MMDC_STATUS="(skipped: INSTALL_MERMAID=0)"
    MMDFLUX_STATUS="(skipped: INSTALL_MERMAID=0)"
fi

if [ "$INSTALL_NERD_FONT" = "1" ]; then
    if [ "$OS" = "linux" ]; then
        FONT_DIR="$USER_HOME/.local/share/fonts/${NERD_FONT_NAME}NerdFont"
        if [ -d "$FONT_DIR" ] && ls "$FONT_DIR"/*.ttf >/dev/null 2>&1; then
            NERD_FONT_STATUS="${NERD_FONT_NAME} ($(ls "$FONT_DIR"/*.ttf | wc -l) ttf in $FONT_DIR)"
        else
            NERD_FONT_STATUS="missing (download likely failed; see log above)"
        fi
    else
        FONT_CASK="$(nerd_font_cask "$NERD_FONT_NAME")"
        if brew list --cask "$FONT_CASK" >/dev/null 2>&1; then
            NERD_FONT_STATUS="${NERD_FONT_NAME} (brew cask $FONT_CASK)"
        else
            NERD_FONT_STATUS="missing (brew cask $FONT_CASK not installed)"
        fi
    fi
else
    NERD_FONT_STATUS="(skipped: INSTALL_NERD_FONT=0)"
fi

echo
echo "==> Done."
printf "    %-13s %s\n" "os:"           "$OS"
printf "    %-13s %s\n" "nvim:"         "$(nvim --version | head -1)"
printf "    %-13s %s\n" "node:"         "$(node -v 2>/dev/null || echo missing)"
printf "    %-13s %s\n" "clangd:"       "$CLANGD_VERSION"
printf "    %-13s %s\n" "basedpyright:" "$(basedpyright --version 2>/dev/null || echo missing)"
printf "    %-13s %s\n" "fzf:"          "$("$USER_HOME/.fzf/bin/fzf" --version 2>/dev/null || echo missing)"
printf "    %-13s %s\n" "venv:"         "$NVIM_VENV ($("$NVIM_VENV/bin/python" --version 2>/dev/null || echo missing))"
printf "    %-13s %s\n" "bazel helper:" "$BAZEL_HELPER_STATUS"
printf "    %-13s %s\n" "claude:"       "$CLAUDE_STATUS"
printf "    %-13s %s\n" "chezmoi:"      "$CHEZMOI_STATUS"
printf "    %-13s %s\n" "gh:"           "$GH_STATUS"
printf "    %-13s %s\n" "bw:"           "$BW_STATUS"
printf "    %-13s %s\n" "tmux:"         "$TMUX_STATUS"
printf "    %-13s %s\n" "starship:"     "$STARSHIP_STATUS"
printf "    %-13s %s\n" "nerd font:"    "$NERD_FONT_STATUS"
printf "    %-13s %s\n" "terraform:"    "$TERRAFORM_STATUS"
printf "    %-13s %s\n" "terraform-ls:" "$TERRAFORM_LS_STATUS"
printf "    %-13s %s\n" "tflint:"       "$TFLINT_STATUS"
printf "    %-13s %s\n" "carbonyl:"     "$CARBONYL_STATUS"
printf "    %-13s %s\n" "mmdc:"         "$MMDC_STATUS"
printf "    %-13s %s\n" "mmdflux:"      "$MMDFLUX_STATUS"
echo
if [ "$OS" = "linux" ]; then
    echo "Persistent apt sources added (remove manually to undo):"
    echo "    /etc/apt/sources.list.d/llvm-18.list"
    echo "    /etc/apt/keyrings/llvm.gpg"
    echo "    /etc/apt/sources.list.d/nodesource.list"
    if [ "$INSTALL_GH" = "1" ]; then
        echo "    /etc/apt/sources.list.d/github-cli.list"
        echo "    /etc/apt/keyrings/githubcli-archive-keyring.gpg"
    fi
    if [ "$INSTALL_TERRAFORM" = "1" ]; then
        echo "    /etc/apt/sources.list.d/hashicorp.list"
        echo "    /etc/apt/keyrings/hashicorp.gpg"
    fi
    echo "User-local symlinks (delete to undo):"
    echo "    ~/.local/bin/fd          -> $(command -v fdfind || echo /usr/bin/fdfind)"
else
    echo "Brew formulae installed/used: neovim node ripgrep fd ninja cmake gettext imagemagick poppler python@3.13 llvm chezmoi gh bitwarden-cli tmux starship hashicorp/tap/terraform hashicorp/tap/terraform-ls"
    echo "User-local symlinks (delete to undo):"
    echo "    ~/.local/bin/clangd      -> $(brew --prefix llvm)/bin/clangd"
    echo "    ~/.local/bin/jupytext    -> $NVIM_VENV/bin/jupytext"
    if [ "$INSTALL_TERRAFORM" = "1" ]; then
        echo "    ~/.local/bin/tflint      (release binary, not a symlink)"
    fi
    if [ "$LINK_VIM" = "1" ]; then
        echo "    ~/.local/bin/{vim,vi}    -> $(command -v nvim)"
    fi
fi
if [ "$INSTALL_BAZEL_HELPER" = "1" ]; then
    echo "Bazel clangd helper (delete to undo):"
    echo "    ~/.local/share/bazel-compile-commands-extractor"
    echo "    ~/.local/bin/bazel-compile-commands"
fi
echo
echo "Next:"
echo "  1. Apply your chezmoi config so ~/.config/nvim, ~/.tmux.conf and"
echo "     shell rc files are in place. The nvim config is expected to set"
echo "     vim.g.python3_host_prog = \"\$HOME/.local/share/nvim-venv/bin/python\""
echo "     and to put ~/.local/bin on PATH (for clangd/jupytext/vim symlinks)."
echo "  2. Open a new shell so PATH and fzf hooks load."
echo "  3. Run 'nvim' once to let lazy.nvim bootstrap plugins. After that,"
echo "     'nvim path/to/notebook.ipynb' opens via jupytext as a hydrogen-"
echo "     style buffer; <leader>mi starts a kernel, <leader>ml evaluates."
if [ "${NVIM_VENV_REBUILT:-0}" = "1" ]; then
echo "     The nvim venv was rebuilt this run, so run ':UpdateRemotePlugins'"
echo "     inside nvim (then restart it) to re-register molten's commands."
fi
echo "  4. Image rendering needs a graphics-capable terminal (kitty,"
echo "     wezterm, ghostty; on macOS iTerm2 also works). In other"
echo "     terminals molten text output still works; plots just don't render."
if [ "$INSTALL_NERD_FONT" = "1" ]; then
    echo "  4a. Set your terminal emulator's font to '${NERD_FONT_NAME} Nerd Font'"
    echo "      (kitty: font_family in kitty.conf; ghostty/wezterm: their config files;"
    echo "      iTerm2/Terminal.app: Preferences > Profiles > Text). Otherwise"
    echo "      starship/lualine/tmux icons render as tofu."
fi
if [ "$INSTALL_BAZEL_HELPER" = "1" ]; then
    echo "  5. For C++ in a Bazel repo (XLA, jaxlib, TF), cd into the workspace and"
    echo "     run 'bazel-compile-commands' once — this generates compile_commands.json"
    echo "     so clangd gives accurate cross-references. First run on XLA can take"
    echo "     10-30 min; subsequent runs are minutes. Pass scoped targets like"
    echo "     '//xla/...' to limit extraction. 'bazel-compile-commands --clean'"
    echo "     reverts the per-repo wiring."
fi

# ---------- post-install: optional interactive bootstrap ----------
# Run last so the summary above is the user's takeaway if they Ctrl-C out
# of the prompts. Skipped silently when stdin isn't a TTY (curl|bash, CI).
run_step 99-bootstrap-prompts.sh
