# 9. Operations

Manage access and queries, then back up and restore.

## At a glance

```text
hs_analyst (user) ─▶ hs_reader (role)           : read only
        ├─ hs_kr_only (row policy)               : sees KR rows only
        └─ hs_limits (settings profile)          : limits rows read and run time

hs ── BACKUP ─▶ hs_full.zip ── RESTORE ─▶ hs_restored ─▶ compare with the original
```

> **Main lesson:** a successful backup is not the end. Comparing the restored data with the original revealed a missing change (9-9).

## 9-1. Create a read-only user

**Input**

```bash
ch -q "CREATE ROLE hs_reader; GRANT SELECT ON hs.* TO hs_reader; CREATE USER hs_analyst IDENTIFIED WITH sha256_password BY '$PW' HOST LOCAL DEFAULT ROLE hs_reader; GRANT hs_reader TO hs_analyst; SET DEFAULT ROLE hs_reader TO hs_analyst; SHOW GRANTS FOR hs_analyst; SHOW GRANTS FOR hs_reader"
```

**Output**

```text
   ┌─GRANTS FOR hs_analyst─────────┐
1. │ GRANT hs_reader TO hs_analyst │
   └───────────────────────────────┘
   ┌─GRANTS FOR hs_reader──────────────┐
1. │ GRANT SELECT ON hs.* TO hs_reader │
   └───────────────────────────────────┘
```

**Explanation**

The permission goes to the role `hs_reader`, and the user gets the role. With more users, you still manage only the role. `HOST LOCAL` allows connections only from the server itself.

## 9-2. Check the permissions

**Input**

```bash
as_analyst() { CLICKHOUSE_PASSWORD="$PW" clickhouse-client --user hs_analyst --format PrettyCompactMonoBlock "$@"; }
as_analyst -q "SELECT currentUser() AS user, count() AS events FROM hs.events"
as_analyst -q "DROP TABLE hs.scores" 2>&1 | cut -c1-220 | head -3
```

**Output**

```text
   ┌─user───────┬───events─┐
1. │ hs_analyst │ 50000000 │ -- 50.00 million
   └────────────┴──────────┘
Received exception from server (version 26.11.24):
Code: 497. DB::Exception: Received from localhost:9000. DB::Exception: hs_analyst: Not enough privileges. To execute this query, it's necessary to have the grant DROP TABLE ON hs.scores. (ACCESS_DENIED)
(query: DROP TABLE hs.scores)
```

**Explanation**

Reading works, but dropping a table was rejected with `ACCESS_DENIED`, as intended. The password is passed in an environment variable so that it does not appear on the command line.

## 9-3. Control access to rows

**Input**

```bash
ch -q "CREATE ROW POLICY hs_kr_only ON hs.events USING country = 'KR' TO hs_analyst"
as_analyst -q "SELECT country, count() AS events FROM hs.events GROUP BY country"
ch -q "SELECT uniq(country) AS countries_seen_by_default FROM hs.events"
```

**Output**

```text
   ┌─country─┬──events─┐
1. │ KR      │ 6250121 │ -- 6.25 million
   └─────────┴─────────┘
   ┌─countries_seen_by_default─┐
1. │                         8 │
   └───────────────────────────┘
```

**Explanation**

In the same table, `hs_analyst` sees only the 6.25 million KR rows, while `default` sees all 8 countries. The policy always applies, even when the query has no filter.

## 9-4. Limit query resources

**Input**

```bash
ch -q "CREATE SETTINGS PROFILE hs_limits SETTINGS max_rows_to_read = 1000000, max_execution_time = 10 TO hs_analyst"
as_analyst -q "SELECT sum(duration_ms) FROM hs.events" 2>&1 | cut -c1-220 | head -3
```

**Output**

```text
Received exception from server (version 26.11.24):
Code: 158. DB::Exception: Received from localhost:9000. DB::Exception: Limit for rows or bytes to read exceeded, max rows: 1.00 million, current rows: 6.73 million: While executing MergeTreeSelect(pool: ReadPool, algorit
(query: SELECT sum(duration_ms) FROM hs.events)
```

**Explanation**

This error is intentional. The query stopped because it tried to read more than 1 million rows. Limits like this keep one heavy query from slowing down the whole server.

## 9-5. Find slow queries

**Input**

```bash
ch <<'SQL'
SYSTEM FLUSH LOGS query_log;
SELECT query_duration_ms AS ms, read_rows, formatReadableSize(memory_usage) AS memory, substring(replaceRegexpAll(query, '\\s+', ' '), 1, 60) AS query
FROM system.query_log WHERE type='QueryFinish' AND has(databases, 'hs') AND event_time > now() - 1800 ORDER BY ms DESC LIMIT 5;
SQL
```

**Output**

