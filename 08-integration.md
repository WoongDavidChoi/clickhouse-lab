# 8. Files and HTTP

Exchange data through files and HTTP.

## At a glance

```text
CSV ───────────▶ clickhouse-client ─▶ server ─▶ CSV / Parquet files
JSON ── HTTP 8123 ──────────────────▶ server ─▶ JSON response
Parquet file ──▶ clickhouse-local (queries the file directly, no server)
```

## 8-1. Load a CSV file

**Input**

```bash
printf 'id,name,score\n1,kim,90.5\n2,lee,82\n3,park,77.25\n' > /tmp/hs_scores.csv
ch -q "CREATE TABLE hs.scores (id UInt32, name String, score Float64) ENGINE = MergeTree ORDER BY id"
clickhouse-client -q "INSERT INTO hs.scores FORMAT CSVWithNames" < /tmp/hs_scores.csv
ch -q "SELECT * FROM hs.scores ORDER BY id"
```

**Output**

```text
   ┌─id─┬─name─┬─score─┐
1. │  1 │ kim  │  90.5 │
2. │  2 │ lee  │    82 │
3. │  3 │ park │ 77.25 │
   └────┴──────┴───────┘
```

**Explanation**

Send the file through standard input. `CSVWithNames` treats the first line as column names.

## 8-2. Export to CSV and Parquet and compare sizes

**Input**

```bash
Q="SELECT * FROM hs.events WHERE event_time >= '2026-12-01' AND event_time < '2026-12-08'"
clickhouse-client -q "$Q FORMAT CSVWithNames" > /tmp/hs_week.csv
clickhouse-client -q "$Q FORMAT Parquet" > /tmp/hs_week.parquet
ls -lh /tmp/hs_week.*
```

**Output**

```text
-rw-r--r-- 1 root root 59M Dec 18 19:35 /tmp/hs_week.csv
-rw-r--r-- 1 root root 11M Dec 18 19:35 /tmp/hs_week.parquet
```

**Explanation**

The same week of data takes 59 MB as CSV and 11 MB as Parquet. Parquet compresses each column and includes type information, so it is a good format for moving data to other analytics tools.

## 8-3. Query a file without a server

**Input**

```bash
clickhouse-local -q "DESCRIBE file('/tmp/hs_week.parquet') FORMAT PrettyCompact SETTINGS describe_compact_output = 1"
clickhouse-local -q "SELECT event_type, count() AS cnt FROM file('/tmp/hs_week.parquet') GROUP BY event_type ORDER BY cnt DESC FORMAT PrettyCompact"
```

**Output**

```text
   ┌─name────────┬─type─────────────────┐
1. │ event_time  │ DateTime64(3, 'UTC') │
2. │ user_id     │ UInt32               │
3. │ country     │ String               │
4. │ event_type  │ String               │
5. │ url         │ String               │
6. │ duration_ms │ UInt32               │
7. │ revenue     │ Decimal(10, 2)       │
   └─────────────┴──────────────────────┘
   ┌─event_type─┬────cnt─┐
1. │ view       │ 575501 │
2. │ click      │ 191776 │
3. │ cart       │  96127 │
4. │ purchase   │  95500 │
   └────────────┴────────┘
```

**Explanation**

`clickhouse-local` queries files directly, with no server. It is handy for a quick look at a file.

Note that `event_time` changed from `DateTime` to `DateTime64(3)`. Parquet has no timestamp type with second precision, so the values are stored in milliseconds.

## 8-4. Read a file from the server with file()

**Input**

```bash
cp /tmp/hs_week.parquet /var/lib/clickhouse/user_files/hs_week.parquet
chown clickhouse:clickhouse /var/lib/clickhouse/user_files/hs_week.parquet
ch -q "SELECT country, count() AS cnt FROM file('hs_week.parquet') GROUP BY country ORDER BY country LIMIT 3"
ch -q "SELECT * FROM file('/etc/passwd', LineAsString)" 2>&1 | cut -c1-220 | head -3
```

**Output**

```text
   ┌─country─┬────cnt─┐
1. │ BR      │ 119300 │
2. │ DE      │ 119528 │
3. │ FR      │ 119895 │
   └─────────┴────────┘
Received exception from server (version 26.11.24):
Code: 291. DB::Exception: Received from localhost:9000. DB::Exception: File `/etc/passwd` is not inside `/var/lib/clickhouse/user_files`. (DATABASE_ACCESS_DENIED)
(query: SELECT * FROM file('/etc/passwd', LineAsString))
```

**Explanation**

For security, the server reads files only from its `user_files` directory. The request for `/etc/passwd` was rejected, as intended.

## 8-5. Insert over HTTP and get JSON back

**Input**

```bash
curl -s "$URL/?query=INSERT+INTO+hs.scores+FORMAT+JSONEachRow" --data-binary '{"id":4,"name":"choi","score":88}'
curl -s "$URL/?param_min=80" --data-binary 'SELECT name, score FROM hs.scores WHERE score >= {min:Float64} ORDER BY score DESC FORMAT JSONEachRow'
curl -s -o /dev/null -w 'HTTP %{http_code}\n' "$URL/" --data-binary 'SELECT * FROM hs.no_such_table'
```

**Output**

```text
{"name":"kim","score":90.5}
{"name":"choi","score":88}
{"name":"lee","score":82}
HTTP 404
```

**Explanation**

- One JSON row was inserted over HTTP and read back as JSON.
- `{min:Float64}` takes its value from `param_min` in the URL. Because nothing is pasted into the SQL text, this **prevents SQL injection**.
- Querying a table that does not exist returns HTTP 404.

## 8-6. Work with the JSON type

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.json_demo (id UInt32, data JSON) ENGINE = MergeTree ORDER BY id;
INSERT INTO hs.json_demo VALUES (1, '{"user":{"name":"kim","age":30},"ok":true}'), (2, '{"user":{"name":"lee"},"items":[1,2,3]}');
SELECT id, data.user.name AS name, data.user.age AS age, data.items AS items FROM hs.json_demo ORDER BY id;
SELECT id, JSONAllPathsWithTypes(data) AS paths FROM hs.json_demo ORDER BY id;
SQL
```

**Output**

```text
   ┌─id─┬─name─┬─age──┬─items───┐
1. │  1 │ kim  │ 30   │ ᴺᵁᴸᴸ    │
2. │  2 │ lee  │ ᴺᵁᴸᴸ │ [1,2,3] │
   └────┴──────┴──────┴─────────┘
   ┌─id─┬─paths───────────────────────────────────────────────────┐
1. │  1 │ {'ok':'Bool','user.age':'Int64','user.name':'String'}   │
2. │  2 │ {'items':'Array(Nullable(Int64))','user.name':'String'} │
   └────┴─────────────────────────────────────────────────────────┘
```

**Explanation**

One column holds JSON with different structures, and you can query paths such as `data.user.name` directly. Missing paths return NULL. `JSONAllPathsWithTypes` shows which paths and types were stored.

---

[Previous](07-mutations-ttl.md) | [Index](README.md) | [Next](09-operations.md)
