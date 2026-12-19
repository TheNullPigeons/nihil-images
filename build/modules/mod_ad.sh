#!/bin/bash
# Red-team tools for Active Directory
# Each tool has its own install_$TOOL function for easier maintenance.

nihil::import lib/common
nihil::import lib/registry/uv
nihil::import lib/registry/cargo
nihil::import lib/registry/pacman
nihil::import lib/registry/aur
nihil::import lib/registry/go
nihil::import lib/registry/git
nihil::import lib/registry/curl
nihil::import lib/registry/gem

# ---------------------------------------------------------------------------
# Individual install functions
# ---------------------------------------------------------------------------

function install_bloodhound_python() {
  install_uv_tool "bloodhound" "bloodhound"
}

function install_bloodhound_ce_python() {
  install_uv_tool "bloodhound-ce-python" "bloodhound-ce"
}

# Neo4j 4.4.x is the shared graph backend for both BloodHound CE desktop and the
# BloodHound legacy desktop. Idempotent: skips if a neo4j binary is already linked.
function install_neo4j() {
  if command -v neo4j >/dev/null 2>&1; then
    colorecho "  ✓ neo4j already installed"
    add-history "neo4j"
    return 0
  fi

  install_pacman_tool "jq" || return 1
  install_pacman_tool "jre11-openjdk-headless" || return 1
  archlinux-java set java-11-openjdk

  # BloodHound requires Neo4j 4.4.x - Neo4j 5.x removed the db.indexes procedure
  local neo4j_releases="/tmp/neo4j-releases.json"
  local neo4j_version
  download-retry "https://api.github.com/repos/neo4j/neo4j/releases" "$neo4j_releases" || true
  neo4j_version="$(cat "$neo4j_releases" 2>/dev/null |
    jq -r 'first(.[] | select(.tag_name | startswith("4.4.")) | select(.prerelease | not) | .tag_name)' |
    sed 's/^4\.4\.//' | xargs -I{} echo "4.4.{}" 2>/dev/null)" || neo4j_version="4.4.40"
  rm -f "$neo4j_releases"
  [ -z "${neo4j_version}" ] && neo4j_version="4.4.40"
  colorecho "  → Installing Neo4j ${neo4j_version}"
  local neo4j_archive="/tmp/neo4j-community-${neo4j_version}-unix.tar.gz"
  download-retry "https://dist.neo4j.org/neo4j-community-${neo4j_version}-unix.tar.gz" "$neo4j_archive" || return 1
  tar -xzf "$neo4j_archive" -C /opt/
  rm -f "$neo4j_archive"
  # Wrappers exec plutot que des symlinks: les scripts Neo4j utilisent
  # dirname "$0" pour retrouver leur arborescence (jars, NEO4J_HOME).
  # Via un symlink, "$0" pointe vers /opt/tools/bin et la detection echoue
  # (find: .../share/cypher-shell: No such file or directory). Le wrapper
  # garde "$0" sur le vrai chemin dans /opt/neo4j-community-*.
  local neo4j_home="/opt/neo4j-community-${neo4j_version}"
  for bin in neo4j neo4j-admin cypher-shell; do
    printf '#!/bin/bash\nexec "%s/bin/%s" "$@"\n' "${neo4j_home}" "${bin}" >"/opt/tools/bin/${bin}"
    chmod +x "/opt/tools/bin/${bin}"
  done
  # Docker build runs non-login Bash, so profile PATH additions are not loaded.
  /opt/tools/bin/neo4j-admin set-initial-password fly2own >/dev/null 2>&1 || {
    colorecho "  ✗ Failed to set Neo4j's initial password"
    return 1
  }
  add-history "neo4j"
}

