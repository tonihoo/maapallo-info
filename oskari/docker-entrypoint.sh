#!/bin/bash
set -euo pipefail

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:-oskaridb}"
DB_USER="${DB_USER:-oskari}"
DB_PASSWORD="${DB_PASSWORD:-oskari}"
OSKARI_DOMAIN="${OSKARI_DOMAIN:-http://localhost:8080}"
OSKARI_SECURE="${OSKARI_SECURE:-false}"

if ! [[ "$DB_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "Invalid DB_HOST" >&2
  exit 1
fi
if ! [[ "$DB_PORT" =~ ^[0-9]+$ ]]; then
  echo "Invalid DB_PORT" >&2
  exit 1
fi
if ! [[ "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]]; then
  echo "Invalid DB_NAME" >&2
  exit 1
fi
if ! [[ "$DB_USER" =~ ^[A-Za-z0-9_]+$ ]]; then
  echo "Invalid DB_USER" >&2
  exit 1
fi

sql_escape() {
  printf '%s' "$1" | sed "s/'/''/g"
}

sed_escape() {
  printf '%s' "$1" | sed -e 's/[\\|&]/\\&/g'
}

# Azure Database for PostgreSQL rejects non-SSL clients. The JDBC driver
# defaults to sslmode=disable, unlike psql which prefers SSL.
DB_SSLMODE="${DB_SSLMODE:-}"
if [ -z "$DB_SSLMODE" ] && [[ "$DB_HOST" == *.postgres.database.azure.com ]]; then
  DB_SSLMODE=require
fi
case "$DB_SSLMODE" in
  ""|disable|allow|prefer|require|verify-ca|verify-full) ;;
  *)
    echo "Invalid DB_SSLMODE" >&2
    exit 1
    ;;
esac
JDBC_URL="jdbc:postgresql://${DB_HOST}:${DB_PORT}/${DB_NAME}"
if [ -n "$DB_SSLMODE" ]; then
  JDBC_URL="${JDBC_URL}?sslmode=${DB_SSLMODE}"
fi

PROPS=/usr/local/tomcat/lib/oskari-ext.properties
sed -i "s|^db.url=.*|db.url=$(sed_escape "$JDBC_URL")|" "$PROPS"
sed -i "s|^db.username=.*|db.username=${DB_USER}|" "$PROPS"
sed -i "s|^db.password=.*|db.password=$(sed_escape "$DB_PASSWORD")|" "$PROPS"
sed -i "s|^oskari.domain=.*|oskari.domain=$(sed_escape "$OSKARI_DOMAIN")|" "$PROPS"

if [ "$OSKARI_SECURE" = "true" ]; then
  sed -i 's/scheme="http" secure="false"/scheme="https" secure="true"/' /usr/local/tomcat/conf/server.xml
fi

# Nginx owns the published port. Tomcat stays on the loopback port behind it.
sed -i 's/<Connector port="8080"/<Connector port="8081"/' /usr/local/tomcat/conf/server.xml

if [ -n "${BASIC_AUTH_USERNAME:-}" ] && [ -n "${BASIC_AUTH_PASSWORD:-}" ]; then
  HASH=$(openssl passwd -apr1 "$BASIC_AUTH_PASSWORD")
  printf '%s:%s\n' "$BASIC_AUTH_USERNAME" "$HASH" > /etc/nginx/.htpasswd
  echo "Basic auth enabled for user ${BASIC_AUTH_USERNAME}"
  sed 's|#AUTH#|auth_basic "Restricted";\n    auth_basic_user_file /etc/nginx/.htpasswd;|' /opt/nginx.conf.template > /etc/nginx/conf.d/default.conf
else
  sed 's|#AUTH#||' /opt/nginx.conf.template > /etc/nginx/conf.d/default.conf
fi
rm -f /etc/nginx/sites-enabled/default

echo "Waiting for PostgreSQL at ${DB_HOST}:${DB_PORT}"
ready=0
for _ in $(seq 1 60); do
  if timeout 2 bash -c "echo >/dev/tcp/${DB_HOST}/${DB_PORT}" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 2
done
if [ "$ready" != "1" ]; then
  echo "PostgreSQL did not become reachable" >&2
  exit 1
fi

if [ -n "${POSTGRES_SUPERUSER:-}" ]; then
  export PGPASSWORD="${POSTGRES_SUPERPASSWORD:-}"
  USER_SQL=$(sql_escape "$DB_USER")
  PASS_SQL=$(sql_escape "$DB_PASSWORD")
  psql -h "$DB_HOST" -p "$DB_PORT" -U "$POSTGRES_SUPERUSER" -d postgres -v ON_ERROR_STOP=1 <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${USER_SQL}') THEN
    CREATE ROLE ${USER_SQL} LOGIN PASSWORD '${PASS_SQL}';
  END IF;
END
\$\$;
SQL
  EXISTS_DB=$(psql -h "$DB_HOST" -p "$DB_PORT" -U "$POSTGRES_SUPERUSER" -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='${DB_NAME}'")
  if [ "$EXISTS_DB" != "1" ]; then
    psql -h "$DB_HOST" -p "$DB_PORT" -U "$POSTGRES_SUPERUSER" -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE ${DB_NAME} OWNER ${DB_USER}"
  fi
  psql -h "$DB_HOST" -p "$DB_PORT" -U "$POSTGRES_SUPERUSER" -d "$DB_NAME" -v ON_ERROR_STOP=1 <<SQL
CREATE EXTENSION IF NOT EXISTS postgis;
CREATE EXTENSION IF NOT EXISTS postgis_topology;
GRANT ALL ON SCHEMA public TO ${DB_USER};
SQL
  unset PGPASSWORD
fi

# Open the globe when the visitor does not ask for a specific view.
# The view id differs between databases, and the view does not exist until
# the first migration has run.
if [ -n "${DB_SSLMODE:-}" ]; then
  export PGSSLMODE="$DB_SSLMODE"
fi
VIEW_ID=$(PGPASSWORD="$DB_PASSWORD" psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -tAc \
  "SELECT id FROM oskari_appsetup WHERE application = 'geoportal-3d' AND type = 'DEFAULT' ORDER BY id DESC LIMIT 1" 2>/dev/null || true)
VIEW_ID=$(printf '%s' "$VIEW_ID" | tr -d '[:space:]')
if [[ "$VIEW_ID" =~ ^[0-9]+$ ]]; then
  sed -i "s|^view.default=.*|view.default=${VIEW_ID}|" "$PROPS"
  echo "Default map view is the 3D view ${VIEW_ID}"
fi

if ! grep -q '^statistics.unsd.read.timeout=' "$PROPS"; then
  printf '\nstatistics.unsd.read.timeout=60000\n' >> "$PROPS"
fi

# Oskari's UN client asks for 2500-row pages and gives up after its read
# timeout, which leaves the theme-map indicator list empty. The proxy
# answers that listing from a small sample and fetches a chosen year in
# smaller pages. The datasource rows are created by the sample migration,
# so point them at the proxy on each start once the table exists.
python3 /opt/unsd-proxy.py >>/tmp/unsd-proxy.log 2>&1 &
echo "UN SDG proxy listening on 127.0.0.1:8092"
# Admin imports become catalogue layers so Tasojen oikeudet can publish them.
if PGPASSWORD="$DB_PASSWORD" psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 \
  -f /opt/publish-admin-layers.sql >/tmp/publish-admin-layers.log 2>&1; then
  echo "Admin layer publish SQL applied"
else
  echo "Admin layer publish SQL failed:"
  cat /tmp/publish-admin-layers.log
fi
# Printout is in the frontend build, but the World views were saved without it.
if PGPASSWORD="$DB_PASSWORD" psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 \
  -f /opt/enable-printout.sql >/tmp/enable-printout.log 2>&1; then
  echo "Printout bundle SQL applied"
else
  echo "Printout bundle SQL failed:"
  cat /tmp/enable-printout.log
fi
PGPASSWORD="$DB_PASSWORD" psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -c \
  "UPDATE oskari_statistical_datasource SET config = ((COALESCE(NULLIF(config, ''), '{}')::jsonb) || '{\"url\":\"http://127.0.0.1:8092/sdg\"}'::jsonb)::text WHERE plugin = 'UNSD';" \
  >/dev/null 2>&1 || true

redis-server --daemonize yes --bind 127.0.0.1 --port 6379 --protected-mode yes --save "" --appendonly no --dir /tmp --logfile /tmp/redis.log
nginx

cd /usr/local/tomcat
mkdir -p logs temp work
# 3 GiB container. 2 GiB heap leaves room for nginx, Redis, the UN proxy,
# and the page cache that holds the GeoJSON files under /data.
export JAVA_OPTS="${JAVA_OPTS:--Xms512m -Xmx2048m -Djava.awt.headless=true -Djava.io.tmpdir=/usr/local/tomcat/temp}"

exec catalina.sh run
