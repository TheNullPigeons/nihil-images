#!/bin/bash
# Outils red-team divers (exploit-db, etc.)

nihil::import lib/common
nihil::import lib/registry/git
nihil::import lib/registry/aur
nihil::import lib/registry/go
nihil::import lib/registry/pacman
nihil::import lib/registry/uv

# ---------------------------------------------------------------------------
# Individual install functions
# ---------------------------------------------------------------------------

function install_searchsploit() {
    local install_dir="/opt/tools/exploitdb"
    local repo_url="https://gitlab.com/exploit-database/exploitdb.git"

    install_git_tool_symlink "$install_dir" "$repo_url" "searchsploit" || return 1
    if [ -f "$install_dir/.searchsploit_rc" ]; then
        cp -n "$install_dir/.searchsploit_rc" ~/.searchsploit_rc
        sed -i 's/\(.*[pP]aper.*\)/#\1/' ~/.searchsploit_rc
        sed -i 's|opt/exploitdb|opt/tools/exploitdb|g' ~/.searchsploit_rc
    fi
}

function install_sploitus() {
    install_go_tool "github.com/Goultarde/sploitus-cli/cmd/sploitus@latest"
}

function install_ansible() {
    install_pacman_tool "ansible"
    add-history "ansible"
}


# ---------------------------------------------------------------------------
# Module entry point
# ---------------------------------------------------------------------------

function install_cyberchef() {
    local install_dir="/opt/tools/CyberChef"

    if [ -d "$install_dir" ]; then
        colorecho "  ✓ CyberChef already installed"
        return 0
    fi

    colorecho "  → Installing CyberChef (offline)"
    mkdir -p "$install_dir"
    local release_json="/tmp/cyberchef-release.json"
    local latest_url
    if ! download-retry "https://api.github.com/repos/gchq/CyberChef/releases/latest" "$release_json"; then
        colorecho "  ✗ Warning: Failed to fetch CyberChef release metadata"
        return 1
    fi
    latest_url=$(grep "browser_download_url.*CyberChef.*\.zip" "$release_json" | head -1 | cut -d'"' -f4)
    rm -f "$release_json"
    if [ -n "$latest_url" ]; then
        install_pacman_tool unzip || true
        download-retry "$latest_url" /tmp/cyberchef.zip && \
        unzip -o /tmp/cyberchef.zip -d "$install_dir" && \
        rm -f /tmp/cyberchef.zip
        colorecho "  ✓ CyberChef installed at $install_dir"
    else
        colorecho "  ✗ Warning: Failed to fetch CyberChef release URL"
        return 1
    fi
}

function _firefox_seed_foxyproxy() {
    local profile_dir="/root/.mozilla/firefox/nihil.Nihil"
    mkdir -p "$profile_dir" /root/.mozilla/firefox

    # Create profiles.ini so Firefox picks up the nihil profile on first launch
    cat > /root/.mozilla/firefox/profiles.ini <<- 'EOF'
	[Profile0]
	Name=Nihil
	IsRelative=1
	Path=nihil.Nihil
	Default=1

	[General]
	StartWithLastProfile=1
	Version=2
	EOF

    # Install marionette driver (needed only at build time)
    pip install --quiet --break-system-packages marionette-driver 2>/dev/null || true

    # Start Firefox headless; policies.json force-installs FoxyProxy from AMO
    # Recent Firefox ignores --remote-allow-system-access alone: chrome context needs the env var.
    MOZ_HEADLESS=1 MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1 firefox --headless --no-remote \
        --marionette --remote-allow-system-access \
        --profile "$profile_dir" &
    local ff_pid=$!

    # Run configuration script (waits for marionette + FoxyProxy internally)
    python3 /opt/nihil/build/assets/firefox/configure_foxyproxy.py \
        || colorecho "  ✗ Warning: FoxyProxy Burp entry was not seeded"

    # Wait for every policy extension to land in the profile (Wappalyzer is ~37 MB),
    # otherwise it is downloaded at first runtime launch and not pinned until a restart.
    local ext_ids all_present
    ext_ids=$(python3 -c 'import json;print(" ".join(json.load(open("/usr/lib/firefox/distribution/policies.json"))["policies"]["ExtensionSettings"]))')
    for _ in $(seq 180); do
        all_present=1
        for id in $ext_ids; do
            [[ -f "$profile_dir/extensions/$id.xpi" ]] || all_present=0
        done
        (( all_present )) && break
        sleep 1
    done
    (( all_present )) || colorecho "  ✗ Warning: some Firefox extensions were not installed at build time"
    # Let the last extension start so its toolbar placement is saved
    sleep 5
    # Vimium C rebinds page keys, so it ships installed but off.
    python3 /opt/nihil/build/assets/firefox/disable_addons.py "vimium-c@gdh1995.cn" \
        || colorecho "  ✗ Warning: Vimium C was not disabled"

    kill "$ff_pid" 2>/dev/null
    pkill -9 -P "$ff_pid" 2>/dev/null || true
    pkill -9 -f "firefox" 2>/dev/null || true
    wait "$ff_pid" 2>/dev/null || true

    colorecho "  ✓ Firefox profile seeded"
}