```text
   ┌────ms─┬─read_rows─┬─memory─────┬─query────────────────────────────────────────────────────────┐
1. │ 11051 │  50000000 │ 262.28 MiB │ INSERT INTO hs.events SELECT toDateTime('2026-01-01 00:00:00 │
2. │  2771 │         0 │ 57.06 KiB  │ ALTER TABLE hs.events MATERIALIZE PROJECTION by_user SETTING │
3. │  1397 │  50000000 │ 1.78 GiB   │ SELECT uniqExact(user_id, toDate(event_time)) AS exact FROM  │
4. │   587 │   5000000 │ 92.85 MiB  │ INSERT INTO hs.codec_demo SELECT toDateTime('2026-01-01 00:0 │
5. │   303 │         0 │ 49.88 KiB  │ OPTIMIZE TABLE hs.codec_demo FINAL;                          │
   └───────┴───────────┴────────────┴──────────────────────────────────────────────────────────────┘
```

**Explanation**

`system.query_log` records the time, rows read, and memory of each query. It shows, for example, that `uniqExact` used 1.78 GiB of memory. Start here when you look for slow queries.

## 9-6. Stop a running query

**Input**

```bash
clickhouse-client --query_id hs_long -q "SELECT count() FROM system.numbers WHERE sleepEachRow(0.01) = 0 SETTINGS max_block_size = 100" > /tmp/hs_long.log 2>&1 &
for i in $(seq 50); do [[ $(clickhouse-client -q "SELECT count() FROM system.processes WHERE query_id='hs_long'") == 1 ]] && break; sleep 0.2; done
ch -q "SELECT query_id, user, query FROM system.processes WHERE query_id='hs_long'"
ch -q "KILL QUERY WHERE query_id='hs_long' SYNC"
wait $!; cut -c1-200 /tmp/hs_long.log | head -3
```

**Output**

```text
   ┌─query_id─┬─user────┬─query─────────────────────────────────────────────────────────────────────────────────────────┐
1. │ hs_long  │ default │ SELECT count() FROM system.numbers WHERE sleepEachRow(0.01) = 0 SETTINGS max_block_size = 100 │
   └──────────┴─────────┴───────────────────────────────────────────────────────────────────────────────────────────────┘
   ┌─kill_status─┬─query_id─┬─user────┬─query─────────────────────────────────────────────────────────────────────────────────────────┐
1. │ finished    │ hs_long  │ default │ SELECT count() FROM system.numbers WHERE sleepEachRow(0.01) = 0 SETTINGS max_block_size = 100 │
   └─────────────┴──────────┴─────────┴───────────────────────────────────────────────────────────────────────────────────────────────┘
Received exception from server (version 26.11.24):
Code: 394. DB::Exception: Received from localhost:9000. DB::Exception: Query was cancelled. (QUERY_WAS_CANCELLED)
(query: SELECT count() FROM system.numbers WHERE sleepEachRow(0.01) = 0 SETTINGS max_block_size = 100)
```

**Explanation**

An endless query was started on purpose, found by its `query_id`, and stopped. `SYNC` waits until it has really stopped. The final error is the message the stopped query received, so it is expected.

## 9-7. Set up a backup disk

**Input**

```bash
cat > /etc/clickhouse-server/config.d/backups.xml <<'XML'
<clickhouse>
  <storage_configuration><disks>
    <backups><type>local</type><path>/var/lib/clickhouse/backups/</path></backups>
  </disks></storage_configuration>
  <backups><allowed_disk>backups</allowed_disk></backups>
</clickhouse>
XML
install -d -o clickhouse -g clickhouse /var/lib/clickhouse/backups
systemctl restart clickhouse-server
for i in $(seq 60); do clickhouse-client -q 'SELECT 1' >/dev/null 2>&1 && break; sleep 1; done
ch -q "SELECT name, path FROM system.disks"
```

**Output**

```text
   ┌─name────┬─path─────────────────────────┐
1. │ backups │ /var/lib/clickhouse/backups/ │
2. │ default │ /var/lib/clickhouse/         │
   └─────────┴──────────────────────────────┘
```

**Explanation**

A backup disk was added in `config.d/`, and the server was restarted. Backups can go only to the disks listed in `allowed_disk`.

This lab stores the backup on the same server. **In production, use separate storage such as S3**, so that you can still restore if the server fails.

## 9-8. Create a backup

**Input**

```bash
ch -q "BACKUP DATABASE hs TO Disk('backups', 'hs_full.zip')"
ls -lh /var/lib/clickhouse/backups/
ch -q "SELECT name, status, num_files, formatReadableSize(total_size) AS size, dateDiff('second', start_time, end_time) AS sec, error FROM system.backups"
```

**Output**

