# Package build container: Debian 13 trixie with trixie-backports enabled.
# tools/base-image pins it by digest (the daily check moves it); run.sh passes it in
ARG BASE=debian:trixie
FROM ${BASE}
RUN echo 'Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie-backports\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.pgp' > /etc/apt/sources.list.d/backports.sources \
    && apt-get update && apt-get install -y --no-install-recommends \
       build-essential devscripts debhelper equivs fakeroot bats git curl ca-certificates python3 xz-utils gnupg apt-utils fontconfig jq file appstream appstream-compose grub-common \
    && rm -rf /var/lib/apt/lists/* && touch /.roninos-build
RUN git config --system --add safe.directory '*'
