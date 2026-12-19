# 10. Building a Cluster

Build a cluster with 2 shards × 2 replicas and 3 Keeper nodes, and check replication.

## At a glance

```text
             shard 1                      shard 2
        ┌───────────────┐            ┌───────────────┐
        │ s1r1 ◀─▶ s1r2 │            │ s2r1 ◀─▶ s2r2 │     ◀─▶ replication (same data)
        └───────┬───────┘            └───────┬───────┘
                └──────────────┬─────────────┘
              keeper1 ── keeper2 ── keeper3               part lists, replication log, DDL tasks
```

| Component | Role |
|---|---|
| Shard | Holds one portion of the data. Adds capacity and throughput |
| Replica | A copy of the same data. Keeps the service running if one node fails |
| Keeper | Stores replication state by agreement. Needs a **majority, 2 of 3**, to work |

> **Scope:** seven containers run on one server. This can test process failures and network cuts, but not the loss of the server itself or of a disk.

## 10-1. Install the container tool

**Input**

```bash
dnf install -y podman 2>&1 | grep -E '^(Installed|Complete)|^  podman|^Install '
podman --version; nft --version
```

**Output**

```text
Install  18 Packages
Installed size: 74 M
Installed products updated.
Installed:
  podman-6:5.8.5-6.el9_9.x86_64                                                 
Complete!
podman version 5.8.2
nftables v1.0.9 (Old Doc Yak #3)
```

**Explanation**

Podman is a container tool that works much like Docker. `nft` is used in 12-5 to cut the network.

## 10-2. Download the server and Keeper images

**Input**

```bash
podman pull -q docker.io/clickhouse/clickhouse-server:26.11.24.18 docker.io/clickhouse/clickhouse-keeper:26.11.24.18
podman images
```

**Output**

```text
c39d135de6ab675f44ec4aca812266d88a71e0047c146758a46028899ac25a2c
9526dd6fafec5a3d5e90c1d35cf373fa2af4ed4a420e35fbd971d6c8138187f7
REPOSITORY                              TAG          IMAGE ID      CREATED       SIZE
docker.io/clickhouse/clickhouse-keeper  26.11.24.18  9526dd6fafec  20 hours ago  754 MB
docker.io/clickhouse/clickhouse-server  26.11.24.18  c39d135de6ab  20 hours ago  841 MB
```

**Explanation**

These are the official images for the same version as the single-server lab (26.11.24.18).

## 10-3. Start the cluster

**Input**

```bash
bash cluster.sh up
source cluster_env.sh
podman ps --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}'
```

**Output**

```text
ch-s1r1 ready
ch-s1r2 ready
ch-s2r1 ready
ch-s2r2 ready
cluster helpers ready
NAMES       IMAGE                                               STATUS
ch-keeper1  docker.io/clickhouse/clickhouse-keeper:26.11.24.18  Up 3 seconds
ch-keeper2  docker.io/clickhouse/clickhouse-keeper:26.11.24.18  Up 3 seconds
ch-keeper3  docker.io/clickhouse/clickhouse-keeper:26.11.24.18  Up 3 seconds
ch-s1r1     docker.io/clickhouse/clickhouse-server:26.11.24.18  Up 3 seconds
ch-s1r2     docker.io/clickhouse/clickhouse-server:26.11.24.18  Up 3 seconds
ch-s2r1     docker.io/clickhouse/clickhouse-server:26.11.24.18  Up 3 seconds
ch-s2r2     docker.io/clickhouse/clickhouse-server:26.11.24.18  Up 2 seconds
```

**Explanation**

`cluster.sh` writes the configuration for each node, starts seven containers, and waits until every server can reach Keeper. The containers are only on an internal network (`172.30.0.0/24`) with no outside access.

`cluster_env.sh` prepares functions for later steps.

| Function | What it does |
|---|---|
| `q s1r1 -q "..."` | Runs a query on the named node |
| `ins` | Inserts data and records success or failure in a file |
| `keepers` | Shows the role of each Keeper node |
| `net_cut`, `net_heal` | Cuts and restores a node's network |
| `wait_for` | Waits for a condition and prints how long it took |

## 10-4. Look at a node's configuration

**Input**

```bash
sed 's/></>\n</g' conf/s1r1.xml | grep -vE '^\s*$'
```

**Output**

