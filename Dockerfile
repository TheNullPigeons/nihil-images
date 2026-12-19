# Author: Nihil Project
# The whole flock. Every tool, every module.

FROM archlinux:latest

ARG TAG="local"
ARG VERSION="local"
ARG BUILD_DATE="n/a"
ARG NIHIL_AUDIT=0
ENV NIHIL_AUDIT=${NIHIL_AUDIT}

LABEL org.nihil.tag="${TAG}"
LABEL org.nihil.version="${VERSION}"
LABEL org.nihil.build_date="${BUILD_DATE}"
LABEL org.nihil.app="Nihil"
LABEL org.nihil.systemd="1"
LABEL org.nihil.variant="full"

COPY build /opt/nihil/build/
COPY runtime /opt/nihil/runtime/
RUN chmod +x /opt/nihil/runtime/entrypoint.sh /opt/nihil/runtime/load_my_resources.sh /opt/nihil/runtime/browser_ui.sh

WORKDIR /opt/nihil/build
SHELL ["/bin/bash", "-c"]

RUN --mount=type=secret,id=github_token chmod +x entrypoint.sh && \
    ./entrypoint.sh package_base && \
    ./entrypoint.sh install_core_tools && \
    ./entrypoint.sh install_mod_ad && \
    ./entrypoint.sh install_mod_c2 && \
    ./entrypoint.sh install_mod_web && \
    ./entrypoint.sh install_mod_osint && \
    ./entrypoint.sh install_mod_pwn && \
    ./entrypoint.sh install_mod_network && \
    ./entrypoint.sh install_mod_credential && \
    ./entrypoint.sh install_mod_misc && \
    ./entrypoint.sh install_mod_reverse && \
    ./entrypoint.sh install_mod_crypto && \
    ./entrypoint.sh install_mod_forensics && \
    ./entrypoint.sh install_mod_hunt && \
    ./entrypoint.sh install_mod_dfir && \
    ./entrypoint.sh install_mod_mobile && \
    ./entrypoint.sh install_mod_wordlists && \
    ./entrypoint.sh healthcheck core_tools mod_ad mod_web mod_osint mod_network mod_credential mod_pwn mod_c2 mod_misc mod_reverse mod_crypto mod_forensics mod_hunt mod_dfir mod_mobile mod_wordlists && \
    ./entrypoint.sh post_install

# Single source of the tool dirs PATH: every shell and `docker exec` inherits it.
# Java and Perl dirs come from /etc/profile.d, which only login shells read.
ENV PATH="/root/go/bin:/opt/tools/bin:/root/.local/bin:/root/.cargo/bin:${PATH}:/usr/lib/jvm/default/bin:/usr/bin/site_perl:/usr/bin/vendor_perl:/usr/bin/core_perl"

WORKDIR /workspace
SHELL ["/usr/bin/zsh", "-c"]
ENTRYPOINT ["/opt/nihil/runtime/entrypoint.sh"]
