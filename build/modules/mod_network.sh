#!/bin/bash
# Red-team tools for Network
# Each tool has its own install_$TOOL function for easier maintenance.

nihil::import lib/common
nihil::import lib/registry/uv
nihil::import lib/registry/cargo
nihil::import lib/registry/pacman
nihil::import lib/registry/aur
nihil::import lib/registry/curl
nihil::import lib/registry/go
nihil::import lib/registry/git

# ---------------------------------------------------------------------------
# Individual install functions
# ---------------------------------------------------------------------------

function install_nmap() {
    install_pacman_tool "nmap"
}

function install_naabu() {
    install_go_tool "github.com/projectdiscovery/naabu/v2/cmd/naabu@latest"
}

function install_netcat() {
    install_pacman_tool "openbsd-netcat"
    add-history "netcat"
}

function install_socat() {
    install_pacman_tool "socat"
}

function install_redis_cli() {
    install_pacman_tool "valkey"
}

function install_wireshark_cli() {
    install_pacman_tool "wireshark-cli"
}

function install_wireshark() {
    install_pacman_tool "wireshark-qt"
}

function install_bettercap() {
    install_pacman_tool "bettercap"
}

function install_fping() {
    install_pacman_tool "fping"
}

function install_bettercap_ui() {
    # The UI is static files only; the http-ui caplet from bettercap-caplets serves them.
    install_pacman_tool "bettercap-caplets" || return 1
    install_aur_tool "bettercap-ui"
}

function install_udpx() {
    install_go_tool "github.com/nullt3r/udpx/cmd/udpx@latest"
}

function install_zone_dnsenum() {
    install_uv_tool_git "zone-dnsenum" "https://github.com/Goultarde/Zone-DNSenum"
}

function install_dnsrecon() {
    # DNSRecon still uses urllib APIs removed in Python 3.14.
    install_uv_tool_git "dnsrecon" "https://github.com/darkoperator/dnsrecon.git"
    local dnsrecon_enum_sources="$(uv tool dir)/dnsrecon/lib/python"*/site-packages/dnsrecon/lib/*enum.py
    if grep -q 'urllib.request.FancyURLopener' $dnsrecon_enum_sources 2>/dev/null; then
        sed -i \
            -e 's/url_opener = urllib.request.FancyURLopener/url_opener = object/' \
            -e 's/    urllib\._urlopener = AppURLopener()/    opener = urllib.request.build_opener()\n    opener.addheaders = [("User-Agent", AppURLopener.version)]\n    urllib.request.install_opener(opener)/' \
            $dnsrecon_enum_sources
    fi
}

function install_dnsenum() {
    # dnsenum is not available in the official repositories used by CI and
    # its AUR package depends on BlackArch-only Perl modules. Install the
    # upstream script and resolve its Perl dependencies through CPAN.
    install_pacman_tools "perl-net-dns" "perl-net-ip" "perl-xml-writer" \
        "perl-module-build" "perl-canary-stability" "perl-common-sense" "perl-anyevent" \
        "cpanminus"
    local perl5lib="/usr/local/lib/perl5"
    if ! retry-command 3 "CPAN dependencies for dnsenum" \
        env PERL_MM_USE_DEFAULT=1 PERL_CANARY_STABILITY_NOPROMPT=1 \
            PERL_MM_OPT="INSTALL_BASE=/usr/local" \
            PERL_MB_OPT="--install_base /usr/local" \
            /usr/bin/vendor_perl/cpanm --notest --local-lib=/usr/local Net::Netmask String::Random; then
        # CPAN can return a failure after completing the installation (for
        # example when a test-only dependency cannot be resolved). Continue
        # only when dnsenum's runtime modules are actually available.
        if ! PERL5LIB="$perl5lib" perl -MNet::Netmask -MString::Random -e1 >/dev/null 2>&1; then
            colorecho "  ✗ Warning: Failed to install dnsenum Perl dependencies"
            return 1
        fi
    fi
    install_git_tool "dnsenum" \
        "https://github.com/fwaeytens/dnsenum.git" \
        "dnsenum.pl" \
        "chmod +x dnsenum.pl" || return 1
    # CPAN's INSTALL_BASE is outside Perl's default @INC; preserve it in the
    # command wrapper so dnsenum works from every shell.
    printf '%s\n' '#!/bin/sh' \
        'export PERL5LIB="/usr/local/lib/perl5:${PERL5LIB:-}"' \
        'exec /usr/local/share/dnsenum/dnsenum.pl "$@"' \
        > "${GIT_BIN_DIR}/dnsenum"
    chmod +x "${GIT_BIN_DIR}/dnsenum"
}

function install_ligolo_ng() {
    local arch goarch tag version url
    arch="$(uname -m)"
    case "$arch" in
        x86_64)  goarch="amd64" ;;
        aarch64) goarch="arm64" ;;
        *)        colorecho "  ✗ Warning: Unsupported arch $arch for ligolo-ng"; return 0 ;;
    esac

    # Resolve latest tag via redirect (no API, no rate limit)
    tag=$(retry-command 3 "resolve ligolo-ng latest tag" curl -Ls -o /dev/null -w '%{url_effective}' "https://github.com/nicocha30/ligolo-ng/releases/latest" | sed 's:.*/::' || true)
    if [ -z "$tag" ]; then
        colorecho "  ✗ Warning: Failed to resolve ligolo-ng latest tag"
        return 0
    fi
    version="${tag#v}"

    # Asset format: ligolo-ng_proxy_0.8.3_linux_amd64.tar.gz
    url="https://github.com/nicocha30/ligolo-ng/releases/download/${tag}/ligolo-ng_proxy_${version}_linux_${goarch}.tar.gz"

    local archive="/tmp/ligolo-ng-proxy.tar.gz"
    if ! download-retry "$url" "$archive" || ! tar -xzf "$archive" -C /tmp proxy 2>/dev/null; then
        rm -f "$archive"
        colorecho "  ✗ Warning: Failed to download/extract ligolo-ng proxy"
        return 0
    fi
    rm -f "$archive"
    mv /tmp/proxy /opt/tools/bin/ligolo-ng
    chmod +x /opt/tools/bin/ligolo-ng
    add-history "ligolo-ng"
    colorecho "  ✓ ligolo-ng proxy installed (${tag})"
}

