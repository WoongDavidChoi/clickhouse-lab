# 12. Failure Injection

Break a replica, the network, and Keeper on purpose, then check behavior and recovery.

## At a glance

| Failure | Reads | Writes | Recovery |
|---|---|---|---|
| One replica killed | OK (40/40) | OK | About 2.2 s after restart |
| One replica cut off from the network | OK (10/10) | OK on the other replica, rejected on the isolated one | About 1.2 s after reconnecting |
| Keeper leader killed | Not measured | Delayed up to 6.7 s, none rejected | New leader in about 2.2 s |
| Keeper majority lost | OK (10/10) | **All rejected** | Majority back in about 4.2 s, then writes succeed at once |
| A whole shard lost | **Failed** | Not measured | About 1.4 s after restart |

**Final result:** all 30 batches (103,700 rows) that were reported as successful are still there. 0 rows lost, 0 duplicated.

> Times were measured once in this environment. The Keeper session timeout is set to 10 seconds, and detection time depends on it. The kill tests stop only the process and leave the disk intact.

## 12-1. Record the state before any failure

**Input**

```bash
rm -f "$ACCEPTED" "$REJECTED"
BASE=$(val s1r1 "SELECT count() FROM hs_dist.events"); echo "rows before the tests: $BASE"
probe_reads s1r1 10
keepers
```

**Output**

```text
rows before the tests: 10000000
distributed reads via s1r1: ok=10 failed=0 slowest=88 ms
ch-keeper1: follower
ch-keeper2: leader
ch-keeper3: follower
```

**Explanation**

This records a baseline. From here on, `ins` logs whether each batch succeeded or failed, and 12-11 compares that log with the actual data.

## 12-2. Kill a replica

**Input**

```bash
podman kill -s KILL ch-s1r2
probe_reads s1r1 20
probe_reads s2r1 20
ins s1r1 101 50000
```

**Output**

```text
ch-s1r2
distributed reads via s1r1: ok=20 failed=0 slowest=93 ms
distributed reads via s2r1: ok=20 failed=0 slowest=148 ms
batch 101 via s1r1: ACCEPTED (50000 rows)
```

**Explanation**

`SIGKILL` stopped s1r2 with no chance to shut down cleanly. All 40 distributed reads from two nodes succeeded, because ClickHouse switched to the surviving replica, s1r1. A write to s1r1 also succeeded.

## 12-3. Check the surviving replica and a quorum write

**Input**

```bash
wait_for "Keeper noticed the lost replica" 60 '[[ $(val s1r1 "SELECT active_replicas FROM system.replicas WHERE table='"'events_local'"'") == 1 ]]'
q s1r1 -q "SELECT replica_name, active_replicas, total_replicas, is_readonly FROM system.replicas WHERE table='events_local'"
ins s1r1 102 1000 --insert_quorum 2
```

**Output**

```text
Keeper noticed the lost replica: 5791 ms
   ┌─replica_name─┬─active_replicas─┬─total_replicas─┬─is_readonly─┐
1. │ s1r1         │               1 │              2 │           0 │
   └──────────────┴─────────────────┴────────────────┴─────────────┘
batch 102 via s1r1: REJECTED (TOO_FEW_LIVE_REPLICAS)
```

**Explanation**

Keeper does not notice at once. `active_replicas` fell to 1 only after the session expired. The 5.8 seconds shown here is counted from the end of the reads in 12-2.

`insert_quorum = 2` reports success only when two replicas have the data. Only one was alive, so the write was rejected with `TOO_FEW_LIVE_REPLICAS`, as intended.

| Setting | Advantage | Drawback |
|---|---|---|
| Default | Writes work with only one replica left | If that replica loses its disk before replication, the data is lost |
| `insert_quorum = 2` | Successful data exists in two places | One failed replica stops writes |

## 12-4. Bring the replica back

**Input**

```bash
podman start ch-s1r2
wait_for "s1r2 caught up with s1r1" 120 'replicas_equal s1r1 s1r2'
for n in s1r1 s1r2; do echo "$n: $(fp $n)"; done
```

**Output**

```text
ch-s1r2
s1r2 caught up with s1r1: 2173 ms
s1r1: 5046500	9945036021191810770
s1r2: 5046500	9945036021191810770
```

**Explanation**

After the restart, s1r2 automatically fetched the 50,000 rows it had missed. About 2.2 seconds later its row count and checksum matched s1r1. No recovery command was needed.

## 12-5. Cut a replica off from the network

**Input**

```bash
net_cut s2r2
ins s2r1 103 50000
probe_reads s1r1 10
wait_for "s2r2 became read-only" 90 '[[ $(val s2r2 "SELECT is_readonly FROM system.replicas WHERE table='"'events_local'"'") == 1 ]]'
echo "s2r1 rows: $(val s2r1 'SELECT count() FROM hs_dist.events_local')"
echo "s2r2 rows: $(val s2r2 'SELECT count() FROM hs_dist.events_local')  (isolated)"
ins s2r2 104 1000 --insert_keeper_max_retries 0
```

