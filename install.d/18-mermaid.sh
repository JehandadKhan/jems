# Step 18 — Mermaid tooling: mermaid-cli (`mmdc`) + mmdflux.
#
# Two complementary Mermaid renderers:
#   - @mermaid-js/mermaid-cli ('mmdc'): the official CLI. Takes a .mmd
#     definition and produces SVG/PNG/PDF. It bundles puppeteer + a headless
#     Chromium to do the actual rendering, so it's a heavy npm install but
#     works the same on Linux and macOS. Pinned to $MERMAID_CLI_VERSION via
#     npm so re-runs across machines land on the same release.
#   - mmdflux (kevinswiber/mmdflux): a Rust CLI that renders Mermaid to
#     terminal text, SVG, and structured JSON (MMDS) — no browser, no
#     network at run time, fast. Built from crates.io via `cargo install`,
#     pinned to $MMDFLUX_VERSION. Lands in the target user's
#     ~/.cargo/bin/mmdflux (cargo's default bin dir), so ~/.cargo/bin must be
#     on PATH — that's the chezmoi'd shell rc's job, same as ~/.local/bin.
#
# cargo isn't part of any other jems step, so this step bootstraps a
# user-local Rust toolchain via rustup (into ~/.rustup + ~/.cargo) when no
# cargo >= $MIN_CARGO_VERSION is found, then `cargo install`s mmdflux. The
# toolchain is pinned to $RUST_TOOLCHAIN so the build is reproducible and
# isn't at the mercy of whatever stable rustup resolves to on the day.

# Two things about mmdc that are not obvious and have both silently shipped
# a broken binary here before, so this step installs it and then *proves*
# it renders:
#   1. npm >= 11 (which node 24 ships) refuses to run a dependency's install
#      scripts unless the package is named in --allow-scripts. puppeteer's
#      postinstall is what fetches the headless Chromium mmdc renders with,
#      so without the flag `npm i -g` reports success and `mmdc` dies at
#      first use with "Could not find Chrome".
#   2. puppeteer's own downloader has been seen to leave a truncated
#      extraction -- the browser directory holds only the zip's first
#      entries (ABOUT, LICENSE) and not the executable -- after which every
#      run, including a reinstall, fails with "The browser folder ... exists
#      but the executable ... is missing". curl + unzip of the same official
#      Chrome-for-Testing artifact works, so that is the repair path below.
# Both failures look identical from the user's side: mmdc on PATH,
# diagram.nvim reporting a render error. Hence the smoke test.

# Render a trivial diagram as the target user; 0 = mmdc actually works.
mmdc_smoke_test() {
    local dir rc
    dir="$(run_as_user mktemp -d)" || return 1
    run_as_user sh -c 'printf "graph TD\n  A-->B\n" > "$1/t.mmd"' _ "$dir"
    run_as_user mmdc -i "$dir/t.mmd" -o "$dir/t.png" >/dev/null 2>&1
    rc=$?
    [ "$rc" -eq 0 ] && [ -s "$dir/t.png" ] || rc=1
    rm -rf "$dir"
    return "$rc"
}

# Re-extract puppeteer's pinned chrome-headless-shell from the official
# Chrome-for-Testing zip into the *target user's* puppeteer cache. Doing it
# under $USER_HOME also fixes the Linux split where `npm i -g` runs as root
# and downloads into /root/.cache/puppeteer, which mmdc-as-the-user never
# sees: puppeteer resolves its cache from the running user's home.
puppeteer_repair_browser() {
    local revisions ver zip_plat cache_plat url dest tmp
    revisions="$(npm prefix -g)/lib/node_modules/@mermaid-js/mermaid-cli/node_modules/puppeteer-core/lib/cjs/puppeteer/revisions.js"
    [ -f "$revisions" ] || { echo "    (no puppeteer-core under the mermaid-cli install; cannot repair)"; return 1; }
    ver="$(node -p "require('$revisions').PUPPETEER_REVISIONS['chrome-headless-shell']" 2>/dev/null)"
    [ -n "$ver" ] || { echo "    (could not read puppeteer's pinned chrome-headless-shell version)"; return 1; }

    # Chrome-for-Testing's platform slug and puppeteer's cache-dir prefix
    # spell the same platform differently.
    if [ "$OS" = "linux" ]; then
        zip_plat="linux64"; cache_plat="linux"
    elif [ "$(uname -m)" = "arm64" ]; then
        zip_plat="mac-arm64"; cache_plat="mac_arm"
    else
        zip_plat="mac-x64"; cache_plat="mac"
    fi

    url="https://storage.googleapis.com/chrome-for-testing-public/$ver/$zip_plat/chrome-headless-shell-$zip_plat.zip"
    dest="$USER_HOME/.cache/puppeteer/chrome-headless-shell/${cache_plat}-${ver}"
    echo "==> Repairing puppeteer's chrome-headless-shell $ver ($zip_plat)"
    tmp="$(mktemp -d)" || return 1
    if ! curl -fsSL -o "$tmp/chs.zip" "$url"; then
        echo "    WARNING: download failed: $url"
        rm -rf "$tmp"; return 1
    fi
    run_as_user rm -rf "$dest"
    run_as_user mkdir -p "$dest"
    run_as_user unzip -q -o "$tmp/chs.zip" -d "$dest"
    rm -rf "$tmp"
    [ -x "$dest/chrome-headless-shell-$zip_plat/chrome-headless-shell" ]
}

