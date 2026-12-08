#!/bin/bash
# Creates the TRAC database, login and database user on the MSSQL server.
# Idempotent: safe to run on every upgrade. An existing login gets its password
# reset to TUD_DATABASE_PASSWORD, so .env stays the source of truth.
#
# Runs in a one-shot container from the mssql/server image (for sqlcmd), see
# podman/README.md. Needs in the environment:
#   MSSQL_SA_PASSWORD   (podman secret trac-mssql-sa-password)
#   TUD_DATABASE_NAME, TUD_DATABASE_USER, TUD_DATABASE_PASSWORD   (from .env)
#   TUD_DATABASE_HOST   (optional, default: db)
# This is the podman version of the mssql-init service in docker-compose.dev.mssql.yml.
set -euo pipefail

for v in MSSQL_SA_PASSWORD TUD_DATABASE_NAME TUD_DATABASE_USER TUD_DATABASE_PASSWORD; do
    if [ -z "${!v:-}" ]; then
        echo "ERROR: $v is not set." >&2
        exit 1
    fi
done
host=${TUD_DATABASE_HOST:-db}

# Newer images ship mssql-tools18, older 2022 images only mssql-tools.
if [ -x /opt/mssql-tools18/bin/sqlcmd ]; then
    sqlcmd=(/opt/mssql-tools18/bin/sqlcmd -C)
else
    sqlcmd=(/opt/mssql-tools/bin/sqlcmd)
fi
# Password via env, not -P, so it does not show up in the process list.
export SQLCMDPASSWORD=$MSSQL_SA_PASSWORD
run() { "${sqlcmd[@]}" -S "$host" -U sa -b "$@"; }

# Quote for T-SQL: ]] inside [identifiers], '' inside N'strings'.
ident() { printf '[%s]' "${1//]/]]}"; }
str() { local q="'"; printf "N'%s'" "${1//$q/$q$q}"; }

db_i=$(ident "$TUD_DATABASE_NAME");   db_s=$(str "$TUD_DATABASE_NAME")
user_i=$(ident "$TUD_DATABASE_USER"); user_s=$(str "$TUD_DATABASE_USER")
pass_s=$(str "$TUD_DATABASE_PASSWORD")

for i in $(seq 1 60); do
    run -Q "SELECT 1" >/dev/null 2>&1 && break
    [ "$i" = 60 ] && { echo "ERROR: SQL Server at '$host' did not become ready." >&2; exit 1; }
    echo "Waiting for SQL Server at '$host' ($i/60)..."
    sleep 2
done

echo "Creating database $db_i and login/user $user_i if missing..."
run -Q "IF DB_ID($db_s) IS NULL CREATE DATABASE $db_i;"
run -Q "IF SUSER_ID($user_s) IS NULL
            CREATE LOGIN $user_i WITH PASSWORD = $pass_s, CHECK_POLICY = ON, DEFAULT_DATABASE = $db_i;
        ELSE
            ALTER LOGIN $user_i WITH PASSWORD = $pass_s, CHECK_POLICY = ON;"
run -d "$TUD_DATABASE_NAME" -Q "
        IF DATABASE_PRINCIPAL_ID($user_s) IS NULL
            CREATE USER $user_i FOR LOGIN $user_i;
        IF IS_ROLEMEMBER(N'db_owner', $user_s) = 0
            ALTER ROLE [db_owner] ADD MEMBER $user_i;"
echo "MSSQL init done."
