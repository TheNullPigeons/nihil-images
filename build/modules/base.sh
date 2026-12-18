#!/bin/bash
# Base package installation

nihil::import lib/common

function package_base() {
    colorecho "Updating system and installing base OS packages"
    pacman -Sy --noconfirm && \
    pacman -S --noconfirm --needed \
    base \
    base-devel \
    dialog \
    xorg-server-xvfb \
    python \
    python-pip \
    python-wheel \
    python-setuptools \
    zsh \
    git \
    go \
    php \
    rust \
    dotnet-sdk \
    pocl \
    openssl \
    pkg-config \
    clang \
    curl \
    wget \
    inetutils \
    openssh \
    sshpass \
    openvpn \
    wireguard-tools \
    docker \
    docker-compose \
    python-pipx \
    rust \
    libxml2 \
    libxslt \
    python-lxml \
    mariadb \
    libpcap \
    libfaketime \
    ntp \
    tree \
    && \
    pacman -Syu --noconfirm && \
    pacman -Scc --noconfirm || return 1
    
    colorecho "Adding Nihil repository to pacman.conf"
    # Ajouter le dépôt nihil à pacman.conf
    if ! grep -q "^\[nihil\]" /etc/pacman.conf; then
        echo "" >> /etc/pacman.conf
        echo "[nihil]" >> /etc/pacman.conf
        echo "SigLevel = Optional TrustAll" >> /etc/pacman.conf
        echo "Server = https://TheNullPigeons.github.io/\$arch" >> /etc/pacman.conf
        colorecho "Nihil repository added to pacman.conf"
    else
        colorecho "Nihil repository already exists in pacman.conf"
    fi

    # Ajouter Chaotic-AUR repository (méthode officielle)
    colorecho "Adding Chaotic-AUR repository"
    # Third-party keyrings need the local signing key, absent from fresh images.
    pacman-key --init || return 1
    pacman-key --populate archlinux || return 1
    if ! grep -q "^\[chaotic-aur\]" /etc/pacman.conf; then
        # Fetch the upstream export over HTTPS and verify its full primary fingerprint.
        local chaotic_key fingerprint
        local expected_fingerprint="EF925EA60F33D0CB85C44AD13056513887B78AEB"
        chaotic_key=$(mktemp) || return 1
        if ! retry-command 3 "download Chaotic-AUR signing key" \
            curl --fail --show-error --location --connect-timeout 10 --max-time 60 \
            --output "$chaotic_key" \
            'https://raw.githubusercontent.com/chaotic-aur/keyring/master/master/pedrohlc.asc'; then
            rm -f "$chaotic_key"
            return 1
        fi
        fingerprint=$(gpg --batch --with-colons --show-keys "$chaotic_key" | \
            awk -F: '$1 == "pub" { primary = 1 } primary && $1 == "fpr" { print $10; primary = 0 }')
        if [[ "$fingerprint" != "$expected_fingerprint" ]]; then
            colorecho "  ✗ Unexpected Chaotic-AUR signing-key fingerprint: $fingerprint"
            rm -f "$chaotic_key"
            return 1
        fi
        if ! pacman-key --add "$chaotic_key"; then
            rm -f "$chaotic_key"
            return 1
        fi
        rm -f "$chaotic_key"
        pacman-key --lsign-key "$expected_fingerprint" || return 1
        
        # Installer chaotic-keyring et chaotic-mirrorlist depuis le CDN officiel
        colorecho "Installing chaotic-keyring and chaotic-mirrorlist"
        keyring_ok=0
        mirrorlist_ok=0
        
        # Télécharger et installer chaotic-keyring
        cd /tmp
        if download-retry 'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-keyring.pkg.tar.zst' chaotic-keyring.pkg.tar.zst; then
            if pacman -U --noconfirm chaotic-keyring.pkg.tar.zst; then
                pacman-key --populate chaotic || return 1
                keyring_ok=1
                colorecho "chaotic-keyring installed successfully"
            else
                colorecho "Warning: Failed to install chaotic-keyring package"
            fi
            rm -f chaotic-keyring.pkg.tar.zst
        else
            colorecho "Warning: Failed to download chaotic-keyring"
        fi
        
        # Télécharger et installer chaotic-mirrorlist
        if [ "$keyring_ok" -eq 1 ]; then
            if download-retry 'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-mirrorlist.pkg.tar.zst' chaotic-mirrorlist.pkg.tar.zst; then
                if pacman -U --noconfirm chaotic-mirrorlist.pkg.tar.zst; then
                    mirrorlist_ok=1
                    colorecho "chaotic-mirrorlist installed successfully"
                else
                    colorecho "Warning: Failed to install chaotic-mirrorlist package"
                fi
                rm -f chaotic-mirrorlist.pkg.tar.zst
            else
                colorecho "Warning: Failed to download chaotic-mirrorlist"
            fi
        fi
        cd - > /dev/null
        
        # Ajouter le dépôt Chaotic-AUR dans pacman.conf UNIQUEMENT si le mirrorlist est installé
        if [ "$mirrorlist_ok" -eq 1 ] && [ -f "/etc/pacman.d/chaotic-mirrorlist" ]; then
            echo "" >> /etc/pacman.conf
            echo "[chaotic-aur]" >> /etc/pacman.conf
            echo "SigLevel = Optional TrustAll" >> /etc/pacman.conf
            echo "Include = /etc/pacman.d/chaotic-mirrorlist" >> /etc/pacman.conf
            colorecho "Chaotic-AUR repository added to pacman.conf"
        else
            colorecho "Warning: Chaotic-AUR mirrorlist not available, skipping repo activation"
        fi
    else
        colorecho "Chaotic-AUR repository already exists in pacman.conf"
        pacman-key --populate chaotic || return 1
    fi

    mkdir -p /opt/tools/bin

    # Configure zsh + oh-my-zsh for a nicer shell experience
    colorecho "Installing and configuring zsh with oh-my-zsh"
    export ZSH="/root/.oh-my-zsh"
    if [ ! -d "$ZSH" ]; then
        git-clone-retry "https://github.com/ohmyzsh/ohmyzsh.git" "$ZSH" 1 || colorecho "Failed to clone oh-my-zsh"
    fi

    # Installer le fichier de configuration zsh par défaut
    if [ -f "/opt/nihil/build/config/zsh/zshrc" ]; then
        colorecho "Installing custom .zshrc from build config"
        cp "/opt/nihil/build/config/zsh/zshrc" /root/.zshrc
    elif [ ! -f "/root/.zshrc" ] && [ -d "$ZSH" ]; then
        colorecho "Installing default oh-my-zsh .zshrc template"
        cp "$ZSH/templates/zshrc.zsh-template" /root/.zshrc || true
    fi

    # Plugins oh-my-zsh utiles pour le pentest
    if [ -d "$ZSH/custom" ]; then
        # Autosuggestions
        if [ ! -d "$ZSH/custom/plugins/zsh-autosuggestions" ]; then
            git-clone-retry "https://github.com/zsh-users/zsh-autosuggestions" "$ZSH/custom/plugins/zsh-autosuggestions" 1 || \
                colorecho "Warning: Failed to clone zsh-autosuggestions"
        fi

        # Syntax highlighting
        if [ ! -d "$ZSH/custom/plugins/zsh-syntax-highlighting" ]; then
            git-clone-retry "https://github.com/zsh-users/zsh-syntax-highlighting.git" "$ZSH/custom/plugins/zsh-syntax-highlighting" 1 || \
                colorecho "Warning: Failed to clone zsh-syntax-highlighting"
        fi

        # Copier le thème custom Nihil
        mkdir -p /root/.oh-my-zsh/custom/themes
        if [ -f "/opt/nihil/build/config/zsh/themes/nihil.zsh-theme" ]; then
            colorecho "Installing custom Nihil theme"
            cp "/opt/nihil/build/config/zsh/themes/nihil.zsh-theme" /root/.oh-my-zsh/custom/themes/nihil.zsh-theme
        else
            colorecho "Warning: Nihil theme not found"
        fi
    fi

    # Inject generic shell history (tool-agnostic commands)
    add-history "shell_misc"

    # Inject custom zsh history
    if [ -f "/opt/nihil/build/config/zsh_history" ]; then
        colorecho "Injecting custom zsh history"
        while read -r line; do
            # Skip empty lines and comments
            [[ -z "$line" || "$line" =~ ^# ]] && continue
            
            # If line starts with ':', assume it's already formatted (EXTENDED_HISTORY)
            if [[ "$line" == :* ]]; then
                echo "$line" >> /root/.zsh_history
            else
                # Format for EXTENDED_HISTORY: : <timestamp>:0;<command>
                # Using a fixed timestamp (Jan 1 2025)
                echo ": 1735689600:0;$line" >> /root/.zsh_history
            fi
        done < "/opt/nihil/build/config/zsh_history"
    fi

    # Ajouter /root/.local/bin au PATH pour bash (via /etc/profile)
    colorecho "Adding /root/.local/bin to system PATH"
    if ! grep -q "/root/.local/bin" /etc/profile 2>/dev/null; then
        {
            echo ""
            echo "# Add /root/.local/bin to PATH (pipx, user-installed tools)"
            echo "export PATH=\"/root/.local/bin:\$PATH\""
        } >> /etc/profile
    fi

    # Ajouter aussi dans /root/.bashrc pour bash interactif
    if [ ! -f "/root/.bashrc" ] || ! grep -q "/root/.local/bin" /root/.bashrc 2>/dev/null; then
        {
            echo ""
            echo "# Add /root/.local/bin to PATH (pipx, user-installed tools)"
            echo "export PATH=\"/root/.local/bin:\$PATH\""
        } >> /root/.bashrc
    fi

    # Ajouter /opt/tools/bin au PATH pour bash (via /etc/profile)
    colorecho "Adding /opt/tools/bin to system PATH"
    if ! grep -q "/opt/tools/bin" /etc/profile 2>/dev/null; then
        {
            echo ""
            echo "# Add /opt/tools/bin to PATH (nihil custom tools)"
            echo "export PATH=\"/opt/tools/bin:\$PATH\""
        } >> /etc/profile
    fi

    # Ajouter aussi dans /root/.bashrc pour bash interactif
    if [ ! -f "/root/.bashrc" ] || ! grep -q "/opt/tools/bin" /root/.bashrc 2>/dev/null; then
        {
            echo ""
            echo "# Add /opt/tools/bin to PATH (nihil custom tools)"
            echo "export PATH=\"/opt/tools/bin:\$PATH\""
        } >> /root/.bashrc
    fi

    # Try to set zsh as default shell for root (non bloquant)
    if command -v chsh >/dev/null 2>&1; then
        chsh -s /usr/bin/zsh root || true
    fi

    # Installer yay (AUR helper)
    colorecho "Installing yay AUR helper"
    if ! command -v yay >/dev/null 2>&1; then
        # Configurer git pour accepter tous les répertoires (fix pour les volumes docker)
        git config --global --add safe.directory '*'
        
        # Utilisateur non-root pour makepkg
        useradd -m -s /bin/bash builder 2>/dev/null || true
        cd /tmp
        # Cloner les sources sous /tmp
        git-clone-retry "https://aur.archlinux.org/yay.git" yay-build 1 || colorecho "Warning: Failed to clone yay"
        if [ -d "yay-build" ]; then
            # Donner les droits à builder sur le dossier
            chown -R builder:builder yay-build || true
            cd yay-build
            # Compiler en tant que builder (makepkg refusera le root)
            su builder -c "cd /tmp/yay-build && makepkg -s --noconfirm --nosign" || colorecho "Warning: Failed to build yay"
            # Installer le paquet compilé en root
            if ls /tmp/yay-build/*.pkg.tar.zst 1> /dev/null 2>&1; then
                pacman -U --noconfirm /tmp/yay-build/*.pkg.tar.zst || colorecho "Warning: Failed to install yay"
            fi
            cd /
            rm -rf /tmp/yay-build
            userdel -r builder 2>/dev/null || true
        fi
    else
        colorecho "yay is already installed"
    fi
    
    # Synchroniser le dépôt nihil
    colorecho "Synchronizing Nihil repository"
    pacman -Sy --noconfirm

    # Nettoyage final du cache pacman pour réduire la taille
    colorecho "Cleaning pacman cache"
    pacman -Scc --noconfirm
    
    colorecho "Base packages installed"
}