function install_ngrok() {
    if command -v ngrok >/dev/null 2>&1; then
        colorecho "  ✓ ngrok already installed"
        add-history "ngrok"
        return 0
    fi
    local arch goarch url
    arch="$(uname -m)"
    case "$arch" in
        x86_64)  goarch="amd64" ;;
        aarch64) goarch="arm64" ;;
        *)        colorecho "  ✗ Warning: Unsupported arch $arch for ngrok"; return 0 ;;
    esac
    local equinox_arch
    case "$arch" in
        x86_64)  equinox_arch="amd64" ;;
        aarch64) equinox_arch="arm64" ;;
    esac
    url="https://bin.equinox.io/c/bNyj1mQVY4c/ngrok-v3-stable-linux-${equinox_arch}.tgz"
    local archive="/tmp/ngrok.tgz"
    if ! download-retry "$url" "$archive" || ! tar -xzf "$archive" -C /tmp ngrok 2>/dev/null; then
        rm -f "$archive"
        colorecho "  ✗ Warning: Failed to download/extract ngrok"
        return 0
    fi
    rm -f "$archive"
    mv /tmp/ngrok /opt/tools/bin/ngrok
    chmod +x /opt/tools/bin/ngrok
    add-history "ngrok"
    colorecho "  ✓ ngrok installed"
}

function install_chisel() {
    install_go_tool "github.com/jpillora/chisel@latest"
}