```text
   ┌─id───────────────────────────────────┬─status─────────┐
1. │ 6f5c9b10-bd15-4c30-b6a6-f8f7881bdcbf │ BACKUP_CREATED │
   └──────────────────────────────────────┴────────────────┘
total 965M
-rw-r----- 1 clickhouse clickhouse 965M Dec 18 19:35 hs_full.zip
   ┌─name───────────────────────────┬─status─────────┬─num_files─┬─size─────┬─sec─┬─error─┐
1. │ Disk('backups', 'hs_full.zip') │ BACKUP_CREATED │      2815 │ 1.28 GiB │  28 │       │
   └────────────────────────────────┴────────────────┴───────────┴──────────┴─────┴───────┘
```

**Explanation**

The whole database was backed up in 28 seconds to a 965 MB file. The status is `BACKUP_CREATED` with no error, but only a restore can show whether the contents are complete.

## 9-9. Restore under another name and compare

**Input**

```bash
ch -q "RESTORE DATABASE hs AS hs_restored FROM Disk('backups', 'hs_full.zip')"
ch <<'SQL'
SELECT * FROM (
  SELECT 'hs' AS db, count() AS rows, sum(revenue) AS revenue, sum(cityHash64(*)) AS checksum FROM hs.events
  UNION ALL
  SELECT 'hs_restored' AS db, count() AS rows, sum(revenue) AS revenue, sum(cityHash64(*)) AS checksum FROM hs_restored.events
) ORDER BY db;
SELECT * FROM (
  SELECT 'hs' AS db, status, count() AS rows FROM hs.mut GROUP BY status
  UNION ALL
  SELECT 'hs_restored' AS db, status, count() AS rows FROM hs_restored.mut GROUP BY status
) ORDER BY db, status;
SQL
```

**Output**

```text
   ┌─id───────────────────────────────────┬─status───┐
1. │ 7e9f4249-fdba-44ac-9e23-02363f5a4511 │ RESTORED │
   └──────────────────────────────────────┴──────────┘
   ┌─db──────────┬─────rows─┬───────revenue─┬─────────────checksum─┐
1. │ hs          │ 50000000 │ 1253908201.19 │ 14657913708664810793 │
2. │ hs_restored │ 50000000 │ 1253908201.19 │ 14657913708664810793 │
   └─────────────┴──────────┴───────────────┴──────────────────────┘
   ┌─db──────────┬─status──┬───rows─┐
1. │ hs          │ new     │ 500000 │
2. │ hs          │ old     │ 399990 │
3. │ hs          │ patched │     10 │
4. │ hs_restored │ new     │ 500000 │
5. │ hs_restored │ old     │ 400000 │
   └─────────────┴─────────┴────────┘
```

**Explanation**

The backup was restored as `hs_restored` so that the original stays untouched.

- **`events`:** the row count, total revenue, and checksum all match.
- **`mut`:** the 10 `patched` rows **went back to their old value, `old`**, in the restored copy.

The lightweight UPDATE from 7-3 is missing. The total row count is the same, so comparing row counts alone would not reveal it. Step 9-12 checks this again.

## 9-10. Recover a dropped table

**Input**

```bash
ch <<'SQL'
DROP TABLE hs.scores;
UNDROP TABLE hs.scores;
SELECT count() AS rows FROM hs.scores;
SQL
```

**Output**

```text
   ┌─rows─┐
1. │    4 │
   └──────┘
```

**Explanation**

A dropped table is kept for a short time instead of being deleted at once. By default, you can bring it back with `UNDROP` for about 8 minutes. After that you need a backup. A table removed with `DROP ... SYNC` cannot be recovered this way.

## 9-11. Check disk usage and errors

**Input**

```bash
ch -q "SELECT database, table, sum(rows) AS rows, formatReadableSize(sum(bytes_on_disk)) AS size FROM system.parts WHERE active GROUP BY database, table ORDER BY sum(bytes_on_disk) DESC LIMIT 8"
ch -q "SELECT name, value FROM system.errors ORDER BY value DESC LIMIT 5"
```

**Output**

```text
   ┌─database────┬─table──────┬─────rows─┬─size───────┐
1. │ hs          │ events     │ 50000000 │ 1.22 GiB   │
2. │ hs_restored │ events     │ 50000000 │ 835.17 MiB │
3. │ hs          │ codec_demo │  5000000 │ 53.09 MiB  │
4. │ hs_restored │ codec_demo │  5000000 │ 53.09 MiB  │
5. │ hs          │ mut        │  1000010 │ 7.80 MiB   │
6. │ hs_restored │ mut        │  1000000 │ 7.80 MiB   │
7. │ system      │ text_log   │    49371 │ 1.99 MiB   │
8. │ system      │ trace_log  │    18411 │ 653.49 KiB │
   └─────────────┴────────────┴──────────┴────────────┘
```

**Explanation**

