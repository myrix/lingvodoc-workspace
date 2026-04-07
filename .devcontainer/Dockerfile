FROM claude-sandbox-base

USER root
RUN apt-get update && apt-get install -y --no-install-recommends \
    postgresql postgresql-client redis-server \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

RUN sed -i 's/^local\s\+all\s\+all\s\+peer$/local all all trust/' /etc/postgresql/*/main/pg_hba.conf && \
    sed -i 's/^local\s\+all\s\+postgres\s\+peer$/local all postgres trust/' /etc/postgresql/*/main/pg_hba.conf

RUN mkdir -p /var/lib/postgresql/data && chown -R postgres:postgres /var/lib/postgresql/data && \
    mkdir -p /var/lib/redis/data      && chown -R redis:redis      /var/lib/redis/data

USER myrix
