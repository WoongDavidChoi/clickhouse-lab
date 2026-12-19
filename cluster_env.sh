# Usage: source cluster_env.sh   (helpers for scenarios 10-12)
ACCEPTED=$PWD/accepted.txt; REJECTED=$PWD/rejected.txt
declare -A IP=([s1r1]=172.30.0.21 [s1r2]=172.30.0.22 [s2r1]=172.30.0.23 [s2r2]=172.30.0.24)
# The server sandboxes itself, so "podman exec" cannot enter its container. Connect over the lab network instead.
client() { local n=$1; shift; CLICKHOUSE_PASSWORD="$(cat /root/ch-handson/.pw)" clickhouse-client --host "${IP[$n]}" "$@"; }
# q NODE ...: run a query on one node, for example: q s1r1 -q "SELECT 1"
q() { local n=$1; shift; client $n --format PrettyCompactMonoBlock "$@"; }
# val NODE SQL: print a plain value
val() { client $1 --receive_timeout 60 -q "$2" 2>/dev/null; }
# wait_for LABEL SECONDS CONDITION: poll until the condition is true and print how long it took
wait_for() {
  local t0=$(date +%s%N) end=$((SECONDS+$2))
  until eval "$3"; do (( SECONDS > end )) && { echo "$1: TIMEOUT after $2s"; return 1; }; sleep 0.1; done
  echo "$1: $(( ($(date +%s%N)-t0)/1000000 )) ms"
}
# ins NODE BATCH ROWS [client options]: insert rows that belong to the node's shard and record the outcome
ins() {
  local n=$1 b=$2 r=$3 out; shift 3
  if out=$(client $n "$@" -q "
    INSERT INTO hs_dist.events_local
    SELECT $b * 1000000 + number, toDateTime('2026-12-15 00:00:00','UTC') + number % 86400, number, 'KR', 'view', 0
    FROM numbers(1000000) WHERE cityHash64(toUInt32(number)) % 2 = ${n:1:1} - 1 LIMIT $r" 2>&1); then
    echo "$b $r" >> "$ACCEPTED"; echo "batch $b via $n: ACCEPTED ($r rows)"
  else
    echo "$b $r" >> "$REJECTED"; echo "batch $b via $n: REJECTED $(grep -oE '\([A-Z_]{5,}\)' <<<"$out" | tail -1 | grep . || head -c 200 <<<"$out")"; return 1
  fi
}
# keepers: show the role of each Keeper node
keeper_state() {
  local r; r=$(timeout 2 bash -c "exec 3<>/dev/tcp/172.30.0.1$1/9181 && echo mntr >&3 && cat <&3" 2>/dev/null)
  if grep -q zk_server_state <<<"$r"; then awk '/zk_server_state/{print $2}' <<<"$r"
  elif [[ -n $r ]]; then echo "running, no quorum"; else echo down; fi
}
keepers() { local i; for i in 1 2 3; do echo "ch-keeper$i: $(keeper_state $i)"; done; }
keeper_leader() { local i; for i in 1 2 3; do [[ $(keeper_state $i) == leader ]] && echo $i; done; }
# net_cut / net_heal NODE: drop all packets of one container, except its own loopback and the host (172.30.0.1) we query from
net_cut() {
  nsenter -t "$(podman inspect -f '{{.State.Pid}}' ch-$1)" -n nft -f - <<'NFT'
table inet hs_cut {
  chain in  { type filter hook input priority 0; policy drop; iif lo accept; ip saddr 172.30.0.1 accept; }
  chain out { type filter hook output priority 0; policy drop; oif lo accept; ip daddr 172.30.0.1 accept; }
}
NFT
}
net_heal() { nsenter -t "$(podman inspect -f '{{.State.Pid}}' ch-$1)" -n nft delete table inet hs_cut; }
# replicas_equal A B: true when both replicas hold identical data
fp() { val $1 "SELECT count(), sum(cityHash64(*)) FROM hs_dist.events_local"; }
replicas_equal() { local a b; a=$(fp $1); b=$(fp $2); [[ -n $a && $a == "$b" ]]; }
# probe_reads NODE COUNT: run the same distributed query repeatedly and summarize
probe_reads() {
  local ok=0 fail=0 max=0 i t0 ms
  for i in $(seq $2); do t0=$(date +%s%N)
    if [[ -n $(val $1 "SELECT count() FROM hs_dist.events") ]]; then ok=$((ok+1)); else fail=$((fail+1)); fi
    ms=$(( ($(date +%s%N)-t0)/1000000 )); (( ms > max )) && max=$ms
  done; echo "distributed reads via $1: ok=$ok failed=$fail slowest=${max} ms"
}
# write_loop NODE FIRST_BATCH: insert small batches until the file "stop" appears
write_loop() {
  local b=$2 last=$(date +%s%N) now gap max=0 ok=0 bad=0; rm -f stop; : > ok.count
  local end=$((SECONDS+120)); while [[ ! -e stop ]] && (( SECONDS < end )); do
    if ins $1 $b 100 >/dev/null; then now=$(date +%s%N); gap=$(( (now-last)/1000000 )); (( gap > max )) && max=$gap; last=$now; ok=$((ok+1)); echo $b >> ok.count; else bad=$((bad+1)); fi
    b=$((b+1))
  done; echo "writes: accepted=$ok rejected=$bad longest gap between accepted writes=${max} ms"
}
echo "cluster helpers ready"