Table sizes show what is using the disk. The log tables in `system` keep growing, so set a TTL on them in production.

- `mut` shows 1,000,010 rows because the 10-row patch part is included.
- The second query returned nothing. Error counts reset when the server starts, and no errors had been recorded since the restart in 9-7.
- Step 9-14 looks at why the two `events` tables differ in size.

## 9-12. Confirm that backups miss lightweight updates

**Input**

```bash
source resume.sh
ch <<'SQL'
SELECT name, rows, active FROM system.parts WHERE database='hs' AND table='mut' AND active ORDER BY name;
BACKUP TABLE hs.mut TO Disk('backups', 'hs_mut_before.zip') FORMAT Null;
RESTORE TABLE hs.mut AS hs.mut_before FROM Disk('backups', 'hs_mut_before.zip') FORMAT Null;
SELECT status, count() AS rows FROM hs.mut_before GROUP BY status ORDER BY status;
SQL
```

**Output**

```text
Ready: ClickHouse 26.11.24.18
   ┌─name───────────────────────────────────────────────┬────rows─┬─active─┐
1. │ all_1_1_0_3                                        │ 1000000 │      1 │
2. │ patch-9f19236ae0562907d42d19838c3142fd-all_5_5_0_4 │      10 │      1 │
   └────────────────────────────────────────────────────┴─────────┴────────┘
   ┌─id───────────────────────────────────┬─status─────────┐
1. │ a50daeec-3973-4c8b-beed-84b8ea1f8e56 │ BACKUP_CREATED │
   └──────────────────────────────────────┴────────────────┘
   ┌─id───────────────────────────────────┬─status───┐
1. │ fe992405-717d-49d1-9957-cdd3900fc3fd │ RESTORED │
   └──────────────────────────────────────┴──────────┘
   ┌─status─┬───rows─┐
1. │ new    │ 500000 │
2. │ old    │ 400000 │
   └────────┴────────┘
```

**Explanation**

Backing up only the `mut` table gave the same result. The patch part is active, but the restored copy has no `patched` rows.

**This is easy to miss because the backup and the restore both report success.** It was confirmed on version 26.11.24.18. Check other versions separately.

## 9-13. Apply patches before the backup

**Input**

```bash
ch <<'SQL'
ALTER TABLE hs.mut APPLY PATCHES SETTINGS mutations_sync = 1;
BACKUP TABLE hs.mut TO Disk('backups', 'hs_mut_after.zip') FORMAT Null;
RESTORE TABLE hs.mut AS hs.mut_after FROM Disk('backups', 'hs_mut_after.zip') FORMAT Null;
SELECT status, count() AS rows FROM hs.mut_after GROUP BY status ORDER BY status;
SQL
```

**Output**

```text
   ┌─id───────────────────────────────────┬─status─────────┐
1. │ c147c138-a7bf-407a-816a-2a1433bbf3fe │ BACKUP_CREATED │
   └──────────────────────────────────────┴────────────────┘
   ┌─id───────────────────────────────────┬─status───┐
1. │ dcc8c530-b695-4d9c-842f-a33a8357ef4f │ RESTORED │
   └──────────────────────────────────────┴──────────┘
   ┌─status──┬───rows─┐
1. │ new     │ 500000 │
2. │ old     │ 399990 │
3. │ patched │     10 │
   └─────────┴────────┘
```

**Explanation**

`APPLY PATCHES` writes the patches into the original parts. With that done before the backup, the 10 `patched` rows were restored correctly. For tables that use lightweight updates, run this before each backup, and verify the restored data too.

## 9-14. Compare parts and projections in both copies

**Input**

```bash
ch <<'SQL'
SELECT database, count() AS parts, sum(rows) AS rows, countIf(has(projections, 'by_user')) AS parts_with_projection, formatReadableSize(sum(bytes_on_disk)) AS size
FROM system.parts WHERE table='events' AND active AND database IN ('hs','hs_restored') GROUP BY database ORDER BY database;
SELECT database, count() AS running_merges FROM system.merges WHERE database IN ('hs','hs_restored') GROUP BY database;
SQL
```

**Output**

```text
   ┌─database────┬─parts─┬─────rows─┬─parts_with_projection─┬─size───────┐
1. │ hs          │    57 │ 50000000 │                    57 │ 1.22 GiB   │
2. │ hs_restored │    12 │ 50000000 │                    12 │ 835.17 MiB │
   └─────────────┴───────┴──────────┴───────────────────────┴────────────┘
```

**Explanation**

The restored copy is smaller, but no data is missing. The row counts match, every part has the projection, and the checksums in 9-9 match. The restored data has been merged from 57 parts into 12, so better compression is the likely reason for the smaller size.

---

[Previous](08-integration.md) | [Index](README.md) | [Next](10-cluster.md)
