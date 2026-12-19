#!/bin/bash
# load_my_resources.sh
# Appelé au premier démarrage du container pour déployer les configurations
# utilisateur depuis le volume monté /opt/my-resources.
# Si le dossier existe → on applique la config ;
# sinon → on le crée vide pour que l'utilisateur sache qu'il peut le remplir.

MY_ROOT_PATH="/opt/my-resources"
MY_SETUP_PATH="$MY_ROOT_PATH/setup"

# ---------------------------------------------------------------------------
# Initialisation
# ---------------------------------------------------------------------------
function init_my_resources() {
    if [[ ! -d "$MY_ROOT_PATH" ]]; then
        echo "[NIHIL] my-resources est désactivé dans ce container (volume non monté), abandon."
        exit 0
    fi

    mkdir -p "$MY_SETUP_PATH"
}

# ---------------------------------------------------------------------------
# zsh
# ---------------------------------------------------------------------------
function deploy_zsh() {
    if [[ -d "$MY_SETUP_PATH/zsh" ]]; then
        # Charger les aliases custom
        if [[ -f "$MY_SETUP_PATH/zsh/aliases" ]]; then
            cat "$MY_SETUP_PATH/zsh/aliases" >> /opt/nihil/config/aliases
        fi
        # Charger les commandes zshrc custom
        if [[ -f "$MY_SETUP_PATH/zsh/zshrc" ]]; then
            cat "$MY_SETUP_PATH/zsh/zshrc" >> /root/.zshrc
        fi
        # Injecter l'historique custom
        if [[ -f "$MY_SETUP_PATH/zsh/history" ]]; then
            grep -vE "^(\s*|#.*)$" "$MY_SETUP_PATH/zsh/history" >> /root/.zsh_history || true
        fi
    else
        mkdir -p "$MY_SETUP_PATH/zsh"
        # Créer des fichiers exemples vides
        touch "$MY_SETUP_PATH/zsh/aliases" \
              "$MY_SETUP_PATH/zsh/zshrc" \
              "$MY_SETUP_PATH/zsh/history"
    fi
}

# ---------------------------------------------------------------------------
# nvim
# ---------------------------------------------------------------------------
function deploy_nvim() {
    if [[ -d "$MY_SETUP_PATH/nvim" ]]; then
        # Si l'utilisateur a mis des fichiers → on les copie dans ~/.config/nvim
        mkdir -p ~/.config/
        cp -r "$MY_SETUP_PATH/nvim/" ~/.config/
    else
        # Sinon on crée le dossier vide (visible sur l'hôte via le volume)
        mkdir -p "$MY_SETUP_PATH/nvim"
    fi
}

# ---------------------------------------------------------------------------
# tmux
# ---------------------------------------------------------------------------
function deploy_tmux() {
    if [[ -d "$MY_SETUP_PATH/tmux" ]]; then
        if [[ -f "$MY_SETUP_PATH/tmux/tmux.conf" ]]; then
            # Cette option doit toujours être définie en premier
            echo 'set-option -g default-shell /bin/zsh' > ~/.tmux.conf
            cat "$MY_SETUP_PATH/tmux/tmux.conf" >> ~/.tmux.conf
        fi
    else
        mkdir -p "$MY_SETUP_PATH/tmux"
        chmod 770 "$MY_SETUP_PATH/tmux"
    fi

}

# ---------------------------------------------------------------------------
# zellij
# ---------------------------------------------------------------------------
function deploy_zellij() {
    if [[ -d "$MY_SETUP_PATH/zellij" ]]; then
        # config.kdl, layouts/, themes/... are used as-is.
        if [[ -n "$(ls -A "$MY_SETUP_PATH/zellij")" ]]; then
            mkdir -p ~/.config/zellij
            cp -r "$MY_SETUP_PATH/zellij/." ~/.config/zellij/
        fi
    else
        mkdir -p "$MY_SETUP_PATH/zellij"
        chmod 770 "$MY_SETUP_PATH/zellij"
    fi
}

# ---------------------------------------------------------------------------
# Burp CA
# ---------------------------------------------------------------------------

