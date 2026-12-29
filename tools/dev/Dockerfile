# Development/test container for RoninOS tools: bats, gitleaks, apt tooling.
# tools/base-image pins it by digest (a pull request moves it: the kernel is built from it); run.sh passes it in
ARG BASE=debian:trixie
FROM ${BASE}
ARG GITLEAKS_VERSION=8.30.1
ARG GITLEAKS_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
RUN apt-get update && apt-get install -y --no-install-recommends \
      bats git curl ca-certificates gnupg apt-utils dpkg-dev xorriso python3 jq xz-utils fontconfig gdisk b3sum \
    && rm -rf /var/lib/apt/lists/*
RUN curl -fsSLo /tmp/gl.tgz "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" \
    && echo "${GITLEAKS_SHA256}  /tmp/gl.tgz" | sha256sum -c - \
    && tar -xzf /tmp/gl.tgz -C /usr/local/bin gitleaks && rm /tmp/gl.tgz
# actionlint: every workflow is one GitHub accepts (tests/workflows.bats)
ARG ACTIONLINT_VERSION=1.7.12
ARG ACTIONLINT_SHA256=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
RUN curl -fsSLo /tmp/al.tgz "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_linux_amd64.tar.gz" \
    && echo "${ACTIONLINT_SHA256}  /tmp/al.tgz" | sha256sum -c - \
    && tar -xzf /tmp/al.tgz -C /usr/local/bin actionlint && rm /tmp/al.tgz
RUN git config --system --add safe.directory '*'