**Output**

```text
batch 103 via s2r1: ACCEPTED (50000 rows)
distributed reads via s1r1: ok=10 failed=0 slowest=138 ms
s2r2 became read-only: 9040 ms
s2r1 rows: 5053500
s2r2 rows: 5003500  (isolated)
batch 104 via s2r2: REJECTED (TABLE_IS_READ_ONLY)
```

**Explanation**

All packets to and from s2r2 were dropped to simulate a network failure. Only the path from the host was left open, so that we could inspect the node.

- Distributed reads all succeeded because s2r1 handled them.
- s2r2 lost contact with Keeper, became read-only, and rejected writes. This **stops the two replicas from collecting different data**.
- **Querying s2r2 directly returns old data, 50,000 rows short, with no error.** If you use a load balancer, check `/replicas_status`, which covers replication delay, as well as `/ping`.

## 12-6. Restore the network

**Input**

```bash
net_heal s2r2
wait_for "s2r2 caught up with s2r1" 180 'replicas_equal s2r1 s2r2'
for n in s2r1 s2r2; do echo "$n: $(fp $n)"; done
```

**Output**

```text
s2r2 caught up with s2r1: 1199 ms
s2r1: 5053500	4575301812929909486
s2r2: 5053500	4575301812929909486
```

**Explanation**

Once the network was back, s2r2 caught up in about 1.2 seconds and the checksums matched.

## 12-7. Kill the Keeper leader during writes

**Input**

```bash
L1=$(keeper_leader); echo "leader before: ch-keeper$L1"
rm -f ok.count stop; write_loop s1r1 200 > write_loop.txt & WL=$!
wait_for "5 writes accepted before the failure" 60 '(( $(cat ok.count 2>/dev/null | wc -l) >= 5 ))'
podman kill -s KILL ch-keeper$L1
wait_for "new leader elected" 60 '[[ -n $(keeper_leader) ]]'
N=$(wc -l < ok.count); wait_for "20 more writes accepted" 60 '(( $(wc -l < ok.count) >= N + 20 ))'
touch stop; wait $WL; cat write_loop.txt
keepers
```

**Output**

```text
leader before: ch-keeper2
5 writes accepted before the failure: 988 ms
ch-keeper2
new leader elected: 2190 ms
20 more writes accepted: 6984 ms
writes: accepted=27 rejected=0 longest gap between accepted writes=6707 ms
ch-keeper1: follower
ch-keeper2: down
ch-keeper3: leader
```

**Explanation**

The leader was killed while batches of 100 rows were being written continuously.

- The two remaining nodes are a majority, so they elected a new leader.
- **No write was rejected, but one waited about 6.7 seconds**, because ClickHouse retries Keeper operations internally.

An application with a shorter timeout may see this as a failure. In that case, send the same data again (10-10).

## 12-8. Take away the Keeper majority

**Input**

```bash
L2=$(keeper_leader); podman kill -s KILL ch-keeper$L2
wait_for "the last Keeper node lost quorum" 60 '[[ $(keepers | grep -cE "leader|follower") == 0 ]]'
keepers
wait_for "s1r1 became read-only" 90 '[[ $(val s1r1 "SELECT is_readonly FROM system.replicas WHERE table='"'events_local'"'") == 1 ]]'
probe_reads s1r1 10
ins s1r1 105 1000 --insert_keeper_max_retries 0
q s1r1 --distributed_ddl_task_timeout 5 -q "CREATE TABLE hs_dist.no_quorum ON CLUSTER hs_cluster (id UInt32) ENGINE = Memory" 2>&1 | cut -c1-200 | head -2
```

**Output**

```text
ch-keeper3
the last Keeper node lost quorum: 8203 ms
ch-keeper1: running, no quorum
ch-keeper2: down
ch-keeper3: down
s1r1 became read-only: 83 ms
distributed reads via s1r1: ok=10 failed=0 slowest=98 ms
batch 105 via s1r1: REJECTED (TABLE_IS_READ_ONLY)
Received exception from server (version 26.11.24):
Code: 999. DB::Exception: Received from 172.30.0.21:9000. Coordination::Exception. Coordination::Exception: All connection tries failed while connecting to ZooKeeper. nodes: 172.30.0.11:9181
```

**Explanation**

A second Keeper node was killed, leaving one. Without a majority, the last node stops serving requests too (`running, no quorum`).

| Operation | Result |
|---|---|
| Reads | OK (10/10) |
| Writes to a replicated table | Rejected with `TABLE_IS_READ_ONLY` |
| `ON CLUSTER` DDL | Failed because Keeper was unreachable |

**Reads continue even when Keeper is down**, because the data is on the ClickHouse nodes.

## 12-9. Recover Keeper

**Input**

