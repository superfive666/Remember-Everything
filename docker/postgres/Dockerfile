# PostgreSQL with the pgvector (vector search) and Apache AGE (graph) extensions.
# Both come from the PostgreSQL project's own apt repository (PGDG), which the
# official postgres image already has configured.
ARG PG_VERSION=19
FROM postgres:${PG_VERSION}-bookworm

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      "postgresql-${PG_MAJOR}-pgvector" \
      "postgresql-${PG_MAJOR}-age" \
 && rm -rf /var/lib/apt/lists/*

# Enabled in the application database when the data directory is first created.
COPY init-extensions.sql /docker-entrypoint-initdb.d/10-extensions.sql

CMD ["postgres", "-c", "shared_preload_libraries=age"]