function install_firefox() {
    install_pacman_tool "firefox"
    python3 /opt/nihil/build/assets/firefox/generate_policy.py
    _firefox_seed_foxyproxy
    add-history "firefox"
    # Default browser for HTML and http(s) links (chromium misbehaves in a container).
    if command -v xdg-mime >/dev/null 2>&1; then
        xdg-mime default firefox.desktop \
            text/html application/xhtml+xml x-scheme-handler/http x-scheme-handler/https \
            >/dev/null 2>&1 || true
    fi
}
function install_chromium() {
    install_pacman_tool "chromium"
    # Keep the caller's first argument intact: Arch's Chromium launcher handles
    # --help itself only when it precedes browser flags.
    printf '#!/bin/bash\nexec /usr/sbin/chromium "$@" --no-sandbox\n' > /opt/tools/bin/chromium
    chmod +x /opt/tools/bin/chromium
    # Force-install extensions via policy (downloaded on first launch)
    mkdir -p /etc/chromium/policies/managed
    cat > /etc/chromium/policies/managed/extensions.json <<- 'EOF'
	{
	  "ExtensionInstallForcelist": [
	    "gcknhkkoolaabfmlnjonogaaifnjlfnp;https://clients2.google.com/service/update2/crx"
	  ]
	}
	EOF
    # Downloads land in the mounted workspace, kept on the host (users can still pick another folder).
    cat > /etc/chromium/policies/managed/downloads.json <<- 'EOF'
	{
	  "DefaultDownloadDirectory": "/workspace/Downloads"
	}
	EOF
}
function install_chrony() {
    install_pacman_tool "chrony"
}

function install_grc() {
    install_pacman_tool "grc"
    local grc_assets="/opt/nihil/build/assets/grc"
    cp "${grc_assets}/grc.conf" /etc/grc.conf
    cp "${grc_assets}"/conf.* /usr/share/grc/
    add-aliases "grc"
}

function install_sqlitebrowser() {
    install_pacman_tool "sqlitebrowser"
    install_pacman_tool "sqlite"
    add-history "sqlitebrowser"
}

function install_mongosh() {
    if ! command -v mongosh >/dev/null 2>&1; then
        (
            local arch asset archive url sha tmp
            case "$(uname -m)" in
                x86_64) arch=x64 ;;
                aarch64) arch=arm64 ;;
                *) echo "Unsupported architecture for mongosh: $(uname -m)" >&2; exit 1 ;;
            esac
            tmp=$(mktemp -d) || exit 1
            trap 'rm -rf -- "$tmp"' EXIT
            cd "$tmp" || exit 1
            download-retry "https://api.github.com/repos/mongodb-js/mongosh/releases/latest" release.json || exit 1
            asset=$(python3 - "$arch" <<-'PY'
			import json
			import re
			import sys

			with open("release.json") as stream:
			    release = json.load(stream)
			tag = release["tag_name"]
			filename = f"mongosh-{tag.removeprefix('v')}-linux-{sys.argv[1]}.tgz"
			url = f"https://github.com/mongodb-js/mongosh/releases/download/{tag}/{filename}"
			for asset in release["assets"]:
			    digest = asset.get("digest") or ""
			    if asset["browser_download_url"] == url and re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
			        print(filename, url, digest.removeprefix("sha256:"))
			        break
			else:
			    sys.exit(f"No verified mongosh release asset for {sys.argv[1]}")
			PY
            ) || exit 1
            read -r archive url sha <<< "$asset"
            archive=${archive%.tgz}
            download-retry "$url" "${archive}.tgz" &&
                printf '%s  %s\n' "$sha" "${archive}.tgz" | sha256sum -c - &&
                tar -xzf "${archive}.tgz" &&
                "./${archive}/bin/mongosh" --version &&
                install -m 755 "${archive}/bin/mongosh" /opt/tools/bin/mongosh
        ) || return 1
    fi
    install_pacman_tool "mongodb-tools" || colorecho "  ✗ Warning: mongodb-tools package not available"
    add-aliases "mongosh"
    add-history "mongosh"
}

