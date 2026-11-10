FROM node:24-trixie

ARG TZ=America/Edmonton
ENV TZ="$TZ"
ENV DEBIAN_FRONTEND=noninteractive
ARG USERNAME=node

# ---------------------------------------------------------------------------
# System tooling, CLI utilities, and the packages the sandbox firewall needs.
# ---------------------------------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      wget \
      git \
      git-delta \
      gh \
      openssh-client \
      gnupg2 \
      rsync \
      less \
      man-db \
      manpages \
      procps \
      psmisc \
      file \
      bc \
      unzip \
      zip \
      sudo \
      bash-completion \
      vim \
      nano \
      tmux \
      tree \
      htop \
      btop \
      ripgrep \
      ack \
      fd-find \
      bat \
      fzf \
      jq \
      sqlite3 \
      shellcheck \
      strace \
      ltrace \
      socat \
      netcat-openbsd \
      iputils-ping \
      nmap \
      bind9-dnsutils \
      iproute2 \
      iptables \
      ipset \
      aggregate \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Compilers, debuggers, build systems, and the Ruby/Python runtimes.
# Node comes from the base image.
# ---------------------------------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential \
      clang \
      lld \
      lldb \
      gdb \
      valgrind \
      cmake \
      ninja-build \
      make \
      ccache \
      autoconf \
      automake \
      libtool \
      bison \
      flex \
      nasm \
      scons \
      cscope \
      googletest \
      golang-go \
      pkg-config \
      libssl-dev \
      zlib1g-dev \
      ruby-full \
      ruby-dev \
      php-cli \
      php-mbstring \
      php-xml \
      php-curl \
      php-mysql \
      php-sqlite3 \
      php-zip \
      php-gd \
      php-intl \
      php-bcmath \
      composer \
      python3 \
      python3-dev \
      python3-venv \
      python3-pip \
      pipx \
    && apt-get clean && rm -rf /var/lib/apt/lists/* \
    && gem install --no-document bundler

# ---------------------------------------------------------------------------
# Network diagnostics, database clients, and the odds and ends you expect to
# already be on a machine. Note several of these (tcpdump, ifconfig, route,
# arp) install into /usr/sbin, which is why the profile script below puts sbin
# back on the PATH.
# ---------------------------------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
      net-tools \
      traceroute \
      iputils-tracepath \
      mtr-tiny \
      tcpdump \
      telnet \
      whois \
      lsof \
      default-mysql-client \
      postgresql-client \
      redis-tools \
      moreutils \
      pv \
      ncdu \
      entr \
      apache2-utils \
      git-lfs \
      p7zip-full \
      zstd \
      xxd \
      time \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Documents and diagrams: markup conversion, plotting, OCR, PDF wrangling.
# ---------------------------------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
      pandoc \
      graphviz \
      gnuplot-nox \
      imagemagick \
      ghostscript \
      poppler-utils \
      tesseract-ocr \
      tesseract-ocr-eng \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Locale. Debian images generate only C and C.UTF-8, but VS Code forwards the
# host's LANG/LC_* into the container, so bash warns on every prompt about a
# locale that does not exist. Generate whichever one the host is using.
# ---------------------------------------------------------------------------
ARG LOCALE=en_US.UTF-8
RUN apt-get update && apt-get install -y --no-install-recommends locales \
    && apt-get clean && rm -rf /var/lib/apt/lists/* \
    && if grep -qE "^# *${LOCALE} " /etc/locale.gen; then \
         sed -i "s/^# *\(${LOCALE} \)/\1/" /etc/locale.gen; \
       elif ! grep -qE "^${LOCALE} " /etc/locale.gen; then \
         echo "${LOCALE} UTF-8" >> /etc/locale.gen; \
       fi \
    && locale-gen \
    && locale -a
# LANG only: leaving LC_ALL unset means the host's forwarded LC_* still apply.
ENV LANG=${LOCALE}

# ---------------------------------------------------------------------------
# Repo-wide git defaults. Deliberately no user.name/user.email: VS Code copies
# the host .gitconfig into the container, and a committed devcontainer must not
# hardcode one person's identity.
# ---------------------------------------------------------------------------
RUN git config --system init.defaultBranch main \
    && git config --system pull.ff only \
    && git config --system push.default simple \
    && git config --system color.ui true \
    && git config --system safe.directory /workspace \
    && git config --system alias.lg "log --color --graph --pretty=format:'%Cred%h%Creset -%C(yellow)%d%Creset %s %Cgreen(%cr)%C(bold blue)<%an>%Creset' --abbrev-commit" \
    && git config --system alias.unstage "reset HEAD --" \
    && git config --system alias.undo-commit "reset --soft HEAD^"

# Global npm prefix owned by the container user, plus pnpm/yarn via corepack.
ENV NPM_CONFIG_PREFIX=/usr/local/share/npm-global
# Without this, the first pnpm/yarn invocation stops to ask permission to
# download the shim and hangs anything non-interactive.
ENV COREPACK_ENABLE_DOWNLOAD_PROMPT=0
RUN mkdir -p /usr/local/share/npm-global \
    && chown -R $USERNAME:$USERNAME /usr/local/share/npm-global \
    && corepack enable

# Bash history lives on a volume so it survives rebuilds.
RUN mkdir -p /commandhistory \
    && touch /commandhistory/.bash_history \
    && chown -R $USERNAME:$USERNAME /commandhistory

# Directories that get volumes mounted over them; they must exist and be owned
# by the container user first, or the volume inherits root ownership.
RUN mkdir -p /workspace \
             /opt/venv \
             /home/$USERNAME/.claude \
             /home/$USERNAME/.cargo/registry \
             /home/$USERNAME/.npm \
             /home/$USERNAME/.cache/uv \
             /home/$USERNAME/.cache/ccache \
             /home/$USERNAME/go/pkg/mod \
             /home/$USERNAME/go/bin \
             /home/$USERNAME/.local/bin \
    && chown -R $USERNAME:$USERNAME /workspace /opt/venv /home/$USERNAME

ENV DEVCONTAINER=true
ENV SHELL=/bin/bash
ENV EDITOR=vim
ENV VISUAL=vim
# /usr/lib/ccache holds compiler-named symlinks into ccache, so it has to come
# before /usr/bin for `gcc` to be cached at all.
# An always-active virtualenv, so `pip install` works without anyone reaching
# for --break-system-packages. See the uv venv step below.
ENV VIRTUAL_ENV=/opt/venv
ENV PATH=/usr/lib/ccache:/opt/venv/bin:/home/$USERNAME/.cargo/bin:/home/$USERNAME/go/bin:/home/$USERNAME/.local/bin:/usr/local/share/npm-global/bin:$PATH

WORKDIR /workspace
USER $USERNAME

# ---------------------------------------------------------------------------
# Rust: current stable via rustup, minimal profile plus the components an IDE
# and a normal workflow actually need.
# ---------------------------------------------------------------------------
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
      | sh -s -- -y --no-modify-path --profile minimal \
        -c rustfmt -c clippy -c rust-src -c rust-analyzer \
    && rustc --version && cargo --version

# uv / uvx for Python environments (Debian is PEP 668 managed, so system pip
# installs are blocked by design).
RUN curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=/home/node/.local/bin sh \
    && uv --version

# A virtualenv that is already active for every shell. Debian marks its system
# Python externally-managed (PEP 668), so a bare `pip install` fails, and the
# reflex fix is --break-system-packages -- which writes to the system Python
# *and* sidesteps any dependency policy. With an environment already active the
# error never comes up, and pip below is routed through uv so the release-age
# window applies to it.
RUN uv venv --seed /opt/venv \
    && /opt/venv/bin/python -m pip --version

# The Go tools that live in ~/go/bin on the host. Module and build caches are
# dropped afterwards: the binaries are what matter, and pkg/mod gets a volume.
RUN go install golang.org/x/tools/gopls@latest \
    && go install honnef.co/go/tools/cmd/staticcheck@latest \
    && go install github.com/fullstorydev/grpcurl/cmd/grpcurl@latest \
    && go install google.golang.org/protobuf/cmd/protoc-gen-go@latest \
    && go clean -modcache && go clean -cache \
    && gopls version

# Claude Code from the native installer rather than from npm, so that it can
# keep itself up to date. Installed via npm it cannot: the supply-chain policy
# in docker-compose.yml sets NPM_CONFIG_MIN_RELEASE_AGE, which pins any update
# to a release that is already two weeks old, and NPM_CONFIG_IGNORE_SCRIPTS,
# which skips the package's postinstall -- and that postinstall is the step
# that copies the real binary over a stub whose only behaviour is to print an
# error. The native install has its own updater and touches neither.
#
# The installer takes a channel -- stable, latest, or a pinned x.y.z -- and the
# updater then follows whichever it was installed with. `latest` keeps this the
# same as the npm default it replaces; set CLAUDE_CODE_VERSION=stable in .env
# for the slower channel.
ARG CLAUDE_CODE_VERSION=latest
RUN curl -fsSL https://claude.ai/install.sh | bash -s -- "${CLAUDE_CODE_VERSION}" \
    && claude --version

# Codex, for the OpenAI models, and native for the same reason. Its npm package
# has no postinstall, so NPM_CONFIG_IGNORE_SCRIPTS would not break it -- but
# NPM_CONFIG_MIN_RELEASE_AGE would still hold every update two weeks back, and
# the npm build has no self-updater at all: its "update" path is an error string
# telling you to reinstall by hand. The standalone build has `codex update`.
# Installs to ~/.local/bin, which is already on PATH. Adds ~330M.
ARG CODEX_VERSION=latest
RUN curl -sL https://github.com/openai/codex/releases/latest/download/install.sh \
      | env CODEX_RELEASE="${CODEX_VERSION}" bash \
    && codex --version

# ---------------------------------------------------------------------------
# Container shell config. Anything sudo can invoke has to live in the image at
# a root-owned path, never in the bind-mounted workspace.
# ---------------------------------------------------------------------------
COPY --chown=$USERNAME:$USERNAME bashrc /home/$USERNAME/.bashrc
COPY --chown=$USERNAME:$USERNAME bashrc /home/$USERNAME/.bash_profile

USER root
COPY init-firewall.sh /usr/local/bin/init-firewall.sh
COPY post-create.sh /usr/local/bin/devc-post-create.sh
COPY post-start.sh /usr/local/bin/devc-post-start.sh
COPY claude-backup.sh /usr/local/bin/devc-claude-backup.sh
COPY update-statusline.sh /usr/local/bin/update-statusline
COPY profile-path.sh /etc/profile.d/10-devc-path.sh
# Root-owned inside a venv the dev user owns, so `pip install -U pip` cannot
# quietly replace the shim with stock pip.
COPY pip-shim.sh /opt/venv/bin/pip
COPY pip-shim.sh /opt/venv/bin/pip3
RUN chmod 0644 /etc/profile.d/10-devc-path.sh \
    && chmod 0755 /opt/venv/bin/pip /opt/venv/bin/pip3 \
    && chmod 0755 /usr/local/bin/init-firewall.sh /usr/local/bin/devc-post-create.sh \
                  /usr/local/bin/devc-post-start.sh \
                  /usr/local/bin/devc-claude-backup.sh \
                  /usr/local/bin/update-statusline \
    && printf '%s\n' "$USERNAME ALL=(root) NOPASSWD: /usr/local/bin/init-firewall.sh \"\"" \
         > /etc/sudoers.d/devc-firewall \
    && chmod 0440 /etc/sudoers.d/devc-firewall \
    && visudo -cf /etc/sudoers.d/devc-firewall

# Last layer on purpose: editing the allowlist for one project rebuilds only
# this step, so every other project keeps its layer cache.
COPY allowed-domains.txt /usr/local/share/devc/allowed-domains.txt
RUN chmod 0444 /usr/local/share/devc/allowed-domains.txt

USER $USERNAME
