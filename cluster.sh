#!/bin/bash
# Usage: bash cluster.sh up | down
# Lab cluster on one host: 2 shards x 2 replicas (ClickHouse) + 3 Keeper nodes, in podman containers.
# "down" removes only the containers, volumes, and network created here.
set -euo pipefail
cd "$(dirname "$(realpath "$0")")"
VER=26.11.24.18; NET=hs-net; PREFIX=172.30.0
SERVERS="s1r1:21 s1r2:22 s2r1:23 s2r2:24"
PWFILE=/root/ch-handson/.pw
[[ -f $PWFILE ]] || (umask 077; mkdir -p "${PWFILE%/*}"; openssl rand -hex 12 > "$PWFILE")
PW=$(cat "$PWFILE")

make_config() {
  mkdir -p conf; chmod 700 conf
  local raft="" zk="" i s n
  for i in 1 2 3; do
    raft+="<server><id>$i</id><hostname>ch-keeper$i</hostname><port>9234</port></server>"
    zk+="<node><host>ch-keeper$i</host><port>9181</port></node>"
  done
  for i in 1 2 3; do cat > conf/keeper$i.xml <<XML
<clickhouse>
  <logger><level>information</level><console>1</console></logger>
  <listen_host>0.0.0.0</listen_host>
  <keeper_server>
    <tcp_port>9181</tcp_port>
    <server_id>$i</server_id>
    <log_storage_path>/var/lib/clickhouse/coordination/log</log_storage_path>
    <snapshot_storage_path>/var/lib/clickhouse/coordination/snapshots</snapshot_storage_path>
    <coordination_settings><session_timeout_ms>10000</session_timeout_ms></coordination_settings>
    <raft_configuration>$raft</raft_configuration>
  </keeper_server>
</clickhouse>
XML
  done
  for s in $SERVERS; do n=${s%:*}; cat > conf/$n.xml <<XML
<clickhouse>
  <interserver_http_host>ch-$n</interserver_http_host>
  <max_server_memory_usage>1200000000</max_server_memory_usage>
  <macros><shard>${n:1:1}</shard><replica>$n</replica></macros>
  <zookeeper>$zk<session_timeout_ms>10000</session_timeout_ms></zookeeper>
  <remote_servers><hs_cluster>
    <secret>$PW</secret>
    <shard><internal_replication>true</internal_replication>
      <replica><host>ch-s1r1</host><port>9000</port></replica>
      <replica><host>ch-s1r2</host><port>9000</port></replica></shard>
    <shard><internal_replication>true</internal_replication>
      <replica><host>ch-s2r1</host><port>9000</port></replica>
      <replica><host>ch-s2r2</host><port>9000</port></replica></shard>
  </hs_cluster></remote_servers>
</clickhouse>
XML
  done
  (umask 077; printf 'CLICKHOUSE_USER=default\nCLICKHOUSE_PASSWORD=%s\n' "$PW" > conf/server.env)
}

case "${1:-}" in
up)
  make_config
  podman network exists $NET || podman network create --internal --subnet $PREFIX.0/24 $NET >/dev/null
  for i in 1 2 3; do
    podman run -d --name ch-keeper$i --hostname ch-keeper$i --network $NET --ip $PREFIX.1$i \
      -v "$PWD/conf/keeper$i.xml:/etc/clickhouse-keeper/keeper_config.xml:ro" -v hs-keeper$i:/var/lib/clickhouse \
      docker.io/clickhouse/clickhouse-keeper:$VER >/dev/null
  done
  for s in $SERVERS; do n=${s%:*}
    podman run -d --name ch-$n --hostname ch-$n --network $NET --ip $PREFIX.${s#*:} --ulimit nofile=262144:262144 \
      --env-file conf/server.env -v "$PWD/conf/$n.xml:/etc/clickhouse-server/config.d/cluster.xml:ro" \
      -v hs-$n:/var/lib/clickhouse docker.io/clickhouse/clickhouse-server:$VER >/dev/null
  done
  for s in $SERVERS; do n=${s%:*}
    for t in $(seq 120); do
      CLICKHOUSE_PASSWORD="$PW" clickhouse-client --host $PREFIX.${s#*:} -q "SELECT count() FROM system.zookeeper WHERE path='/'" >/dev/null 2>&1 && { echo "ch-$n ready"; continue 2; }
      sleep 0.5
    done
    echo "ch-$n NOT ready"; podman logs --tail 20 ch-$n; exit 1
  done ;;
down)
  for c in keeper1 keeper2 keeper3 s1r1 s1r2 s2r1 s2r2; do
    podman rm -f -t 2 ch-$c >/dev/null 2>&1 || true; podman volume rm hs-$c >/dev/null 2>&1 || true
  done
  podman network rm $NET >/dev/null 2>&1 || true
  rm -rf conf accepted.txt rejected.txt actual.txt ok.count stop write_loop.txt; echo "cluster removed" ;;
*) echo "usage: bash cluster.sh up|down"; exit 2 ;;
esac