function install_keepassxc() {
    install_pacman_tool "keepassxc"
}

function install_rsync() {
    install_pacman_tool "rsync"
}

function install_wes() {
    install_git_tool "wes" "https://github.com/bitsadmin/wesng.git" "wes.py"
}

function install_gitleaks() {
    # go install github.com/gitleaks/gitleaks/v8@latest fails: go.mod in v8.30.1+
    # still declares the old path github.com/zricethezav/gitleaks/v8 (org rename),
    # causing a module path mismatch. Use the prebuilt binary instead.
    if command -v gitleaks > /dev/null 2>&1; then
        colorecho "  ✓ gitleaks already installed"
        add-history "gitleaks"
        return 0
    fi

    colorecho "  → Installing gitleaks (prebuilt binary)"
    local arch
    arch=$(uname -m)
    [ "$arch" = "aarch64" ] && arch="arm64" || arch="x64"

    local release_json="/tmp/gitleaks-release.json"
    local url
    if ! download-retry "https://api.github.com/repos/gitleaks/gitleaks/releases/latest" "$release_json"; then
        colorecho "  ✗ Warning: Failed to fetch gitleaks release metadata"
        return 0
    fi
    url=$(python3 -c '
import json, sys
with open(sys.argv[1]) as stream:
    assets = json.load(stream)["assets"]
suffix = "_linux_" + sys.argv[2] + ".tar.gz"
print(next((asset["browser_download_url"] for asset in assets
            if asset["name"].endswith(suffix)), ""))
' "$release_json" "$arch")
    rm -f "$release_json"

    if [ -z "$url" ]; then
        colorecho "  ✗ Warning: Failed to resolve gitleaks download URL"
        return 0
    fi

    download-retry "$url" /tmp/gitleaks.tar.gz || {
        colorecho "  ✗ Warning: Failed to download gitleaks"
        return 0
    }
    tar -xf /tmp/gitleaks.tar.gz -C /tmp gitleaks
    rm -f /tmp/gitleaks.tar.gz
    mv /tmp/gitleaks /opt/tools/bin/gitleaks
    chmod +x /opt/tools/bin/gitleaks

    add-history "gitleaks"
    colorecho "  ✓ gitleaks installed"
}

function install_aws_cli() {
    if command -v aws >/dev/null 2>&1; then
        colorecho "  ✓ aws already installed"
        add-aliases "aws"
        add-history "aws"
        return 0
    fi

    # Package is aws-cli-v2 (extra repo); it ships the "aws" binary.
    install_pacman_tool "aws-cli-v2" || return 1

    add-aliases "aws"
    add-history "aws"
}

function install_pacu() {
    install_uv_tool "pacu" "pacu"
}

function install_rdate() {
    install_pacman_tools libbsd autoconf automake make gcc
    local tmpdir
    tmpdir=$(mktemp -d)
    git-clone-retry "https://github.com/resurrecting-open-source-projects/openrdate.git" "$tmpdir/rdate" 1 || {
        rm -rf "$tmpdir"
        colorecho "  ✗ Warning: Failed to clone openrdate"
        return 1
    }
    cd "$tmpdir/rdate"
    ./autogen.sh && ./configure && make && make install
    cd /
    rm -rf "$tmpdir"
}


# ---------------------------------------------------------------------------
# Module entry point
# ---------------------------------------------------------------------------

function install_mod_misc() {
    install_selected_tools "mod_misc"
}

function install_tvmux() {
    install_uv_tool_git "tvmux" "https://github.com/bitplane/tvmux.git"
}

function install_aliasr() {
    install_uv_tool_git "aliasr" "https://github.com/Mojo8898/aliasr"
}

# The Goultarde fork draws "command | pyclishot" and has --clipboard; the zsh
# hook in aliases.d/pyclishot gives it the typed line and keeps the colors.
function install_pyclishot() {
    install_uv_tool_git "pyclishot" "https://github.com/Goultarde/pyclishot"
}
