#!/bin/bash
# Core CLI / workstation tools (non-spécifiques red-team)
#
# Ici on met tout ce qui est confort d'utilisation dans le conteneur :
# éditeurs, multiplexeurs, utilitaires réseau génériques, etc.

nihil::import lib/common
nihil::import lib/registry/aur
nihil::import lib/registry/uv
nihil::import lib/registry/pacman

function install_python2() {
    if command -v python2 >/dev/null 2>&1; then
        add-aliases "python2"
        add-history "python2"
        return 0
    fi
    if [[ "$(uname -m)" != x86_64 ]]; then
        colorecho "  ✗ The prebuilt Python 2 runtime requires x86_64"
        return 1
    fi

    local work_dir
    work_dir=$(mktemp -d) || return 1
    # Extract the CPython runtime once; AppImage/FUSE is not used at runtime.
    if (
        cd "$work_dir" &&
        download-retry "https://github.com/niess/python-appimage/releases/download/python2.7/python2.7.18-cp27-cp27mu-manylinux1_x86_64.AppImage" python2.AppImage &&
        printf '%s  %s\n' "5b8a63693f8718d64559c08de8016c598b78d52271f5f0b3d35c6e60ca0e1532" python2.AppImage | sha256sum -c - &&
        chmod +x python2.AppImage &&
        ./python2.AppImage --appimage-extract >/dev/null &&
        install -d /opt/python2 /usr/local/bin /usr/local/ssl/ssl &&
        cp -a squashfs-root/opt/python2.7/. /opt/python2/ &&
        chmod -R a+rX /opt/python2 &&
        { [[ -e /usr/local/ssl/ssl/cert.pem ]] || ln -s /etc/ssl/certs/ca-certificates.crt /usr/local/ssl/ssl/cert.pem; } &&
        /opt/python2/bin/python2.7 -c 'import ssl, ctypes, sqlite3, bz2, zlib' &&
        ln -sf /opt/python2/bin/python2.7 /usr/local/bin/python2 &&
        ln -sf /opt/python2/bin/python2.7 /usr/local/bin/python2.7
    ); then
        rm -rf "$work_dir"
        add-aliases "python2"
        add-history "python2"
    else
        rm -rf "$work_dir"
        return 1
    fi
}

# curl removed NTLM upstream in 8.24.0, so the pacman curl cannot do `--ntlm`.
# Ship the last release that has it as a separate `curl-ntlm`, with libcurl
# linked statically so the system curl/libcurl (pacman, git) stay current.
# shortcut: frozen on 8.23.0 with no security fixes, drop it when HTTP NTLM stops mattering.
function install_curl_ntlm() {
    if command -v curl-ntlm >/dev/null 2>&1; then
        add-history "curl-ntlm"
        return 0
    fi

    local work_dir
    work_dir=$(mktemp -d) || return 1
    if (
        cd "$work_dir" &&
        download-retry "https://github.com/curl/curl/releases/download/curl-8_23_0/curl-8.23.0.tar.xz" curl.tar.xz &&
        printf '%s  %s\n' "8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5" curl.tar.xz | sha256sum -c - &&
        tar xf curl.tar.xz &&
        cd curl-8.23.0 &&
        ./configure --disable-shared --enable-ntlm --with-openssl --with-gssapi \
            --disable-docs --disable-manual --disable-ldap --disable-ldaps \
            --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt >/dev/null &&
        make -j"$(nproc)" >/dev/null &&
        ./src/curl --version | grep -qw NTLM &&
        install -Dm755 src/curl /opt/tools/bin/curl-ntlm
    ); then
        rm -rf "$work_dir"
        add-history "curl-ntlm"
    else
        rm -rf "$work_dir"
        return 1
    fi
}