if [ "$INSTALL_MERMAID" = "1" ]; then
    # ---- mermaid-cli (mmdc) via npm, pinned ----
    # --allow-scripts=puppeteer is needed on npm >= 11 and is an unknown
    # (ignored) config on older npm, so it is passed unconditionally.
    echo "==> Installing/updating mermaid-cli via 'npm i -g @mermaid-js/mermaid-cli@$MERMAID_CLI_VERSION'"
    npm install -g --allow-scripts=puppeteer "@mermaid-js/mermaid-cli@$MERMAID_CLI_VERSION" >/dev/null || \
        echo "    WARNING: npm install reported a failure; checking whether mmdc works anyway"
    echo "    mmdc: $(mmdc --version 2>/dev/null || echo unknown)"

    # ---- prove mmdc renders, repair its browser once if it doesn't ----
    if mmdc_smoke_test; then
        echo "    mmdc smoke test: OK"
    else
        echo "    mmdc cannot render; attempting to repair its headless browser"
        if puppeteer_repair_browser && mmdc_smoke_test; then
            echo "    mmdc smoke test: OK (after repair)"
        else
            echo "    WARNING: mmdc still cannot render a diagram."
            echo "             nvim's diagram.nvim (mermaid blocks in markdown) will not work."
            echo "             Run 'mmdc -i some.mmd -o some.png' by hand to see the error."
        fi
    fi

    # ---- Rust toolchain (rustup) for the target user, if missing ----
    # cargo lives in the target user's ~/.cargo/bin. Resolve it explicitly
    # rather than trusting root's PATH — on Linux the install runs under sudo
    # and root almost certainly has no cargo even if the user does.
    CARGO_BIN="$USER_HOME/.cargo/bin/cargo"
    cargo_ok() {
        [ -x "$CARGO_BIN" ] || return 1
        version_ge "$(run_as_user "$CARGO_BIN" --version 2>/dev/null | awk '{print $2}')" \
                   "$MIN_CARGO_VERSION"
    }

    if cargo_ok; then
        echo "==> cargo already present: $(run_as_user "$CARGO_BIN" --version 2>/dev/null)"
    else
        echo "==> Installing Rust toolchain $RUST_TOOLCHAIN via rustup (user-local: ~/.rustup, ~/.cargo)"
        # rustup-init runs as the target user so ~/.rustup and ~/.cargo are
        # user-owned. --no-modify-path because the chezmoi'd shell rc owns
        # PATH; -y for non-interactive; pin the default toolchain.
        run_as_user env RUSTUP_HOME="$USER_HOME/.rustup" CARGO_HOME="$USER_HOME/.cargo" \
            bash -c 'curl -fsSL https://sh.rustup.rs | sh -s -- -y --no-modify-path \
                --default-toolchain "$1" --profile minimal' _ "$RUST_TOOLCHAIN"
        echo "    cargo: $(run_as_user "$CARGO_BIN" --version 2>/dev/null || echo unknown)"
    fi

    # ---- mmdflux via cargo, pinned ----
    if [ -x "$CARGO_BIN" ]; then
        # Skip the (slow) build if the pinned version is already installed.
        # `cargo install --list` prints "mmdflux v2.5.0:" for an installed crate.
        if run_as_user "$CARGO_BIN" install --list 2>/dev/null \
            | grep -q "^mmdflux v${MMDFLUX_VERSION}:"; then
            echo "==> mmdflux $MMDFLUX_VERSION already installed via cargo"
        else
            echo "==> Installing mmdflux $MMDFLUX_VERSION via 'cargo install mmdflux --locked'"
            run_as_user env RUSTUP_HOME="$USER_HOME/.rustup" CARGO_HOME="$USER_HOME/.cargo" \
                "$CARGO_BIN" install mmdflux --version "$MMDFLUX_VERSION" --locked
        fi
        echo "    mmdflux: $(run_as_user "$USER_HOME/.cargo/bin/mmdflux" --version 2>/dev/null || echo unknown)"
    else
        echo "==> cargo unavailable; skipping mmdflux install"
    fi
else
    echo "==> INSTALL_MERMAID=0; skipping mermaid-cli + mmdflux install"
fi
