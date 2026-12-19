# Usage: source resume.sh
# Prepares the helpers used in this lab. Run it again in every new terminal.
ch() { clickhouse-client --format PrettyCompactMonoBlock "$@"; }
PWFILE=/root/ch-handson/.pw   # random password for the lab user hs_analyst
[[ -f $PWFILE ]] || (umask 077; mkdir -p "${PWFILE%/*}"; openssl rand -hex 12 > "$PWFILE")
PW=$(cat "$PWFILE")
URL=http://localhost:8123
echo "Ready: ClickHouse $(clickhouse-client -q 'SELECT version()')"