function install_bloodhound_ce_desktop() {
  local install_root="/opt/tools/BloodHound-CE"
  local src_dir="${install_root}/src"
  local api_bin="${install_root}/bloodhound"
  local sharphound_path="${install_root}/collectors/sharphound"
  local azurehound_path="${install_root}/collectors/azurehound"
  local curl_tempfile
  local tag_name

  if command -v bloodhound-ce >/dev/null 2>&1; then
    cp "${NIHIL_BUILD}/lib/installers/bloodhound-ce/bloodhound-ce" /opt/tools/bin/bloodhound-ce
    chmod +x /opt/tools/bin/bloodhound-ce
    colorecho "  ✓ bloodhound-ce already installed"
    add-aliases "bloodhound-ce"
    add-history "bloodhound-ce"
    return 0
  fi

  colorecho "  → Installing bloodhound-ce from upstream source"

  install_pacman_tool "nodejs" || return 1
  install_pacman_tool "npm" || true
  install_pacman_tool "yarn" || return 1
  install_pacman_tool "go" || return 1
  install_pacman_tool "jq" || return 1
  install_pacman_tool "p7zip" || true
  install_pacman_tool "postgresql" || return 1
  install_neo4j || return 1

  mkdir -p "${install_root}" "${sharphound_path}" "${azurehound_path}"
  curl_tempfile="$(mktemp)"

  if ! download-retry "https://api.github.com/repos/SpecterOps/BloodHound/releases" "${curl_tempfile}"; then
    colorecho "  ✗ Warning: Failed to fetch BloodHound releases"
    rm -f "${curl_tempfile}"
    return 1
  fi

  tag_name="$(jq -r 'first(.[] | select(.tag_name | contains("-rc") | not) | .tag_name)' "${curl_tempfile}")"
  if [ -z "${tag_name}" ] || [ "${tag_name}" = "null" ]; then
    colorecho "  ✗ Warning: Unable to resolve BloodHound release tag"
    rm -f "${curl_tempfile}"
    return 1
  fi

  rm -rf "${src_dir}"
  if ! git-clone-retry "https://github.com/SpecterOps/BloodHound.git" "${src_dir}" 1 3 "${tag_name}"; then
    colorecho "  ✗ Warning: Failed to clone BloodHound source"
    rm -f "${curl_tempfile}"
    return 1
  fi

  if ! (cd "${src_dir}" && yarn install && yarn build); then
    colorecho "  ✗ Warning: Failed to build BloodHound UI"
    rm -f "${curl_tempfile}"
    return 1
  fi

  if ! (cd "${src_dir}" && mkdir -p ./cmd/api/src/api/static/assets && cp -r ./cmd/ui/dist/. ./cmd/api/src/api/static/assets); then
    colorecho "  ✗ Warning: Failed to stage BloodHound UI assets"
    rm -f "${curl_tempfile}"
    return 1
  fi

  # Fix STORAGE MAIN incompatibility in PostgreSQL migration (upstream issue, expires 2026-08-10)
  # Guard with -f: newer BloodHound releases may not include this specific migration file.
  if [[ "$(date +%Y%m%d)" < "20260810" ]]; then
    local migration_file="${src_dir}/cmd/api/src/database/migration/migrations/v8.5.0.sql"
    if [ -f "$migration_file" ]; then
      sed -i 's/\s*STORAGE MAIN//' "$migration_file"
    fi
  fi

  if ! go build -C "${src_dir}/cmd/api/src" -o "${api_bin}" \
    -ldflags "-X 'github.com/specterops/bloodhound/cmd/api/src/version.majorVersion=8' \
                  -X 'github.com/specterops/bloodhound/cmd/api/src/version.minorVersion=0' \
                  -X 'github.com/specterops/bloodhound/cmd/api/src/version.patchVersion=1'" \
    github.com/specterops/bloodhound/cmd/api/src/cmd/bhapi; then
    colorecho "  ✗ Warning: Failed to build BloodHound API binary"
    rm -f "${curl_tempfile}"
    return 1
  fi

  rm -rf "${src_dir}/cache" "${src_dir}/.yarn/cache"

  # SharpHound
  local sharphound_url sharphound_name
  download-retry "https://api.github.com/repos/BloodHoundAD/SharpHound/releases/latest" "${curl_tempfile}" || true
  sharphound_url="$(jq -r '.assets[] | select(.name | endswith("_windows_x86.zip") and (contains("debug") | not)) | .browser_download_url' "${curl_tempfile}")"
  sharphound_name="$(jq -r '.assets[] | select(.name | endswith("_windows_x86.zip") and (contains("debug") | not)) | .name | ascii_downcase' "${curl_tempfile}")"
  if [ -n "${sharphound_url}" ]; then
    download-retry "${sharphound_url}" "${sharphound_path}/$(basename "${sharphound_url}")" || true
    mv "${sharphound_path}/$(basename "${sharphound_url}")" "${sharphound_path}/${sharphound_name}" 2>/dev/null || true
    sha256sum "${sharphound_path}/${sharphound_name}" >"${sharphound_path}/${sharphound_name}.sha256"
  fi

  # AzureHound
  local azurehound_version azurehound_url_amd64 azurehound_url_amd64_sha256 azurehound_url_arm64 azurehound_url_arm64_sha256
  download-retry "https://api.github.com/repos/BloodHoundAD/AzureHound/releases/latest" "${curl_tempfile}" || true
  azurehound_version="$(jq -r '.tag_name' "${curl_tempfile}")"
  azurehound_url_amd64="$(jq -r '.assets[].browser_download_url | select(endswith("_linux_amd64.zip"))' "${curl_tempfile}")"
  azurehound_url_amd64_sha256="$(jq -r '.assets[].browser_download_url | select(endswith("_linux_amd64.zip.sha256"))' "${curl_tempfile}")"
  azurehound_url_arm64="$(jq -r '.assets[].browser_download_url | select(endswith("_linux_arm64.zip"))' "${curl_tempfile}")"
  azurehound_url_arm64_sha256="$(jq -r '.assets[].browser_download_url | select(endswith("_linux_arm64.zip.sha256"))' "${curl_tempfile}")"
  rm -f "${curl_tempfile}"
  if [ -n "${azurehound_url_amd64}" ]; then
    download-retry "${azurehound_url_amd64}" "${azurehound_path}/$(basename "${azurehound_url_amd64}")" || true
    download-retry "${azurehound_url_amd64_sha256}" "${azurehound_path}/$(basename "${azurehound_url_amd64_sha256}")" || true
    download-retry "${azurehound_url_arm64}" "${azurehound_path}/$(basename "${azurehound_url_arm64}")" || true
    download-retry "${azurehound_url_arm64_sha256}" "${azurehound_path}/$(basename "${azurehound_url_arm64_sha256}")" || true
    (cd "${azurehound_path}" && sha256sum --check --warn ./*.sha256) || return 1
    7z a -tzip -mx9 "${azurehound_path}/azurehound-${azurehound_version}.zip" "${azurehound_path}/azurehound-*"
    sha256sum "${azurehound_path}/azurehound-${azurehound_version}.zip" >"${azurehound_path}/azurehound-${azurehound_version}.zip.sha256"
  fi

  mkdir -p /run/postgresql
  chown postgres:postgres /run/postgresql
  # su invokes PAM, which rejects the intentionally locked postgres system account.
  as_postgres() { setpriv --reuid=postgres --regid=postgres --init-groups -- "$@"; }
  if [ ! -f /var/lib/postgres/data/PG_VERSION ]; then
    as_postgres initdb -D /var/lib/postgres/data >/dev/null
  fi
  as_postgres pg_ctl -D /var/lib/postgres/data -l /tmp/postgres.log start >/dev/null
  for i in $(seq 1 15); do pg_isready -q 2>/dev/null && break || sleep 1; done
  cd /tmp && as_postgres psql -c "CREATE USER bloodhound WITH PASSWORD 'fly2own';"
  cd /tmp && as_postgres psql -c "CREATE DATABASE bloodhound;"
  cd /tmp && as_postgres psql -c "ALTER DATABASE bloodhound OWNER TO bloodhound;"
  python3 "${NIHIL_BUILD}/assets/bloodhound-ce-import-queries.py" || true
  as_postgres pg_ctl -D /var/lib/postgres/data stop >/dev/null

  local assets="${NIHIL_BUILD}/lib/installers/bloodhound-ce"

  mkdir -p "${install_root}/work"
  cp "${assets}/bloodhound.config.json" "${install_root}/bloodhound.config.json"

  cp "${assets}/bloodhound-ce" /opt/tools/bin/bloodhound-ce
  cp "${assets}/bloodhound-ce-stop" /opt/tools/bin/bloodhound-ce-stop
  cp "${assets}/bloodhound-ce-reset" /opt/tools/bin/bloodhound-ce-reset
  chmod +x /opt/tools/bin/bloodhound-ce /opt/tools/bin/bloodhound-ce-stop /opt/tools/bin/bloodhound-ce-reset

  add-aliases "bloodhound-ce"
  add-history "bloodhound-ce"
  colorecho "  ✓ bloodhound-ce installed"
}

# BloodHound legacy (4.x) is the pre-CE Electron GUI. SpecterOps archived it, so we
# pull the last prebuilt release rather than building the EOL Node 16 toolchain.
function install_bloodhound_legacy_desktop() {
  local install_root="/opt/tools/BloodHound-Legacy"
  local curl_tempfile zip_tempfile
  local tag_name asset_url arch_label bh_bin

  if command -v bloodhound-legacy >/dev/null 2>&1; then
    colorecho "  ✓ bloodhound-legacy already installed"
    add-aliases "bloodhound-legacy"
    add-history "bloodhound-legacy"
    return 0
  fi

  colorecho "  → Installing bloodhound-legacy (BloodHound 4.x Electron GUI)"

  case "$(uname -m)" in
  x86_64) arch_label="linux-x64" ;;
  aarch64)
    arch_label="linux-arm64"
    install_pacman_tool "mesa" || true
    ;;
  *)
    colorecho "  ✗ Warning: unsupported architecture $(uname -m) for bloodhound-legacy"
    return 1
    ;;
  esac

  install_pacman_tool "jq" || return 1
  install_pacman_tool "unzip" || return 1
  install_neo4j || return 1

  mkdir -p "${install_root}"
  curl_tempfile="$(mktemp)"

  if ! download-retry "https://api.github.com/repos/BloodHoundAD/BloodHound/releases/latest" "${curl_tempfile}"; then
    colorecho "  ✗ Warning: Failed to fetch BloodHound legacy release"
    rm -f "${curl_tempfile}"
    return 1
  fi

  tag_name="$(jq -r '.tag_name' "${curl_tempfile}")"
  asset_url="$(jq -r --arg a "BloodHound-${arch_label}.zip" '.assets[] | select(.name == $a) | .browser_download_url' "${curl_tempfile}")"
  rm -f "${curl_tempfile}"

  if [ -z "${asset_url}" ] || [ "${asset_url}" = "null" ]; then
    colorecho "  ✗ Warning: No BloodHound-${arch_label}.zip asset in release ${tag_name}"
    return 1
  fi

  zip_tempfile="$(mktemp --suffix=.zip)"
  if ! download-retry "${asset_url}" "${zip_tempfile}"; then
    colorecho "  ✗ Warning: Failed to download BloodHound legacy ${tag_name}"
    rm -f "${zip_tempfile}"
    return 1
  fi

  rm -rf "${install_root}/app"
  if ! unzip -q -o "${zip_tempfile}" -d "${install_root}/app"; then
    colorecho "  ✗ Warning: Failed to extract BloodHound legacy archive"
    rm -f "${zip_tempfile}"
    return 1
  fi
  rm -f "${zip_tempfile}"

  # The zip unpacks to a BloodHound-<arch>/ subdir holding the Electron binary.
  bh_bin="$(find "${install_root}/app" -maxdepth 2 -type f -name BloodHound | head -1)"
  if [ -z "${bh_bin}" ]; then
    colorecho "  ✗ Warning: BloodHound binary not found after extraction"
    return 1
  fi
  chmod +x "${bh_bin}"
  ln -sf "${bh_bin}" "${install_root}/BloodHound"

  # Pre-seed the Neo4j connection so the GUI login is one click.
  local assets="${NIHIL_BUILD}/lib/installers/bloodhound-legacy"
  mkdir -p /root/.config/bloodhound
  cp "${assets}/config.json" /root/.config/bloodhound/config.json
  cp "${NIHIL_BUILD}/assets/bloodhound-customqueries.json" /root/.config/bloodhound/customqueries.json

  cp "${assets}/bloodhound-legacy" /opt/tools/bin/bloodhound-legacy
  cp "${assets}/bloodhound-legacy-stop" /opt/tools/bin/bloodhound-legacy-stop
  cp "${assets}/bloodhound-legacy-reset" /opt/tools/bin/bloodhound-legacy-reset
  chmod +x /opt/tools/bin/bloodhound-legacy /opt/tools/bin/bloodhound-legacy-stop /opt/tools/bin/bloodhound-legacy-reset

  add-aliases "bloodhound-legacy"
  add-history "bloodhound-legacy"
  colorecho "  ✓ bloodhound-legacy installed (${tag_name})"
}

# Authenticode signer for Windows PE/MSI files (needs a PFX, no Windows/signtool
# required). Pairs with certipy/pkinittools: once AD CS hands out a code-signing
# cert, this is what actually signs the payload that a deployment pipeline
# (MDT/SCCM/custom MSI portal, cf. sccmhunter) will trust. Not packaged for
# Arch and AUR needs systemd we don't have in the container, so build from
# upstream source via CMake.
function install_osslsigncode() {
  if command -v osslsigncode >/dev/null 2>&1; then
    colorecho "  ✓ osslsigncode already installed"
    add-aliases "osslsigncode"
    add-history "osslsigncode"
    return 0
  fi

  colorecho "  → Installing osslsigncode from source (CMake build)"
  # Do NOT request the openssl package: base already ships openssl 3.x (with
  # headers) that pacman itself depends on, and the repos carry openssl 4.x,
  # so `pacman -S openssl` would force a major upgrade that breaks the
  # libcrypto.so=3 / libssl.so=3 ABI needed by pacman, sudo, postgresql, rust…
  install_pacman_tools cmake curl || return 1

  install_git_tool "osslsigncode" \
    "https://github.com/mtrojnar/osslsigncode.git" \
    "" \
    "cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build -j\$(nproc) && cmake --install build"
}

function install_ldapdomaindump_ng() {
  install_uv_tool_git "ldapdomaindump-ng" "https://github.com/CobblePot59/ldapdomaindump-ng" || return 1
  add-symlink "$(uv tool dir)/ldapdomaindump-ng/bin/ldd2bloodhound" "ldd2bloodhound"
  add-symlink "$(uv tool dir)/ldapdomaindump-ng/bin/ldd2pretty" "ldd2pretty"
}

function install_adidnsdump() {
  install_uv_tool "adidnsdump" "adidnsdump"
}

function install_adcheck() {
  install_uv_tool_git "adcheck" "https://github.com/CobblePot59/ADcheck.git"
}

function install_certipy() {
  install_uv_tool "certipy" "certipy-ad"
}

function install_bloodyad() {
  install_uv_tool "bloodyad" "bloodyad"
}

function install_bloodhound_import() {
  install_uv_tool "bloodhound-import" "git+https://github.com/Goultarde/bloodhound-import.git"
  add-aliases "bloodhound"
  add-history "bloodhound"
}

function install_bloodhound_quickwin() {
  install_git_tool_venv "bloodhound-quickwin" \
    "https://github.com/kaluche/bloodhound-quickwin" \
    "bhqc.py" "" "yes"
  add-aliases "bloodhound-quickwin"
  add-history "bloodhound-quickwin"
}

function install_evil_winrm_py() {
  install_uv_tool "evil-winrm-py" "evil-winrm-py[kerberos]"
}

function install_evil_winrm() {
  install_gem_tool "evil-winrm"
}

function install_asrepcatcher() {
  install_uv_tool_git "ASRepCatcher" "https://github.com/Yaxxine7/ASRepCatcher"
  add-history "asrepcatcher"
}

function install_autobloody() {
  install_uv_tool "autobloody" "autobloody"
}

function install_certsync() {
  install_uv_tool "certsync" "certsync"
}

function install_crackhound() {
  install_git_tool "crackhound" "https://github.com/trustedsec/crackhound.git" "crackhound.py"
}

function install_godap() {
  install_go_tool "github.com/Macmod/godap@latest"
}

function install_goexec() {
  install_go_tool "github.com/FalconOpsLLC/goexec@latest"
}

function install_goldencopy() {
  install_uv_tool "goldencopy" "goldencopy"
}

function install_gosecretsdump() {
  install_go_tool "github.com/C-Sto/gosecretsdump@latest"
}

function install_gpoddity() {
  install_uv_tool_git "gpoddity" "https://github.com/synacktiv/GPOddity.git"
}

function install_gpp_decrypt() {
  install_git_tool_venv "gpp-decrypt" "https://github.com/t0thkr1s/gpp-decrypt" "gpp-decrypt.py" "pycryptodome colorama" "yes"
}

function install_keepwn() {
  # pipx registers the entry point as "KeePwn" (capital K+P), not "keepwn"
  install_uv_tool_git "KeePwn" "https://github.com/Orange-Cyberdefense/KeePwn"
  add-history "keepwn"
}

function install_krbjack() {
  install_uv_tool "krbjack" "krbjack"
}

function install_ldaprelayscan() {
  install_git_tool "ldaprelayscan" "https://github.com/zyn3rgy/LdapRelayScan.git" "LdapRelayScan.py"
}

function install_ldeep() {
  install_uv_tool "ldeep" "ldeep"
}

function install_ldapwordlistharvester() {
  install_git_tool "LDAPWordlistHarvester" "https://github.com/p0dalirius/pyLDAPWordlistHarvester.git" "LDAPWordlistHarvester.py"
}

function install_nbtscan() {
  install_pacman_tool "nbtscan"
}

function install_passthecert() {
  # Impacket still imports pkg_resources, removed from setuptools 81+.
  python3 -m pip install --break-system-packages --quiet "setuptools<81" || return 1
  install_git_tool "passthecert" "https://github.com/AlmondOffSec/PassTheCert.git" "Python/passthecert.py"
}

function install_pcredz() {
  install_git_tool_venv "PCredz" "https://github.com/lgandx/PCredz.git" "Pcredz" "Crypto scapy" "yes"
}

function install_pygpoabuse() {
  install_uv_tool_git "pygpoabuse" "https://github.com/Hackndo/pyGPOAbuse.git"
}

function install_sccmhunter() {
  if command -v sccmhunter >/dev/null 2>&1 || command -v sccmhunter.py >/dev/null 2>&1; then
    colorecho "  ✓ sccmhunter already installed (uv)"
    add-history "sccmhunter"
    return 0
  fi
  # pipx registers the entry point as "sccmhunter.py" (from pyproject.toml console_scripts)
  install_uv_tool_git "sccmhunter.py" "https://github.com/garrettfoster13/sccmhunter.git" || return 1
  ln -sf "/root/.local/bin/sccmhunter.py" "/usr/bin/sccmhunter" 2>/dev/null || true
  add-history "sccmhunter"
}

function install_teamsphisher() {
  install_git_tool_venv "teamsphisher" "https://github.com/Octoberfest7/TeamsPhisher.git" "teamsphisher.py" "msal colorama requests" "yes"
}

function install_netexec() {
  # Ensure Rust is available (required to build NetExec native extensions)
  if ! command -v rustc >/dev/null 2>&1; then
    install_pacman_tool rust || {
      colorecho "  ✗ Warning: Failed to install rust for NetExec"
      return 1
    }
  fi

  install_uv_tool_git "netexec" "https://github.com/Pennyw0rth/NetExec" "PYO3_USE_ABI3_FORWARD_COMPATIBILITY=1" || return 1
  add-symlink "/root/.local/bin/netexec" "nxc"
  # add-aliases and add-history are already called by install_uv_tool_git
}

function install_impacket() {
  _ensure_uv || return 1

  colorecho "  → Installing impacket via uv from Git"
  retry-command 3 "uv tool install impacket" uv tool install "git+https://github.com/fortra/impacket.git" --force || {
    colorecho "  ✗ Warning: Failed to install impacket via uv"
    return 1
  }
  uv_tool_inject impacket "setuptools<81" >/dev/null 2>&1 || true

  local impacket_bin
  impacket_bin="$(uv tool dir)/impacket/bin"
  local wrapper_dir="/opt/tools/bin"
  mkdir -p "$wrapper_dir"

  local script cmd base name
  for script in "$impacket_bin"/*.py; do
    [ -x "$script" ] || continue
    cmd="$(basename "$script")"
    base="${cmd%.py}"
    for name in "$cmd" "$base" "impacket-$base"; do
      case "$name" in
      net | ping | ping6 | smbclient | split)
        # Keep system commands available under their normal names. Impacket
        # remains available through its .py and impacket- prefixed wrappers.
        rm -f "${wrapper_dir}/${name}"
        continue
        ;;
      esac
      cat >"${wrapper_dir}/${name}" <<-EOF
		#!/bin/sh
		exec "$script" "\$@"
		EOF
      chmod +x "${wrapper_dir}/${name}"
    done
  done

  add-aliases "impacket"
  add-history "impacket"
}

function install_mitm6() {
  install_uv_tool "mitm6" "mitm6"
}

function install_wsuks() {
  install_pacman_tool "nftables" || return 1
  if command -v wsuks >/dev/null 2>&1; then
    colorecho "  ✓ wsuks already installed"
    add-history "wsuks"
    return 0
  fi
  # wsuks imports the system `nftables` Python module (from the pacman package),
  # which an isolated uv tool venv cannot see; use a system-site-packages venv.
  local venv_dir="${GIT_INSTALL_DIR}/wsuks-venv"
  python3 -m venv --system-site-packages "$venv_dir" || return 1
  retry-command 3 "pip install wsuks" "$venv_dir/bin/pip" install --quiet wsuks || {
    colorecho "  ✗ Warning: Failed to install wsuks"
    return 1
  }
  add-symlink "$venv_dir/bin/wsuks" "wsuks"
  add-history "wsuks"
}

function install_aclpwn() {
  install_uv_tool_git "aclpwn" "https://github.com/fox-it/aclpwn.py"
  # aclpwn uses the legacy neo4j.v1 API and pkg_resources.
  uv_tool_inject aclpwn "neo4j<2" "setuptools<81"
}

function install_abuseacl() {
  install_uv_tool_git "abuseACL" "https://github.com/AetherBlack/abuseACL"
}

function install_lsassy() {
  install_uv_tool "lsassy" "lsassy"
}

function install_donpapi() {
  install_uv_tool_git "donpapi" "https://github.com/login-securite/DonPAPI.git"
}

function install_coercer() {
  install_uv_tool "coercer" "coercer"
}

function install_pywhisker() {
  install_uv_tool "pywhisker" "pywhisker"
}

function install_enum4linux_ng() {
  install_uv_tool_git "enum4linux-ng" "https://github.com/cddmp/enum4linux-ng.git"
}

function install_smbmap() {
  install_uv_tool "smbmap" "smbmap"
}

function install_sprayhound() {
  install_uv_tool_git "sprayhound" "https://github.com/Hackndo/sprayhound.git"
}

function install_krb5() {
  install_pacman_tool "krb5"
}

function install_openldap() {
  install_pacman_tool "openldap"
  add-history "ldapsearch"
}

# GSSAPI SASL plugin: enables Kerberos auth over LDAP/SASL (ldapsearch -Y GSSAPI,
# ldap3 / certipy / bloodyAD / netexec with -k). Library only, no binary.
function install_cyrus_sasl_gssapi() {
  install_pacman_tool "cyrus-sasl-gssapi"
}

function install_smbclientng() {
  install_uv_tool "smbclientng" "smbclientng"
}

function install_smbclient() {
  install_pacman_tool "smbclient"
  install_pacman_tool "samba"
  add-history "smbclient"
}

function install_python_pcapy() {
  install_pacman_tool "python-pcapy"
}

function install_responder() {
  install_aur_tool "responder" "responder"
  cat >/usr/local/bin/responder-http-off <<-'EOF'
	#!/bin/sh
	sed -i 's/^HTTP = On/HTTP = Off/' /usr/share/responder/Responder.conf /etc/responder/Responder.conf 2>/dev/null || true
	EOF
  cat >/usr/local/bin/responder-http-on <<-'EOF'
	#!/bin/sh
	sed -i 's/^HTTP = Off/HTTP = On/' /usr/share/responder/Responder.conf /etc/responder/Responder.conf 2>/dev/null || true
	EOF
  cat >/usr/local/bin/responder-smb-off <<-'EOF'
	#!/bin/sh
	sed -i 's/^SMB = On/SMB = Off/' /usr/share/responder/Responder.conf /etc/responder/Responder.conf 2>/dev/null || true
	EOF
  cat >/usr/local/bin/responder-smb-on <<-'EOF'
	#!/bin/sh
	sed -i 's/^SMB = Off/SMB = On/' /usr/share/responder/Responder.conf /etc/responder/Responder.conf 2>/dev/null || true
	EOF
  chmod +x /usr/local/bin/responder-http-off /usr/local/bin/responder-http-on /usr/local/bin/responder-smb-off /usr/local/bin/responder-smb-on
}

function install_rusthound_ce() {
  install_cargo_tool "rusthound-ce"
}

function install_rusthound() {
  # rusthound ships a Cargo.lock pinning time 0.3.30, which no longer compiles on
  # current Rust and which `cargo install` honours by default. Build from a clone
  # with the lock removed so cargo resolves a compilable time (0.3.5x+).
  _ensure_cargo || return 1
  if command -v rusthound >/dev/null 2>&1; then
    colorecho "  ✓ rusthound already installed (cargo)"
    add-aliases "rusthound"; add-history "rusthound"
    return 0
  fi
  local src_dir="/tmp/rusthound-src"
  rm -rf "$src_dir"
  colorecho "  → Installing rusthound via cargo (fresh dependency resolve)"
  if ! git-clone-retry "https://github.com/OPENCYBER-FR/RustHound" "$src_dir" 1 3; then
    colorecho "  ✗ Warning: Failed to clone rusthound"
    return 1
  fi
  rm -f "$src_dir/Cargo.lock"
  if ! (cd "$src_dir" && env CARGO_NET_GIT_FETCH_WITH_CLI=true cargo install --path .); then
    rm -rf "$src_dir"
    colorecho "  ✗ Warning: Failed to install rusthound"
    return 1
  fi
  rm -rf "$src_dir"
  if [ -f "/root/.cargo/bin/rusthound" ] && [ ! -f "/usr/bin/rusthound" ]; then
    ln -sf "/root/.cargo/bin/rusthound" "/usr/bin/rusthound"
  fi
  add-aliases "rusthound"; add-history "rusthound"
}

function install_bloodbash() {
  install_uv_tool_git "bloodbash" "https://github.com/DotNetRussell/BloodBash"
}

function install_adwsdomaindump() {
  install_uv_tool_git "adwsdomaindump" "https://github.com/mverschu/adwsdomaindump"
}

function install_evenmonitor() {
  install_uv_tool_git "EVENmonitor" "https://github.com/NeffIsBack/EVENmonitor"
  add-history "evenmonitor"
}

function install_gpoparser() {
  install_uv_tool_git "gpoParser" "https://github.com/synacktiv/gpoParser" || return 1
  # gpoParser's own deps clash inside its isolated venv: it requires the
  # ldap3-bleeding-edge fork, but it also depends on impacket, which pulls stable
  # ldap3. Both claim the same `ldap3` import namespace, so whichever installs
  # last wins. Drop stable ldap3 and reinstall the fork last so gpoParser's
  # imports resolve regardless of uv's resolution order.
  local tool_python
  tool_python="$(uv tool dir)/gpoparser/bin/python"
  retry-command 3 "remove conflicting gpoParser ldap3" \
    uv pip uninstall --python "$tool_python" ldap3 || return 1
  retry-command 3 "restore gpoParser ldap3 fork" \
    uv pip install --python "$tool_python" --reinstall \
      "ldap3-bleeding-edge==2.10.1.1337"
}

function install_pygoldengmsa() {
  local repo_dir="${GIT_INSTALL_DIR}/pyGoldenGMSA"
  local venv_dir="${repo_dir}/venv"

  if command -v pyGoldenGMSA >/dev/null 2>&1; then
    colorecho "  ✓ pyGoldenGMSA already installed"
    add-history "pyGoldenGMSA"
    return 0
  fi

  git-clone-retry "https://github.com/felixbillieres/pyGoldenGMSA.git" "$repo_dir" 1 || return 1
  python3 -m venv --system-site-packages "$venv_dir" || return 1
  retry-command 3 "pip install pyGoldenGMSA requirements" \
    "$venv_dir/bin/pip" install --quiet -r "$repo_dir/requirements.txt" || return 1
  mkdir -p "$GIT_BIN_DIR"
  printf '#!/bin/sh\nexec "%s/bin/python" "%s/main.py" "$@"\n' "$venv_dir" "$repo_dir" >"$GIT_BIN_DIR/pyGoldenGMSA"
  chmod +x "$GIT_BIN_DIR/pyGoldenGMSA"
  add-history "pyGoldenGMSA"
}

function install_relayinformer() {
  local repo_dir="${GIT_INSTALL_DIR}/RelayInformer"
  local python_dir="${repo_dir}/Python"
  local venv_dir="${python_dir}/venv"

  if command -v relayinformer >/dev/null 2>&1; then
    colorecho "  ✓ RelayInformer already installed"
    add-history "relayinformer"
    return 0
  fi

  git-clone-retry "https://github.com/zyn3rgy/RelayInformer.git" "$repo_dir" 1 || return 1
  python3 -m venv --system-site-packages "$venv_dir" || return 1
  retry-command 3 "pip install RelayInformer" \
    "$venv_dir/bin/pip" install --quiet --no-deps "$python_dir" || return 1
  retry-command 3 "pip install RelayInformer dependencies" \
    "$venv_dir/bin/pip" install --quiet typer msldap requests-ntlm \
    "oscrypto @ git+https://github.com/wbond/oscrypto.git@d5f3437ed24257895ae1edd9e503cfb352e635a8" || return 1
  mkdir -p "$GIT_BIN_DIR"
  ln -sf "$venv_dir/bin/relayinformer" "$GIT_BIN_DIR/relayinformer"
  add-history "relayinformer"
}

function install_snaffler_ng() {
  install_uv_tool "snaffler" "snaffler-ng[socks]" "snaffler" || return 1
  # snaffler-ng 1.6.0 uses Typer's click_type parameter, which was removed
  # from newer Typer releases.
  retry-command 3 "pin snaffler-ng Typer compatibility" \
    uv_tool_inject snaffler-ng "typer==0.15.4"
}

function install_soapy() {
  install_uv_tool_git "SOAPy" "https://github.com/logangoins/SOAPy"
}

function install_kerbrute() {
  install_go_tool "github.com/ropnop/kerbrute@latest"
}

function install_gofenrir() {
  install_go_tool "github.com/0xbbuddha/GoFenrir/cmd/gf@latest"
  add-aliases "gofenrir"
  add-history "gofenrir"
}

function install_rpcclient-ng() {
  install_go_tool "github.com/0xbbuddha/rpcclient-ng@latest"
  add-history "rpcclient-ng"
}

function install_krbrelayx() {
  install_git_tool_venv "krbrelayx" "https://github.com/dirkjanm/krbrelayx.git" "krbrelayx.py addspn.py printerbug.py dnstool.py" "setuptools<81 dnspython ldap3 ldap3-ad-auth impacket dsinternals" "yes" || return 1

  # krbrelayx still calls setAddComputerSMB(), while some Impacket versions no
  # longer expose it on the inherited config class. Keep a no-op compatibility
  # method so krbrelayx can start with the current Impacket shipped in Nihil.
  local krbrelayx_config="${GIT_INSTALL_DIR:-/usr/local/share}/krbrelayx/lib/utils/config.py"
  if [ -f "$krbrelayx_config" ] && ! grep -q "def setAddComputerSMB" "$krbrelayx_config"; then
    python3 - "$krbrelayx_config" <<-'PY'
	from pathlib import Path
	import sys

	path = Path(sys.argv[1])
	text = path.read_text()
	compat = (
	    "    def setAddComputerSMB(self, value):\n"
	    "        self.addComputerSMB = value\n\n"
	)
	if compat not in text:
	    marker = "    def setAuthOptions("
	    index = text.find(marker)
	    if index == -1:
	        raise SystemExit(f"setAuthOptions marker not found in {path}")
	    text = text[:index] + compat + text[index:]
	    path.write_text(text)
	PY
    colorecho "  ✓ Patched krbrelayx Impacket config compatibility"
  fi
}

function install_gmsadumper() {
  install_git_tool "gmsadumper" "https://github.com/micahvandeusen/gMSADumper.git" "gMSADumper.py"
}

function install_powershell() {
  install_tar_tool "powershell" \
    "https://github.com/PowerShell/PowerShell/releases/download/v{version}/powershell-{version}-linux-{arch}.tar.gz" \
    "/usr/local/share/powershell/{version}" \
    "pwsh" \
    "pwsh powershell" \
    "" \
    "7.3.4"
}

function install_ldapsearch_ad() {
  install_uv_tool "ldapsearch-ad.py" "ldapsearchad"
  add-symlink "/root/.local/bin/ldapsearch-ad.py" "ldapsearch-ad"
  add-history "ldapsearch-ad"
}

function install_windapsearch() {
  install_go_tool "github.com/ropnop/go-windapsearch/cmd/windapsearch@latest" "windapsearch"
}

function install_pywerview() {
  install_uv_tool "pywerview" "pywerview"
}

function install_finduncommonshares() {
  install_git_tool_venv "FindUncommonShares" "https://github.com/p0dalirius/pyFindUncommonShares.git" "FindUncommonShares.py" "" "yes"
}

function install_targetedkerberoast() {
  install_git_tool_venv "targetedKerberoast" "https://github.com/ShutdownRepo/targetedKerberoast" "targetedKerberoast.py" "" "yes"
}

function install_pkinittools() {
  install_git_tool_venv "PKINITtools" "https://github.com/dirkjanm/PKINITtools" "gettgtpkinit.py getnthash.py gets4uticket.py" "" "yes"
}

function install_nopac() {
  install_git_tool_venv "noPac" "https://github.com/Ridter/noPac" "noPac.py scanner.py" "" "yes"
  /usr/local/share/noPac/venv/bin/python -m pip install --quiet "setuptools<81" "impacket==0.9.24"
}

function install_petitpotam() {
  install_git_tool_venv "PetitPotam" "https://github.com/topotam/PetitPotam" "PetitPotam.py" "impacket" "yes"
}

function install_zerologon() {
  install_git_tool_venv "zerologon" "https://github.com/dirkjanm/CVE-2020-1472" "cve-2020-1472-exploit.py restorepassword.py" "impacket" "yes"
}

function install_masky() {
  install_uv_tool "masky" "masky"
}

function install_pre2k() {
  install_uv_tool_git "pre2k" "https://github.com/garrettfoster13/pre2k"
}

function install_powerview_py() {
  install_uv_tool_git "powerview" "https://github.com/aniqfakhrul/powerview.py"
  add-history "powerview.py"
}

function install_tdo_dump() {
  install_uv_tool_git "tdo-dump" "https://github.com/Goultarde/tdo_dump"
}

function install_tombstone() {
  install_uv_tool_git "tombstone" "https://github.com/Goultarde/Tombstone.py.git"
}

function install_shadowcoerce() {
  # Impacket still imports pkg_resources, removed from setuptools 81+.
  python3 -m pip install --break-system-packages --quiet "setuptools<81" || return 1
  install_git_tool "ShadowCoerce" "https://github.com/ShutdownRepo/ShadowCoerce" "shadowcoerce.py"
}

function install_dfscoerce() {
  install_git_tool "DFSCoerce" "https://github.com/Wh04m1001/DFSCoerce" "dfscoerce.py"
}

function install_manspider() {
  install_uv_tool "manspider" "man-spider"
}

function install_smtp_user_enum() {
  install_uv_tool "smtp-user-enum" "smtp-user-enum"
}

function install_ntlm_theft() {
  install_git_tool_venv "ntlm_theft" "https://github.com/Greenwolf/ntlm_theft.git" "ntlm_theft.py" "xlsxwriter" "yes"
}

# ---------------------------------------------------------------------------
# Module entry point
# ---------------------------------------------------------------------------

function install_mod_ad() {
    install_cyrus_sasl_gssapi
    install_python_pcapy
    install_selected_tools "mod_ad"
}