function install_zrok() {
    local tag version
    if command -v zrok2 >/dev/null 2>&1; then
        ln -sf "$(command -v zrok2)" "${INSTALL_DIR:-/usr/local/bin}/zrok"
        add-history "zrok"
        return 0
    fi
    tag=$(retry-command 3 "resolve zrok latest tag" curl -Ls -o /dev/null -w '%{url_effective}' "https://github.com/openziti/zrok/releases/latest" | sed 's:.*/::' || true)
    if [ -z "$tag" ]; then
        colorecho "  ✗ Warning: Failed to resolve zrok latest tag"
        return 1
    fi
    version="${tag#v}"
    install_tar_tool "zrok" \
        "https://github.com/openziti/zrok/releases/download/v{version}/zrok_{version}_linux_{arch}.tar.gz" \
        "/opt/tools/zrok/{version}" "zrok2" "zrok2 zrok" \
        "x86_64:amd64 aarch64:arm64 armv7l:armv7" "$version"
}

function install_cloudflared() {
    # Cloudflare ships a single static binary per arch on its releases.
    if command -v cloudflared >/dev/null 2>&1; then
        colorecho "  ✓ cloudflared already installed"
        add-history "cloudflared"
        return 0
    fi
    local arch goarch
    arch="$(uname -m)"
    case "$arch" in
        x86_64)  goarch="amd64" ;;
        aarch64) goarch="arm64" ;;
        armv7l)  goarch="arm" ;;
        *)        colorecho "  ✗ Warning: Unsupported arch $arch for cloudflared"; return 0 ;;
    esac
    if ! download-retry \
        "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${goarch}" \
        /opt/tools/bin/cloudflared; then
        colorecho "  ✗ Warning: Failed to download cloudflared"
        return 0
    fi
    chmod +x /opt/tools/bin/cloudflared
    add-history "cloudflared"
    colorecho "  ✓ cloudflared installed"
}

function install_masscan() {
    install_pacman_tool "masscan"
}

function install_netdiscover() {
    install_pacman_tools "autoconf" "automake" "make" "gcc" "libpcap"
    install_git_tool "netdiscover" \
        "https://github.com/netdiscover-scanner/netdiscover.git" \
        "src/netdiscover" \
        "./autogen.sh && ./configure && make"
}

function install_nmap_parse_output() {
    install_git_tool_symlink "/opt/tools/nmap-parse-output" \
        "https://github.com/ernw/nmap-parse-output.git" \
        "nmap-parse-output" \
        "nmap-parse-output"
}

function install_proxychains() {
    install_pacman_tool "proxychains-ng"
    add-history "proxychains"
}

function install_rustscan() {
    install_cargo_tool "rustscan"
}

function install_ssh_audit() {
    install_uv_tool "ssh-audit" "ssh-audit"
}

function install_sshuttle() {
    install_uv_tool "sshuttle" "sshuttle"
}

function install_tcpdump() {
    install_pacman_tool "tcpdump"
}

function install_seth() {
    # openssl omitted on purpose: base already provides the 3.x binary Seth
    # calls at runtime, and `pacman -S openssl` would pull the breaking 4.x.
    install_pacman_tools "dsniff" "iptables" "tcpdump" || return 1
    install_git_tool_symlink "/usr/local/share/seth" \
        "https://github.com/SySS-Research/Seth.git" \
        "seth.sh" "seth"
}

function install_wifit3() {
    install_uv_tool_git "wifit3" "https://github.com/derv82/wifit3.git"
}

function install_wifite2() {
    # pip may leave an unowned chardetect that blocks python-chardet installation.
    if [[ -e /usr/bin/chardetect ]] && ! pacman -Qo /usr/bin/chardetect >/dev/null 2>&1; then
        rm -f /usr/bin/chardetect
    fi
    install_pacman_tool "wifite"
}

function install_xfreerdp() {
    install_pacman_tool "freerdp"
    add-history "xfreerdp"
}

function install_rdesktop() {
    install_pacman_tool "rdesktop"
}

function install_nfs_utils() {
    install_pacman_tool "nfs-utils"
}

function install_snmpwalk() {
    if command -v snmpwalk >/dev/null 2>&1; then
        colorecho "  ✓ snmpwalk already installed (pacman)"
    else
        install_pacman_tool "net-snmp"
    fi

    add-aliases "snmpwalk"
    add-history "snmpwalk"
}

