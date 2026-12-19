# ClickHouse Hands-on Lab

Each step shows the **input** (command), the **output** (actual result), and an **explanation**.

| # | Scenario | Goal |
|---|---|---|
| 0 | [Installation](00-install.md) | Install ClickHouse from the official RPM packages and connect to it. |
| 1 | [Architecture](01-architecture.md) | Find the configuration, data, ports, and system tables. |
| 2 | [Tables and Data](02-tables.md) | Create tables, then insert and query data with SQL. |
| 3 | [Storage](03-storage.md) | See how parts, partitions, merges, and compression work. |
| 4 | [Query Performance](04-performance.md) | Load 50 million rows and see what makes queries fast. |
| 5 | [Table Engines](05-engines.md) | Compare engines that deduplicate or add up rows during merges. |
| 6 | [Materialized Views](06-materialized-views.md) | Aggregate data automatically as it arrives. |
| 7 | [Changing Data and TTL](07-mutations-ttl.md) | Update and delete data, and expire old data automatically. |
| 8 | [Files and HTTP](08-integration.md) | Exchange data through files and HTTP. |
| 9 | [Operations](09-operations.md) | Manage access and queries, then back up and restore. |
| 10 | [Building a Cluster](10-cluster.md) | Build a cluster with 2 shards × 2 replicas and 3 Keeper nodes, and check replication. |
| 11 | [Sharding and Distributed Queries](11-sharding.md) | Spread data over several shards and query it as one table. |
| 12 | [Failure Injection](12-failure.md) | Break a replica, the network, and Keeper on purpose, then check behavior and recovery. |

## Key points

1. **A table's `ORDER BY` largely decides query performance.** A filter on the key read about 2% of the rows. A filter on another column read almost all of them (4-4, 4-5).
2. **The primary key does not prevent duplicates.** Inserting the same key twice stores both rows (2-6). Use ReplacingMergeTree when you only need the latest row (5-1).
3. **Every INSERT creates a part.** Insert in batches rather than a few rows at a time (3-1, 3-2).
4. **A materialized view only processes data that arrives after it is created.** You must load existing data yourself (6-2, 6-3).
5. **Backups can miss lightweight updates.** On this version, the backup and restore both reported success, but 10 updated rows went back to their old values. Running `APPLY PATCHES` before the backup fixed it (9-9, 9-12, 9-13).
6. **The service survives the loss of one replica or one Keeper node.** If the Keeper majority is lost, reads continue but writes stop. After several failures, no data reported as successful was lost or duplicated (12-2, 12-7, 12-8, 12-11).
7. **Replication is asynchronous.** New data may not be visible on another replica for a moment (11-6).

## Terms

| Term | Meaning |
|---|---|
| Part | A set of data written by an INSERT. It is one folder on disk and never changes after it is written |
| Merge | A background task that combines small parts into larger ones |
| Partition | A logical grouping of parts, for example by month. Easy to drop as a whole |
| Granule | The smallest unit ClickHouse reads. 8,192 rows by default |
| Sorting key (`ORDER BY`) | The order of data inside a part. It is also the primary key unless you set one separately |
| Projection | An extra copy of the data, stored in a different order |
| Materialized view (MV) | A view that runs a query on each INSERT and saves the result in another table |
| Mutation | A change that rewrites parts |
| Patch part | A small part that holds only the values changed by a lightweight UPDATE |
| Shard / replica | A shard is one portion of the data. A replica is a copy of that portion |
| Keeper | The service that manages replication state. It needs a majority of its nodes |
| Quorum | The minimum number of nodes needed for a decision, such as 2 of 3 |
| `LowCardinality` | A type that stores values as dictionary numbers. Good for columns with few distinct values |

## Before you start

- **Environment:** ClickHouse 26.11.24.18 (official RPM), RHEL 9.8, 4 vCPUs, 7.3 GiB of memory. Run on 2026-12-18 and 19 (server time).
- **Cluster (scenarios 10–12):** seven podman containers on the same server. It is separate from the single server used in scenarios 0–9.
- **Where to run:** on the server as `root`, in one Bash session. Later steps use variables, functions, and tables from earlier ones.
- **Files:** copy the four `.sh` files to the server and run the lab from that directory.
- **Performance numbers:** measured on this server. Yours will vary with hardware and cache state.
- **Changed values:** the server name is replaced with `clickhouse-lab1.example.com`. Some lines of the install log (0-4) are omitted.
- **Lab objects:** the databases are `hs` and `hs_restored`; user and role names start with `hs_`. Create commands will fail if you run them again before cleanup.
- **New terminal:** run `source resume.sh`. The functions `run` (4-4) and `as_analyst` (9-2) must be defined again from those steps. For scenarios 10–12, run `source cluster_env.sh`.
- **Cleanup:** run `bash cleanup.sh` to remove the lab objects and backup files. ClickHouse and the backup disk setting (9-7) stay in place. Remove the cluster with `bash cluster.sh down`.
