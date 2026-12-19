# 11. Sharding and Distributed Queries

Spread data over several shards and query it as one table.

## At a glance

```text
INSERT / SELECT ─▶ hs_dist.events (Distributed, stores no data)
                         │  cityHash64(user_id) % 2
              ┌──────────┴──────────┐
      events_local (shard 1)   events_local (shard 2)
```

| Question | Steps |
|---|---|
| Is the data spread evenly? | 11-3, 11-6 |
| Which nodes run a query? | 11-4 |
| Can a query read only the shard it needs? | 11-5 |
| What is different about subqueries in a cluster? | 11-7 |

## 11-1. Create the local and Distributed tables

**Input**

```bash
q s1r1 --distributed_ddl_output_mode none <<'SQL'
CREATE TABLE hs_dist.events_local ON CLUSTER hs_cluster
(
    id         UInt64,
    event_time DateTime('UTC'),
    user_id    UInt32,
    country    LowCardinality(String),
    event_type LowCardinality(String),
    amount     Decimal(10, 2)
)
ENGINE = ReplicatedMergeTree('/clickhouse/tables/{shard}/hs_dist/events_local', '{replica}')
PARTITION BY toYYYYMM(event_time) ORDER BY (user_id, event_time);
CREATE TABLE hs_dist.events ON CLUSTER hs_cluster AS hs_dist.events_local
ENGINE = Distributed(hs_cluster, hs_dist, events_local, cityHash64(user_id));
SQL
q s2r2 -q "SELECT name, engine FROM system.tables WHERE database='hs_dist' ORDER BY name"
```

**Output**

```text
   ┌─name─────────┬─engine──────────────┐
1. │ events       │ Distributed         │
2. │ events_local │ ReplicatedMergeTree │
3. │ notes        │ ReplicatedMergeTree │
   └──────────────┴─────────────────────┘
```

**Explanation**

There are two kinds of table.

- `events_local`: stores the data and replicates it between replicas.
- `events`: stores nothing. It sends reads and writes to the shards.

`cityHash64(user_id)` is the sharding key, so all data for one user is always in the same shard.

## 11-2. Insert 10 million rows through the Distributed table

**Input**

```bash
time q s1r1 <<'SQL'
SET distributed_foreground_insert = 1;
INSERT INTO hs_dist.events
SELECT number, toDateTime('2026-10-01 00:00:00','UTC') + number % 7776000, cityHash64(number, 1) % 1000000,
       ['KR','US','JP','DE'][1 + cityHash64(number, 2) % 4],
       ['view','view','view','view','view','view','view','click','click','purchase'][1 + cityHash64(number, 3) % 10] AS et,
       if(et = 'purchase', (100 + cityHash64(number, 4) % 50000) / 100, 0)
FROM numbers(10000000);
SQL
```

**Output**

```text
real	0m2.356s
user	0m0.024s
sys	0m0.033s
```

**Explanation**

Generating 10 million rows and spreading them over two shards took about 2.4 seconds.

`distributed_foreground_insert = 1` replies only after the shards have stored the data. By default, the data is accepted first and sent later, so a failure right after a success reply can leave data that has not been sent yet.

## 11-3. Check how data is spread across shards

**Input**

```bash
for n in s1r1 s1r2 s2r1 s2r2; do q $n -q "SYSTEM SYNC REPLICA hs_dist.events_local"; done
q s1r1 -q "SELECT hostName() AS node, count() AS rows, uniqExact(user_id) AS users, sum(cityHash64(*)) AS checksum FROM clusterAllReplicas('hs_cluster', hs_dist.events_local) GROUP BY node ORDER BY node"
q s1r1 -q "SELECT count() AS rows, uniqExact(user_id) AS users FROM hs_dist.events"
```

**Output**

