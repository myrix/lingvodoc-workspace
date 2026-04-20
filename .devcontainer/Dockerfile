FROM claude-sandbox-base

USER root
RUN apt-get update && apt-get install -y --no-install-recommends \
    postgresql postgresql-client redis-server xz-utils \
    ffmpeg \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# Python 3.10 (lingvodoc backend pin — see reference/dev_mode_host.md).
# Ubuntu 24.04 ships 3.12; backend hasn't been validated on 3.11 / 3.12.
# deadsnakes PPA provides 3.10 packages for noble.
RUN apt-get update && apt-get install -y --no-install-recommends \
        software-properties-common gnupg \
    && add-apt-repository -y ppa:deadsnakes/ppa \
    && apt-get update && apt-get install -y --no-install-recommends \
        python3.10 python3.10-venv python3.10-dev \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# System dev libraries needed to build the lingvodoc backend's pinned-old deps
# from source (matplotlib 2.2.5, lxml, cryptography, psycopg2 fallback, etc.
# — most don't have wheels for Python 3.10 at the pinned versions).
# Without these, builds either crash (matplotlib's setup.py reaches an obsolete
# `platform.linux_distribution()` call when libpng-dev is missing) or fail with
# "header not found" errors.
# `unzip` here is also needed for chromedriver install below.
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential pkg-config \
        libfreetype-dev libpng-dev \
        libxml2-dev libxslt1-dev \
        libffi-dev libssl-dev \
        libpq-dev \
        unzip \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# Google Chrome + matched chromedriver — needed by the lingvodoc-tests
# Selenium suite (matches Jenkins's choice; broader webdriver tooling than
# Firefox). Chrome auto-installs its many transitive deps via apt's deb-file
# resolver. Chromedriver is fetched from the Chrome-for-Testing endpoint
# which serves a chromedriver matched to any installed Chrome version, so
# the version-pinning is implicit and self-correcting.
RUN curl -fsSLo /tmp/chrome.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb \
    && apt-get update && apt-get install -y /tmp/chrome.deb \
    && rm /tmp/chrome.deb \
    && apt-get clean && rm -rf /var/lib/apt/lists/* \
    && CHROME_VERSION=$(google-chrome --version | grep -oP '\d+\.\d+\.\d+\.\d+') \
    && curl -fsSLo /tmp/chromedriver.zip "https://storage.googleapis.com/chrome-for-testing-public/${CHROME_VERSION}/linux64/chromedriver-linux64.zip" \
    && unzip /tmp/chromedriver.zip -d /tmp/ \
    && mv /tmp/chromedriver-linux64/chromedriver /usr/local/bin/ \
    && chmod +x /usr/local/bin/chromedriver \
    && rm -rf /tmp/chromedriver.zip /tmp/chromedriver-linux64

# Apertium — base toolchain + apt repo for per-language packages. Heavy
# (hundreds of MB across lttoolbox, apertium-all-dev, hfst, cg3, etc.) but
# changes rarely, so bake into the image. The per-language parser trees
# that the backend actually reads from (/opt/apertium/apertium-<lang>/)
# are built on first container-up by 50-lingvodoc-apertium.sh and persist
# on the lingvodoc-apertium named volume. See plans/2026_04_20_apertium_install/
# rationale.md for the full split reasoning.
RUN locale-gen en_US.UTF-8 && update-locale && \
    curl -sS https://apertium.projectjj.com/apt/install-nightly.sh | bash && \
    apt-get update && apt-get install -y --no-install-recommends \
        lttoolbox apertium-all-dev apertium-lex-tools apertium-separable \
        hfst libhfst-dev cg3 cg3-dev autoconf automake libtool libfoma0 \
        zip \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

RUN sed -i 's/^local\s\+all\s\+all\s\+peer$/local all all trust/' /etc/postgresql/*/main/pg_hba.conf && \
    sed -i 's/^local\s\+all\s\+postgres\s\+peer$/local all postgres trust/' /etc/postgresql/*/main/pg_hba.conf

# /var/lib/postgresql + /var/lib/redis already exist with correct ownership
# from the postgresql / redis-server apt packages. Volume mounts on those
# paths get the image's initialized state copied in on first mount.

RUN service postgresql start && \
    until pg_isready -U postgres; do sleep 1; done && \
    createdb -U postgres lingvodoc

# Opt in to the base image's service recipes (they live dormant in
# /usr/local/bin/init.d/recipes/; only run when copied into init.d/).
RUN cp /usr/local/bin/init.d/recipes/10-postgres.sh /usr/local/bin/init.d/ && \
    cp /usr/local/bin/init.d/recipes/20-redis.sh    /usr/local/bin/init.d/

# Ory Keto binary (system-wide, image-baked). Config files (keto.yml,
# namespaces.ts) live in the bind-mounted backend repo and are installed at
# runtime by 30-keto.sh.
RUN KETO_VERSION=v26.2.0 && \
    curl -fsSL "https://github.com/ory/keto/releases/download/${KETO_VERSION}/keto_26.2.0-linux_64bit.tar.gz" \
      | tar xz -C /usr/local/bin/ keto && \
    chmod +x /usr/local/bin/keto

# Project-specific init recipes (run after 10-postgres.sh / 20-redis.sh).
# 30-keto.sh installs Keto config + starts the service.
# 40-lingvodoc-venv.sh creates / refreshes the backend dev venv on ~/.local/.
# 50-lingvodoc-apertium.sh clones + builds the 16 per-language parsers into
#   /opt/apertium (named volume), hash-gated so re-runs are sub-second.
# 99-lingvodoc.sh seeds the lingvodoc DB from /data/*.sql.xz, then
#   alembic-upgrades the schema using the venv from step 40.
COPY 30-keto.sh               /usr/local/bin/init.d/30-keto.sh
COPY 40-lingvodoc-venv.sh     /usr/local/bin/init.d/40-lingvodoc-venv.sh
COPY 50-lingvodoc-apertium.sh /usr/local/bin/init.d/50-lingvodoc-apertium.sh
COPY init-lingvodoc.sh        /usr/local/bin/init.d/99-lingvodoc.sh
RUN chmod +x /usr/local/bin/init.d/30-keto.sh \
             /usr/local/bin/init.d/40-lingvodoc-venv.sh \
             /usr/local/bin/init.d/50-lingvodoc-apertium.sh \
             /usr/local/bin/init.d/99-lingvodoc.sh

USER myrix