```bash
podman start ch-keeper$L2
wait_for "quorum restored (2 of 3)" 90 '[[ -n $(keeper_leader) ]]'
wait_for "first accepted write" 120 'ins s1r1 106 1000 >/dev/null'
podman start ch-keeper$L1
wait_for "all three Keeper nodes serving" 90 '[[ $(keepers | grep -cE "leader|follower") == 3 ]]'
keepers
```

**Output**

```text
ch-keeper3
quorum restored (2 of 3): 4222 ms
first accepted write: 128 ms
ch-keeper2
all three Keeper nodes serving: 1109 ms
ch-keeper1: leader
ch-keeper2: follower
ch-keeper3: follower
```

**Explanation**

Restarting one node brought the count to two and restored the majority. The first write after that succeeded in 0.13 seconds. ClickHouse reconnected on its own, without a restart.

Three Keeper nodes tolerate one failure, and five tolerate two. In production this helps only if they run on separate servers.

## 12-10. Lose a whole shard

**Input**

```bash
podman kill -s KILL ch-s2r1 ch-s2r2
q s1r1 -q "SELECT count() FROM hs_dist.events" 2>&1 | cut -c1-260 | head -3
echo "-- skip_unavailable_shards = 1"
q s1r1 -q "SELECT count() AS rows FROM hs_dist.events SETTINGS skip_unavailable_shards = 1"
podman start ch-s2r1 ch-s2r2
wait_for "full result available again" 120 '[[ $(val s1r1 "SELECT count() FROM hs_dist.events") -ge $BASE ]]'
```

**Output**

```text
ch-s2r1
ch-s2r2
Received exception from server (version 26.11.24):
Code: 279. DB::Exception: Received from 172.30.0.21:9000. DB::Exception: All connection tries failed. Log: 

-- skip_unavailable_shards = 1
   ┌────rows─┐
1. │ 5050200 │ -- 5.05 million
   └─────────┘
ch-s2r1
ch-s2r2
full result available again: 1435 ms
```

**Explanation**

With both replicas of shard 2 down, half the data cannot be read, so the query fails.

With `skip_unavailable_shards = 1` the query appears to succeed, but it **counted only 5.05 million of 10.10 million rows**. Use it only when a partial answer is clearly acceptable. The full result returned after both nodes were restarted.

## 12-11. Check for lost or duplicated data

**Input**

```bash
wait_for "all replicas consistent" 180 'replicas_equal s1r1 s1r2 && replicas_equal s2r1 s2r2'
q s1r1 -q "SELECT hostName() AS node, count() AS rows, sum(cityHash64(*)) AS checksum FROM clusterAllReplicas('hs_cluster', hs_dist.events_local) GROUP BY node ORDER BY node"
echo "accepted batches: $(wc -l < "$ACCEPTED"), rejected batches: $(cat "$REJECTED" 2>/dev/null | tr '\n' ';')"
WANT=$((BASE + $(awk '{s+=$2} END{print s}' "$ACCEPTED")))
echo "expected rows (base + accepted): $WANT"
q s1r1 -q "SELECT count() AS actual_rows, uniqExact(id) AS unique_ids, count() - uniqExact(id) AS duplicates, $WANT - count() AS missing FROM hs_dist.events"
val s1r1 "SELECT intDiv(id, 1000000), count() FROM hs_dist.events WHERE id >= 100000000 GROUP BY 1 ORDER BY 1" | tr '\t' ' ' | sort > actual.txt
sort "$ACCEPTED" | diff - actual.txt > /dev/null && echo "every accepted batch is complete, and no rejected batch is present"
```

**Output**

```text
all replicas consistent: 1036 ms
   ┌─node────┬────rows─┬────────────checksum─┐
1. │ ch-s1r1 │ 5050200 │ 4656772521821657381 │
2. │ ch-s1r2 │ 5050200 │ 4656772521821657381 │
3. │ ch-s2r1 │ 5053500 │ 4575301812929909486 │
4. │ ch-s2r2 │ 5053500 │ 4575301812929909486 │
   └─────────┴─────────┴─────────────────────┘
accepted batches: 30, rejected batches: 102 1000;104 1000;105 1000;
expected rows (base + accepted): 10103700
   ┌─actual_rows─┬─unique_ids─┬─duplicates─┬─missing─┐
1. │    10103700 │   10103700 │          0 │       0 │
   └─────────────┴────────────┴────────────┴─────────┘
every accepted batch is complete, and no rejected batch is present
```

**Explanation**

After all the failures, three things were checked.

1. Replicas in the same shard have the same row count and checksum.
2. The expected and actual row counts are both 10,103,700, with no duplicate IDs.
3. All 30 batches reported as successful are complete, and the 3 rejected batches (102, 104, 105) are absent.

Comparing only row counts could hide a loss that is cancelled out by a duplicate, so each batch was compared as well.

---

[Previous](11-sharding.md) | [Index](README.md)