```text
   ┌─node────┬────rows─┬──users─┬─────────────checksum─┐
1. │ ch-s1r1 │ 4996500 │ 499466 │ 15741158430173662370 │
2. │ ch-s1r2 │ 4996500 │ 499466 │ 15741158430173662370 │
3. │ ch-s2r1 │ 5003500 │ 500496 │ 10120615470797569185 │
4. │ ch-s2r2 │ 5003500 │ 500496 │ 10120615470797569185 │
   └─────────┴─────────┴────────┴──────────────────────┘
   ┌─────rows─┬──users─┐
1. │ 10000000 │ 999962 │
   └──────────┴────────┘
```

**Explanation**

- Shard 1 has 4,996,500 rows and shard 2 has 5,003,500, almost an even split.
- The two replicas in each shard have the same checksum.
- The users in each shard (499,466 + 500,496) add up to the total of 999,962. This means **no user is split across shards**.

## 11-4. See which nodes run a distributed query

**Input**

```bash
q s1r1 --query_id hs_dist_all -q "SELECT country, count() AS events, sum(amount) AS amount FROM hs_dist.events GROUP BY country ORDER BY country"
for n in s1r1 s1r2 s2r1 s2r2; do q $n -q "SYSTEM FLUSH LOGS query_log"; done
q s1r1 -q "SELECT hostName() AS node, if(is_initial_query, 'coordinator', 'shard query') AS role, read_rows, result_rows, query_duration_ms AS ms FROM clusterAllReplicas('hs_cluster', system.query_log) WHERE initial_query_id='hs_dist_all' AND type='QueryFinish' ORDER BY is_initial_query DESC, node"
```

**Output**

```text
   ┌─country─┬──events─┬──────amount─┐
1. │ DE      │ 2499531 │ 62474710.38 │ -- 62.47 million
2. │ JP      │ 2501022 │ 62643390.81 │ -- 62.64 million
3. │ KR      │ 2501183 │ 62502507.95 │ -- 62.50 million
4. │ US      │ 2498264 │ 62785850.24 │ -- 62.79 million
   └─────────┴─────────┴─────────────┘
   ┌─node────┬─role────────┬─read_rows─┬─result_rows─┬─ms─┐
1. │ ch-s1r1 │ coordinator │  10000000 │           4 │ 85 │
2. │ ch-s2r2 │ shard query │   5003500 │           4 │ 49 │
   └─────────┴─────────────┴───────────┴─────────────┴────┘
```

**Explanation**

s1r1 received the query, read its own shard, and passed shard 2 to s2r2. That node read 5 million rows and **returned only 4**, one per country. Raw data does not travel, so network use stays low.

The coordinator's `read_rows` is the total for both shards. Each shard used only one replica, so s1r2 and s2r1 do not appear.

## 11-5. Query only the shard you need

**Input**

```bash
q s1r1 --query_id hs_dist_one -q "SELECT count(), sum(amount) FROM hs_dist.events WHERE user_id = 777 SETTINGS optimize_skip_unused_shards = 1"
q s1r1 --query_id hs_dist_two -q "SELECT count(), sum(amount) FROM hs_dist.events WHERE user_id = 777 SETTINGS optimize_skip_unused_shards = 0"
for n in s1r1 s1r2 s2r1 s2r2; do q $n -q "SYSTEM FLUSH LOGS query_log"; done
q s1r1 -q "SELECT initial_query_id AS query, hostName() AS node, is_initial_query, read_rows FROM clusterAllReplicas('hs_cluster', system.query_log) WHERE initial_query_id IN ('hs_dist_one','hs_dist_two') AND type='QueryFinish' ORDER BY query, is_initial_query DESC, node"
```

**Output**

```text
   ┌─count()─┬─sum(amount)─┐
1. │      10 │           0 │
   └─────────┴─────────────┘
   ┌─count()─┬─sum(amount)─┐
1. │      10 │           0 │
   └─────────┴─────────────┘
   ┌─query───────┬─node────┬─is_initial_query─┬─read_rows─┐
1. │ hs_dist_one │ ch-s1r1 │                1 │     65536 │
2. │ hs_dist_one │ ch-s2r1 │                0 │     65536 │
3. │ hs_dist_two │ ch-s1r1 │                1 │    122880 │
4. │ hs_dist_two │ ch-s2r1 │                0 │     57344 │
   └─────────────┴─────────┴──────────────────┴───────────┘
```