```text
<clickhouse>
  <interserver_http_host>ch-s1r1</interserver_http_host>
  <max_server_memory_usage>1200000000</max_server_memory_usage>
  <macros>
<shard>1</shard>
<replica>s1r1</replica>
</macros>
  <zookeeper>
<node>
<host>ch-keeper1</host>
<port>9181</port>
</node>
<node>
<host>ch-keeper2</host>
<port>9181</port>
</node>
<node>
<host>ch-keeper3</host>
<port>9181</port>
</node>
<session_timeout_ms>10000</session_timeout_ms>
</zookeeper>
  <remote_servers>
<hs_cluster>
    <secret><PASSWORD></secret>
    <shard>
<internal_replication>true</internal_replication>
      <replica>
<host>ch-s1r1</host>
<port>9000</port>
</replica>
      <replica>
<host>ch-s1r2</host>
<port>9000</port>
</replica>
</shard>
    <shard>
<internal_replication>true</internal_replication>
      <replica>
<host>ch-s2r1</host>
<port>9000</port>
</replica>
      <replica>
<host>ch-s2r2</host>
<port>9000</port>
</replica>
</shard>
  </hs_cluster>
</remote_servers>
</clickhouse>
```

**Explanation**

- `macros`: values that differ on each node. They let every node use the same `CREATE TABLE` statement.
- `zookeeper`: the Keeper addresses. The name remains because ClickHouse Keeper is compatible with ZooKeeper.
- `remote_servers`: the shards and replicas in the cluster.
- `internal_replication = true`: a Distributed table writes to one replica only, and ReplicatedMergeTree copies the data to the other.
- `secret`: a value the nodes use to verify each other.

## 10-5. Find the Keeper leader

**Input**

```bash
keepers
```

**Output**

```text
ch-keeper1: follower
ch-keeper2: leader
ch-keeper3: follower
```

**Explanation**

One node is the leader and the others are followers. A change goes through the leader and is final once a majority has stored it. The leader is elected, so it can differ between runs.

## 10-6. Check the cluster layout

**Input**

```bash
q s1r1 -q "SELECT cluster, shard_num, replica_num, host_name, is_local, errors_count FROM system.clusters WHERE cluster='hs_cluster' ORDER BY shard_num, replica_num"
q s2r2 -q "SELECT * FROM system.macros"
```

**Output**

```text
   ┌─cluster────┬─shard_num─┬─replica_num─┬─host_name─┬─is_local─┬─errors_count─┐
1. │ hs_cluster │         1 │           1 │ ch-s1r1   │        1 │            0 │
2. │ hs_cluster │         1 │           2 │ ch-s1r2   │        0 │            0 │
3. │ hs_cluster │         2 │           1 │ ch-s2r1   │        0 │            0 │
4. │ hs_cluster │         2 │           2 │ ch-s2r2   │        0 │            0 │
   └────────────┴───────────┴─────────────┴───────────┴──────────┴──────────────┘
   ┌─macro───┬─substitution─┐
1. │ replica │ s2r2         │
2. │ shard   │ 2            │
   └─────────┴──────────────┘
```

**Explanation**

The four nodes appear as 2 shards × 2 replicas. `is_local = 1` marks the node you are connected to. The `macros` on s2r2 also match its configuration.

## 10-7. Create a table on every node at once

**Input**

```bash
q s1r1 <<'SQL'
CREATE DATABASE hs_dist ON CLUSTER hs_cluster;
CREATE TABLE hs_dist.notes ON CLUSTER hs_cluster (id UInt32, note String)
ENGINE = ReplicatedMergeTree('/clickhouse/tables/{shard}/hs_dist/notes', '{replica}') ORDER BY id;
SQL
```

**Output**

```text
   ┌─host────┬─port─┬─status─┬─error─┬─num_hosts_remaining─┬─num_hosts_active─┐
1. │ ch-s1r1 │ 9000 │      0 │       │                   3 │                0 │
2. │ ch-s2r2 │ 9000 │      0 │       │                   2 │                0 │
3. │ ch-s1r2 │ 9000 │      0 │       │                   1 │                0 │
4. │ ch-s2r1 │ 9000 │      0 │       │                   0 │                0 │
   └─────────┴──────┴────────┴───────┴─────────────────────┴──────────────────┘
   ┌─host────┬─port─┬─status─┬─error─┬─num_hosts_remaining─┬─num_hosts_active─┐
1. │ ch-s2r1 │ 9000 │      0 │       │                   3 │                3 │
2. │ ch-s1r1 │ 9000 │      0 │       │                   2 │                0 │
3. │ ch-s2r2 │ 9000 │      0 │       │                   1 │                0 │
4. │ ch-s1r2 │ 9000 │      0 │       │                   0 │                0 │
   └─────────┴──────┴────────┴───────┴─────────────────────┴──────────────────┘
```

**Explanation**

With `ON CLUSTER`, a DDL statement run on one node was applied to all four. `status = 0` means success.

