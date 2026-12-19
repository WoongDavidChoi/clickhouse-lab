# 1. Architecture

Find the configuration, data, ports, and system tables.

## At a glance

```text
clickhouse-client ──9000──┐
                          ├─▶ clickhouse-server ──▶ /var/lib/clickhouse (data)
curl / apps ────────8123──┘         │
                                    ├── /etc/clickhouse-server (configuration)
                                    ├── /var/log/clickhouse-server (logs)
                                    └── system.* (server state, queried with SQL)
```

One server process handles storage, queries, and background work.

## 1-1. Set up helpers for the lab

**Input**

```bash
source resume.sh
ch -q "CREATE DATABASE hs"
ch -q "SHOW DATABASES"
```

**Output**

```text
Ready: ClickHouse 26.11.24.18
   ┌─name───────────────┐
1. │ INFORMATION_SCHEMA │
2. │ default            │
3. │ hs                 │
4. │ information_schema │
5. │ system             │
   └────────────────────┘
```

**Explanation**

`resume.sh` prepares what later steps use.

| Name | What it is |
|---|---|
| `ch` | A shortcut for `clickhouse-client` that prints results as tables |
| `PW` | A random password for the user created in scenario 9 |
| `URL` | The HTTP address |

This step also creates the lab database, `hs`. The `system` database holds server state.

## 1-2. Look at the configuration and data directories

**Input**

```bash
ls -l /etc/clickhouse-server /etc/clickhouse-server/config.d /etc/clickhouse-server/users.d
ls /var/lib/clickhouse
ls -lh /var/log/clickhouse-server
```

**Output**

```text
/etc/clickhouse-server:
total 124
dr-x------ 2 clickhouse clickhouse      6 Dec 18 19:34 config.d
-r-------- 1 clickhouse clickhouse 114138 Dec 18 03:58 config.xml
dr-x------ 2 clickhouse clickhouse      6 Dec 18 19:24 users.d
-r-------- 1 clickhouse clickhouse   8557 Dec 18 03:58 users.xml

/etc/clickhouse-server/config.d:
total 0

/etc/clickhouse-server/users.d:
total 0
access
backups
caches
data
dynamic_user_defined_executable_functions
flags
format_schemas
metadata
metadata_dropped
preprocessed_configs
status
store
tmp
user_files
user_scripts
uuid
total 7.7M
-rw-r----- 1 clickhouse clickhouse  84K Dec 18 19:34 clickhouse-server.err.log
-rw-r----- 1 clickhouse clickhouse 6.2M Dec 18 19:34 clickhouse-server.log
```

**Explanation**

- `config.xml`: server settings such as ports, paths, and disks
- `users.xml`: users and query settings
- `config.d/` and `users.d/`: files with only the settings you change. **Add files here instead of editing the originals**, which makes upgrades easier. Step 9-7 does this.
- `store/`: where the table data is stored

## 1-3. Connect through each port

**Input**

```bash
curl -s $URL/ping
curl -s "$URL/?query=SELECT+'http+8123'"
clickhouse-client --port 9000 -q "SELECT 'native 9000'"
```

**Output**

```text
Ok.
http 8123
native 9000
```

**Explanation**

HTTP needs nothing more than `curl`, so it is easy to use from apps. `/ping` checks that the server is alive. `clickhouse-client` uses the native protocol.

## 1-4. Check server state with system tables

**Input**

```bash
ch -q "SELECT metric, value FROM system.metrics WHERE metric IN ('Query','TCPConnection','HTTPConnection','MemoryTracking') ORDER BY metric"
ch -q "SELECT name, value, changed FROM system.settings WHERE name IN ('max_threads','max_memory_usage','max_insert_block_size') ORDER BY name"
ch -q "SELECT name, path, formatReadableSize(free_space) AS free, formatReadableSize(total_space) AS total FROM system.disks"
```

**Output**

```text
   ┌─metric─────────┬─────value─┐
1. │ HTTPConnection │         0 │
2. │ MemoryTracking │ 384224425 │ -- 384.22 million
3. │ Query          │         1 │
4. │ TCPConnection  │         1 │
   └────────────────┴───────────┘
   ┌─name──────────────────┬─value───┬─changed─┐
1. │ max_insert_block_size │ 1048449 │       0 │
2. │ max_memory_usage      │ 0       │       0 │
3. │ max_threads           │ auto(4) │       0 │
   └───────────────────────┴─────────┴─────────┘
   ┌─name────┬─path─────────────────┬─free───────┬─total──────┐
1. │ default │ /var/lib/clickhouse/ │ 240.20 GiB │ 246.88 GiB │
   └─────────┴──────────────────────┴────────────┴────────────┘
```

**Explanation**

You can inspect the server with SQL alone.

- `MemoryTracking`: memory in use by the server, about 384 MB.
- `max_threads = auto(4)`: one query uses up to 4 threads, matching the CPU count.
- `max_memory_usage = 0`: there is no memory limit per query. On a shared server, it is safer to set one.

## 1-5. List the MergeTree engines

**Input**

```bash
ch -q "SELECT name FROM system.table_engines WHERE name LIKE '%MergeTree' AND name NOT LIKE 'Replicated%' AND name NOT LIKE 'Shared%' ORDER BY name"
```

**Output**

```text
   ┌─name─────────────────────────┐
1. │ AggregatingMergeTree         │
2. │ CoalescingMergeTree          │
3. │ CollapsingMergeTree          │
4. │ GraphiteMergeTree            │
5. │ MergeTree                    │
6. │ ReplacingMergeTree           │
7. │ SummingMergeTree             │
8. │ VersionedCollapsingMergeTree │
   └──────────────────────────────┘
```

**Explanation**

The MergeTree family is the core of ClickHouse. Each engine does something different during a merge. Scenario 5 compares four of them.

---

[Previous](00-install.md) | [Index](README.md) | [Next](02-tables.md)
