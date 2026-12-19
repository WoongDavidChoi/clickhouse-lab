#!/bin/bash
# Usage: bash cleanup.sh
# Removes only the objects created in this lab (names start with hs). ClickHouse stays installed.
clickhouse-client -q "
DROP ROW POLICY IF EXISTS hs_kr_only ON hs.events;
DROP USER IF EXISTS hs_analyst; DROP ROLE IF EXISTS hs_reader;
DROP SETTINGS PROFILE IF EXISTS hs_limits;
DROP DATABASE IF EXISTS hs SYNC; DROP DATABASE IF EXISTS hs_restored SYNC;"
rm -rf /var/lib/clickhouse/user_files/hs_* /var/lib/clickhouse/backups/hs_* /tmp/hs_*
echo "cleanup done"