`{shard}` and `{replica}` in the table path are replaced with the `macros` values from 10-4. **Tables with the same path replicate each other.**

## 10-8. Check replication

**Input**

```bash
q s1r1 -q "INSERT INTO hs_dist.notes VALUES (1, 'written on s1r1')"
q s1r2 -q "INSERT INTO hs_dist.notes VALUES (2, 'written on s1r2')"
q s1r1 -q "SYSTEM SYNC REPLICA hs_dist.notes"
q s1r2 -q "SYSTEM SYNC REPLICA hs_dist.notes"
for n in s1r1 s1r2 s2r1 s2r2; do echo "== $n"; q $n -q "SELECT * FROM hs_dist.notes ORDER BY id"; done
```

**Output**

```text
== s1r1
   ┌─id─┬─note────────────┐
1. │  1 │ written on s1r1 │
2. │  2 │ written on s1r2 │
   └────┴─────────────────┘
== s1r2
   ┌─id─┬─note────────────┐
1. │  1 │ written on s1r1 │
2. │  2 │ written on s1r2 │
   └────┴─────────────────┘
== s2r1
== s2r2
```

**Explanation**

- One row was inserted on s1r1 and one on s1r2, and both nodes now have both rows. **You can write to any replica.**
- Shard 2 is empty, because data inserted directly into a local table stays in that shard. Scenario 11 shows how to spread data.

`SYSTEM SYNC REPLICA` waits until pending replication is finished.

## 10-9. See what Keeper stores

**Input**

```bash
q s1r1 -q "SELECT name FROM system.zookeeper WHERE path='/clickhouse/tables/1/hs_dist/notes' ORDER BY name"
q s1r1 -q "SELECT name FROM system.zookeeper WHERE path='/clickhouse/tables/1/hs_dist/notes/replicas/s1r1/parts' ORDER BY name"
q s1r1 -q "SELECT replica_name, is_leader, is_readonly, active_replicas, total_replicas, queue_size, absolute_delay FROM system.replicas WHERE table='notes'"
```

**Output**

```text
    ┌─name───────────────────────┐
 1. │ alter_partition_version    │
 2. │ async_blocks               │
 3. │ block_numbers              │
 4. │ blocks                     │
 5. │ columns                    │
 6. │ deduplication_hashes       │
 7. │ leader_election            │
 8. │ lightweight_updates        │
 9. │ log                        │
10. │ lost_part_count            │
11. │ metadata                   │
12. │ mutations                  │
13. │ nonincrement_block_numbers │
14. │ part_moves_shard           │
15. │ pinned_part_uuids          │
16. │ quorum                     │
17. │ replicas                   │
18. │ table_shared_id            │
19. │ temp                       │
    └────────────────────────────┘
   ┌─name──────┐
1. │ all_0_0_0 │
2. │ all_1_1_0 │
   └───────────┘
   ┌─replica_name─┬─is_leader─┬─is_readonly─┬─active_replicas─┬─total_replicas─┬─queue_size─┬─absolute_delay─┐
1. │ s1r1         │         1 │           0 │               2 │              2 │          0 │              0 │
   └──────────────┴───────────┴─────────────┴─────────────────┴────────────────┴────────────┴────────────────┘
```

**Explanation**

Keeper holds only metadata, such as **part lists, the replication log, and information for detecting duplicates**. The table data itself moves directly between replicas.

`system.replicas` is the first place to check replication health.

| Column | Healthy value |
|---|---|
| `is_readonly` | 0 |
| `active_replicas` | Same as `total_replicas` |
| `queue_size`, `absolute_delay` | Close to 0 |

## 10-10. Send the same INSERT twice

**Input**

```bash
q s1r1 -q "INSERT INTO hs_dist.notes VALUES (3, 'retry test')"
q s1r2 -q "INSERT INTO hs_dist.notes VALUES (3, 'retry test')"
q s1r1 -q "SYSTEM SYNC REPLICA hs_dist.notes"
q s1r1 -q "SELECT * FROM hs_dist.notes ORDER BY id"
```

**Output**

```text
   ┌─id─┬─note────────────┐
1. │  1 │ written on s1r1 │
2. │  2 │ written on s1r2 │
3. │  3 │ retry test      │
   └────┴─────────────────┘
```

**Explanation**

The same data was sent to two different replicas but stored only once. Keeper's records let ClickHouse skip a block with identical contents. If you are not sure whether an INSERT succeeded, it is therefore **safe to send the same data again**.

These records are kept only for a limited time, so they do not protect against a retry much later.

---

[Previous](09-operations.md) | [Index](README.md) | [Next](11-sharding.md)