function deploy_burp_ca() (
    local burp_jar="/opt/tools/BurpSuiteCommunity/BurpSuiteCommunity.jar"
    local burp_conf="/opt/tools/BurpSuiteCommunity/conf.json"
    local ca_path="/opt/tools/BurpSuiteCommunity/cacert.der"
    local burp_launcher="/opt/tools/bin/burpsuite"

    [[ -f "$burp_jar" ]] || return 0
    [[ -x "$burp_launcher" ]] || return 0
    command -v certutil > /dev/null 2>&1 || return 0
    if ss -H -ltn 'sport = :8080' | grep -q .; then
        echo "[NIHIL] Port 8080 is already in use; skipping automatic Burp CA import."
        return 1
    fi

    echo "[NIHIL] Generating Burp CA certificate..."
    local ca_tmp burp_pid="" input=$'\n' retried=0 status deadline ready
    ca_tmp=$(mktemp "${ca_path}.XXXXXX") || return 1
    trap 'rm -f "$ca_tmp"; if [[ -n "$burp_pid" ]]; then
        kill "$burp_pid" 2>/dev/null || true
        timeout 5 tail --pid="$burp_pid" -f /dev/null >/dev/null 2>&1 || kill -KILL "$burp_pid" 2>/dev/null || true
        wait "$burp_pid" 2>/dev/null || true
    fi' EXIT

    while true; do
        # The launcher selects Burp's JDK without changing Java 11 needed by Neo4j.
        printf '%s' "$input" | JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:+$JAVA_TOOL_OPTIONS }-Djava.awt.headless=true" \
            "$burp_launcher" --config-file="$burp_conf" &
        burp_pid=$!
        deadline=$((SECONDS + 60))
        ready=0
        while kill -0 "$burp_pid" 2>/dev/null; do
            if curl --noproxy '*' -sf --connect-timeout 1 --max-time 2 \
                http://127.0.0.1:8080/cert -o "$ca_tmp" && \
                openssl x509 -inform DER -in "$ca_tmp" -noout >/dev/null 2>&1; then
                ready=1
                break
            fi
            if (( SECONDS >= deadline )); then
                echo "[NIHIL] Burp CA timeout, skipping."
                return 1
            fi
            sleep 1
        done
        (( ready )) && break
        if wait "$burp_pid"; then status=0; else status=$?; fi
        burp_pid=""
        # shortcut: Burp uses exit 11 for an unaccepted EULA; revisit if upstream changes its startup codes.
        if [[ "$status" == 11 && "$retried" == 0 ]]; then
            input=$'y\n\n'
            retried=1
        else
            echo "[NIHIL] Burp exited before its certificate was available (status $status)."
            return 1
        fi
    done

    mv "$ca_tmp" "$ca_path" || return 1

    # Trust in Firefox (Nihil profile)
    local ff_profile="/root/.mozilla/firefox/nihil.Nihil"
    if [[ -d "$ff_profile" ]]; then
        certutil -A -n "Burp CA" -t "CT,," -i "$ca_path" -d "sql:${ff_profile}/" || return 1
        echo "[NIHIL] Burp CA trusted in Firefox"
    fi

    # Trust in Chromium (NSS database)
    local nss_dir="/root/.pki/nssdb"
    if [[ ! -f "$nss_dir/cert9.db" ]]; then
        mkdir -p "$nss_dir"
        certutil -N -d "sql:${nss_dir}" --empty-password || return 1
    fi
    certutil -A -n "Burp CA" -t "CT,," -i "$ca_path" -d "sql:${nss_dir}" || return 1
    echo "[NIHIL] Burp CA trusted in Chromium"
)

# ---------------------------------------------------------------------------
# User setup script
# ---------------------------------------------------------------------------
function run_user_setup() {
    local script="$MY_SETUP_PATH/load_user_setup.sh"
    if [[ -f "$script" ]]; then
        echo "[NIHIL] Running load_user_setup.sh..."
        bash "$script" && echo "[NIHIL] load_user_setup.sh done." || \
            echo "[NIHIL] Warning: load_user_setup.sh returned an error."
    fi
}

# ---------------------------------------------------------------------------
# Exécution
# ---------------------------------------------------------------------------
init_my_resources
deploy_zsh
deploy_nvim
deploy_tmux
deploy_zellij
run_user_setup

# Certificate generation is optional and must not hold up the shell or systemd boot.
mkdir -p /var/log/nihil
(
    umask 077
    exec > /var/log/nihil/burp-ca.log 2>&1
    deploy_burp_ca
) </dev/null &

echo "[NIHIL] my-resources déployés avec succès."