function install_snmpcheck() {
    if ! command -v snmpwalk >/dev/null 2>&1; then
        install_pacman_tool "net-snmp"
    fi

    if uv tool list 2>/dev/null | grep -qE '^snmpcheck '; then
        local uv_bin_dir
        uv_bin_dir="$(uv tool dir --bin 2>/dev/null || printf '%s\n' /root/.local/bin)"
        ln -sf "$uv_bin_dir/snmpcheck" /usr/bin/snmpcheck || return 1
        add-history "snmpcheck"
        return 0
    fi

    rm -f /usr/bin/snmpcheck /usr/sbin/snmpcheck
    install_uv_tool_git "snmpcheck" "https://github.com/Goultarde/snmpcheck.py.git" || return 1
}

function install_onesixtyone() {
    install_git_tool "onesixtyone" "https://github.com/trailofbits/onesixtyone.git" "onesixtyone" "make"
}

function install_beanshooter() {
    local tool_dir="/opt/tools/beanshooter"
    local jar_file="${tool_dir}/beanshooter.jar"
    if command -v beanshooter >/dev/null 2>&1; then
        colorecho "  ✓ beanshooter already installed"
        add-history "beanshooter"
        return 0
    fi
    command -v java >/dev/null 2>&1 || install_pacman_tools "jre-openjdk-headless" || return 1
    local tag version
    tag=$(retry-command 3 "resolve beanshooter latest tag" curl -Ls -o /dev/null -w '%{url_effective}' \
        "https://github.com/qtc-de/beanshooter/releases/latest" | sed 's:.*/::' || true)
    version="${tag#v}"
    [ -n "$version" ] || { colorecho "  ✗ Warning: Failed to resolve beanshooter version"; return 0; }
    mkdir -p "$tool_dir"
    download-retry "https://github.com/qtc-de/beanshooter/releases/download/${tag}/beanshooter-${version}-jar-with-dependencies.jar" "$jar_file" || {
        colorecho "  ✗ Warning: Failed to download beanshooter"
        return 0
    }
    printf '%s\n' '#!/bin/sh' 'exec java -jar /opt/tools/beanshooter/beanshooter.jar "$@"' > /opt/tools/bin/beanshooter
    chmod +x /opt/tools/bin/beanshooter
    ln -sf /opt/tools/bin/beanshooter /usr/local/bin/beanshooter
    add-history "beanshooter"
    colorecho "  ✓ beanshooter installed (${tag})"
}

function install_jmxterm() {
    local tool_dir="/opt/tools/jmxterm"
    local jar_file="${tool_dir}/jmxterm.jar"
    if command -v jmxterm >/dev/null 2>&1; then
        colorecho "  ✓ jmxterm already installed"
        add-history "jmxterm"
        return 0
    fi
    command -v java >/dev/null 2>&1 || install_pacman_tools "jre-openjdk-headless" || return 1
    local tag version
    tag=$(retry-command 3 "resolve jmxterm latest tag" curl -Ls -o /dev/null -w '%{url_effective}' \
        "https://github.com/jiaqi/jmxterm/releases/latest" | sed 's:.*/::' || true)
    version="${tag#v}"
    [ -n "$version" ] || { colorecho "  ✗ Warning: Failed to resolve jmxterm version"; return 0; }
    mkdir -p "$tool_dir"
    download-retry "https://github.com/jiaqi/jmxterm/releases/download/${tag}/jmxterm-${version}-uber.jar" "$jar_file" || {
        colorecho "  ✗ Warning: Failed to download jmxterm"
        return 0
    }
    printf '%s\n' '#!/bin/sh' 'exec java -jar /opt/tools/jmxterm/jmxterm.jar "$@"' > /opt/tools/bin/jmxterm
    chmod +x /opt/tools/bin/jmxterm
    ln -sf /opt/tools/bin/jmxterm /usr/local/bin/jmxterm
    add-history "jmxterm"
    colorecho "  ✓ jmxterm installed (${tag})"
}

# ---------------------------------------------------------------------------
# Module entry point
# ---------------------------------------------------------------------------

function install_mod_network() {
    install_selected_tools "mod_network"
    add-aliases "network"
}