function install_core_environment() {
    colorecho "Installing core CLI tools (editors, tmux, fzf, etc.)"

    install_pacman_tools \
    vim \
    nano \
    neovim \
    less \
    tmux \
    zellij \
    terminator \
    fzf \
    zoxide \
    yazi \
    fd \
    ripgrep \
    chafa \
    feh \
    zathura \
    zathura-pdf-mupdf \
    thunar \
    xdg-utils \
    curl \
    wget \
    asciinema \
    whois \
    xclip \
    wl-clipboard \
    gdb \
    uv \
    rlwrap \
    bind \
    xcb-util-cursor && \
    pacman -Scc --noconfirm || return 1

    install_python2 || return 1
    install_curl_ntlm || return 1

    # D-Bus machine-id: GTK/Qt apps like thunar fail to start in a container
    # without it ("Cannot spawn a message bus without a machine-id").
    if [ ! -s /etc/machine-id ]; then
        (command -v dbus-uuidgen >/dev/null 2>&1 && dbus-uuidgen --ensure=/etc/machine-id) \
            || systemd-machine-id-setup >/dev/null 2>&1 || true
    fi
    mkdir -p /var/lib/dbus && ln -sf /etc/machine-id /var/lib/dbus/machine-id

    # Allow pip install without --break-system-packages globally
    mkdir -p /root/.config/pip
    cat > /root/.config/pip/pip.conf <<- 'EOF'
	[global]
	break-system-packages = true
	EOF

    colorecho "Core tools installed"

    add-aliases "fzf"
    add-history "fzf"
    add-aliases "wget"
    add-history "wget"
    add-aliases "zoxide"
    add-history "zoxide"
    add-aliases "yazi"
    add-history "yazi"
    install -Dm644 "${NIHIL_BUILD}/config/yazi/yazi.toml" /root/.config/yazi/yazi.toml
    # Lightweight default viewers, so `open`/yazi launch a real window (on the
    # host display when the container runs with --enable-x11): feh for images,
    # zathura for PDFs. Both behave better in a container than chromium.
    if command -v xdg-mime >/dev/null 2>&1; then
        xdg-mime default feh.desktop \
            image/png image/jpeg image/gif image/webp image/bmp image/x-icon image/tiff image/svg+xml \
            >/dev/null 2>&1 || true
        xdg-mime default org.pwmt.zathura.desktop application/pdf >/dev/null 2>&1 || true
    fi

    colorecho "Installing nihil-history"
    install_uv_tool_git "nihil-history" "https://github.com/TheNullPigeons/nihil-history@dev"
    add-symlink "/root/.local/bin/nhi" "nhi"
    colorecho "nihil-history installed"

    colorecho "Installing nihil-db"
    install_uv_tool_git "nihil-db" "https://github.com/TheNullPigeons/nihil-db@dev"
    add-symlink "/root/.local/bin/ndb" "ndb"
    colorecho "nihil-db installed"

    install_nihil_ntp
}

# nihil-ntp: point every terminal at a chosen NTP server (typically the DC) so
# Kerberos does not reject tickets for clock skew. Needs the ntp + libfaketime
# packages, both already pulled by package_base.
function install_nihil_ntp() {
    colorecho "Installing nihil-ntp"
    local repo="https://github.com/TheNullPigeons/nihil-ntp.git"
    local src_dir="/opt/tools/src/nihil-ntp"
    local hook_dir="/opt/nihil/config/nihil-ntp"

    rm -rf "${src_dir}"
    git clone --depth 1 --branch dev "${repo}" "${src_dir}"

    install -Dm755 "${src_dir}/nihil-ntp" /opt/tools/bin/nihil-ntp
    install -Dm644 "${src_dir}/hook.sh" "${hook_dir}/hook.sh"

    # zsh tab-completion: drop in the default site-functions fpath so the
    # compinit run by oh-my-zsh autoloads it at shell startup.
    install -Dm644 "${src_dir}/completions/_nihil-ntp" /usr/share/zsh/site-functions/_nihil-ntp

    # Source the hook from every interactive shell. zsh reads the baked-in
    # /root/.zshrc (which already carries the source line); wire bash too.
    local src_line="[ -f ${hook_dir}/hook.sh ] && source ${hook_dir}/hook.sh"
    if [ -f /root/.bashrc ] && ! grep -qF "${hook_dir}/hook.sh" /root/.bashrc; then
        printf '\n# nihil-ntp shell hook\n%s\n' "${src_line}" >>/root/.bashrc
    fi

    add-history "nihil-ntp"
    colorecho "nihil-ntp installed"
}

function install_core_tools() {
    install_selected_tools "core_tools"
}