**Explanation**

`user_id` is the sharding key, so ClickHouse can work out which shard holds user 777. Total rows read fell from 122,880 to 65,536.

- `hs_dist_one` (setting on): read shard 2 only.
- `hs_dist_two` (setting off): read both shards.

With two shards the saving is about half. It grows with the number of shards.

## 11-6. See the skew from a poor sharding key

**Input**

```bash
q s1r1 --distributed_ddl_output_mode none <<'SQL'
CREATE TABLE hs_dist.skew_local ON CLUSTER hs_cluster (id UInt64, country LowCardinality(String))
ENGINE = ReplicatedMergeTree('/clickhouse/tables/{shard}/hs_dist/skew_local', '{replica}') ORDER BY id;
CREATE TABLE hs_dist.skew ON CLUSTER hs_cluster AS hs_dist.skew_local
ENGINE = Distributed(hs_cluster, hs_dist, skew_local, cityHash64(country));
SET distributed_foreground_insert = 1;
INSERT INTO hs_dist.skew SELECT number, ['KR','KR','KR','KR','KR','KR','KR','US','JP','DE'][1 + number % 10] FROM numbers(1000000);
SQL
for n in s1r1 s1r2 s2r1 s2r2; do q $n -q "SYSTEM SYNC REPLICA hs_dist.skew_local"; done
q s1r1 -q "SELECT _shard_num AS shard, count() AS rows, groupUniqArray(country) AS countries FROM hs_dist.skew GROUP BY shard ORDER BY shard"
```

**Output**

```text
   ┌─shard─┬───rows─┬─countries────────┐
1. │     1 │ 300000 │ ['US','JP','DE'] │
2. │     2 │ 700000 │ ['KR']           │
   └───────┴────────┴──────────────────┘
```

**Explanation**

With country as the sharding key, all 700,000 KR rows went to shard 2. A column with few distinct values, or with one very common value, **keeps some shards much busier than others**. A column with many evenly spread values, such as a user ID, works better.

> **A problem we actually hit:** the first version of this step ran the query without `SYSTEM SYNC REPLICA`, and the 700,000 rows in shard 2 were missing. The logs showed that s2r2 was read about 0.08 seconds before it received the data. **Replication is asynchronous, so new data may not be visible on another replica for a moment.**

## 11-7. Distributed subqueries and GLOBAL IN

**Input**

```bash
q s1r1 -q "SELECT count() FROM hs_dist.events WHERE user_id IN (SELECT user_id FROM hs_dist.events WHERE amount > 500)" 2>&1 | cut -c1-260 | head -3
q s1r1 -q "SELECT count() FROM hs_dist.events WHERE user_id GLOBAL IN (SELECT user_id FROM hs_dist.events WHERE amount > 500)"
q s1r1 -q "SELECT count() FROM hs_dist.events WHERE user_id IN (SELECT user_id FROM hs_dist.events_local WHERE amount > 500)"
```

**Output**

```text
Received exception from server (version 26.11.24):
Code: 288. DB::Exception: Received from 172.30.0.21:9000. DB::Exception: Double-distributed IN/JOIN subqueries is denied (distributed_product_mode = 'deny'). You may rewrite query to use local tables in subqueries, or use GLOBAL keyword, or set distributed_pro
(query: SELECT count() FROM hs_dist.events WHERE user_id IN (SELECT user_id FROM hs_dist.events WHERE amount > 500))
   ┌─count()─┐
1. │   22270 │
   └─────────┘
   ┌─count()─┐
1. │   22270 │
   └─────────┘
```

**Explanation**

- **First query:** this error is intentional. Each shard would send the subquery to every shard again, so the default setting blocks it.
- **Second query (`GLOBAL IN`):** runs the subquery once and sends the result to all shards.
- **Third query (local table):** each shard checks only its own data. The result is the same because each user is always in one shard. With a different sharding key, it could return **a wrong answer without any error**.

---

[Previous](10-cluster.md) | [Index](README.md) | [Next](12-failure.md)
