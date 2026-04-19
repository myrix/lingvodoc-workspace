FROM claude-sandbox-base

USER root
RUN apt-get update && apt-get install -y --no-install-recommends \
    postgresql postgresql-client redis-server xz-utils \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

RUN sed -i 's/^local\s\+all\s\+all\s\+peer$/local all all trust/' /etc/postgresql/*/main/pg_hba.conf && \
    sed -i 's/^local\s\+all\s\+postgres\s\+peer$/local all postgres trust/' /etc/postgresql/*/main/pg_hba.conf

RUN mkdir -p /var/lib/postgresql/data && chown -R postgres:postgres /var/lib/postgresql/data && \
    mkdir -p /var/lib/redis/data      && chown -R redis:redis      /var/lib/redis/data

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
# 99-lingvodoc.sh seeds the lingvodoc DB from /data/*.sql.xz.
COPY 30-keto.sh         /usr/local/bin/init.d/30-keto.sh
COPY init-lingvodoc.sh  /usr/local/bin/init.d/99-lingvodoc.sh
RUN chmod +x /usr/local/bin/init.d/30-keto.sh /usr/local/bin/init.d/99-lingvodoc.sh

USER myrix
