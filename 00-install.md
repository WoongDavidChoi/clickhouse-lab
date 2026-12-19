# 0. Installation

Install ClickHouse from the official RPM packages and connect to it.

## At a glance

```text
Check server ──▶ Add repository ──▶ Install RPMs ──▶ Start service ──▶ Connect
  0-1, 0-2            0-3               0-4              0-5          0-6, 0-7
```

| Package | Contents |
|---|---|
| `clickhouse-common-static` | The actual program. The server and client share one binary |
| `clickhouse-server` | Server configuration and the systemd service |
| `clickhouse-client` | Client configuration and commands |

## 0-1. Check server resources

**Input**

```bash
grep PRETTY_NAME /etc/os-release; nproc; free -h; df -h /
```

**Output**

```text
PRETTY_NAME="Red Hat Enterprise Linux 9.8 (Plow)"
4
               total        used        free      shared  buff/cache   available
Mem:           7.3Gi       939Mi       5.6Gi        20Mi       1.1Gi       6.4Gi
Swap:          2.0Gi          0B       2.0Gi
Filesystem             Size  Used Avail Use% Mounted on
/dev/mapper/rhel-root  247G  5.9G  241G   3% /
```

**Explanation**

The server has 4 CPUs, 6.4 GiB of available memory, and 241 GB of free disk. That is enough for the 50-million-row exercise.

## 0-2. Check CPU support and ports

**Input**

```bash
grep -m1 -ow sse4_2 /proc/cpuinfo
ss -lntH | awk '{print $4}' | grep -E ':(8123|9000|9009)$' || echo "ports 8123/9000/9009 are free"
```

**Output**

```text
sse4_2
ports 8123/9000/9009 are free
```

**Explanation**

The official x86_64 packages need the `sse4_2` CPU instructions, and this CPU has them. The ports ClickHouse will use are also free.

## 0-3. Add the official repository

**Input**

```bash
curl -fsSL https://packages.clickhouse.com/rpm/clickhouse.repo -o /etc/yum.repos.d/clickhouse.repo
cat /etc/yum.repos.d/clickhouse.repo
```

**Output**

```text
[clickhouse-stable]
name=ClickHouse - Stable Repository
baseurl=https://packages.clickhouse.com/rpm/stable/
gpgkey=https://packages.clickhouse.com/rpm/stable/repodata/repomd.xml.key
gpgcheck=0
repo_gpgcheck=1
enabled=1

[clickhouse-lts]
name=ClickHouse - LTS Repository
baseurl=https://packages.clickhouse.com/rpm/lts/
gpgkey=https://packages.clickhouse.com/rpm/lts/repodata/repomd.xml.key
gpgcheck=0
repo_gpgcheck=1
enabled=0
```

**Explanation**

The file defines `stable` and `lts`, and only `stable` is enabled. Use `lts` if a longer support period matters more than new features.

## 0-4. Install the server and client

**Input**

```bash
dnf install -y clickhouse-server clickhouse-client 2>&1 | tr '\r' '\n' | grep -vE '^\s*$'
rpm -qa | grep clickhouse | sort
```

**Output**

```text
ClickHouse - Stable Repository                  1.3 kB/s | 833  B     00:00    
ClickHouse - Stable Repository                   24 kB/s | 5.7 kB     00:00    
Importing GPG key 0x2B48D754:
 Userid     : "ClickHouse Inc. Repositories Key <packages@clickhouse.com>"
 Fingerprint: 3A9E A119 3A97 B548 BE14 57D4 8919 F6BD 2B48 D754
 From       : https://packages.clickhouse.com/rpm/stable/repodata/repomd.xml.key
ClickHouse - Stable Repository                  1.4 MB/s | 1.3 MB     00:00    
Red Hat Enterprise Linux 9 for x86_64 - BaseOS  1.3 MB/s | 4.1 kB     00:00    
Red Hat Enterprise Linux 9 for x86_64 - AppStre 1.2 MB/s | 4.5 kB     00:00    
Dependencies resolved.
================================================================================
 Package                    Arch     Version          Repository           Size
================================================================================
Installing:
 clickhouse-client          x86_64   26.11.24.18-1    clickhouse-stable   673 k
 clickhouse-server          x86_64   26.11.24.18-1    clickhouse-stable   709 k
Installing dependencies:
 clickhouse-common-static   x86_64   26.11.24.18-1    clickhouse-stable   260 M
Transaction Summary
================================================================================
Install  3 Packages
Total download size: 261 M
Installed size: 705 M
Downloading Packages:
(1/3): clickhouse-server-26.11.24.18.x86_64.rpm 2.1 MB/s | 709 kB     00:00    
(2/3): clickhouse-client-26.11.24.18.x86_64.rpm 1.9 MB/s | 673 kB     00:00    
(3/3): clickhouse-common-static-26.11.24.18.x86  95 MB/s | 260 MB     00:02    
--------------------------------------------------------------------------------
Total                                            95 MB/s | 261 MB     00:02     
Running transaction check
Transaction check succeeded.
Running transaction test
Transaction test succeeded.
Running transaction
... (omitted) ...
  Running scriptlet: clickhouse-server-26.11.24.18-1.x86_64                 3/3 
ClickHouse binary is already located at /usr/bin/clickhouse
... (omitted) ...
Creating clickhouse group if it does not exist.
 groupadd -r 'clickhouse'
Creating clickhouse user if it does not exist.
 useradd -r --shell /bin/false --home-dir /nonexistent -g 'clickhouse' 'clickhouse'
Will set ulimits for clickhouse user in /etc/security/limits.d/clickhouse.conf.
Creating config directory /etc/clickhouse-server/config.d that is used for tweaks of main server configuration.
Config file /etc/clickhouse-server/config.xml already exists, will keep it and extract path info from it.
/etc/clickhouse-server/config.xml has /var/lib/clickhouse/ as data path.
/etc/clickhouse-server/config.xml has /var/log/clickhouse-server/ as log path.
Creating config directory /etc/clickhouse-server/users.d that is used for tweaks of users configuration.
Users config file /etc/clickhouse-server/users.xml already exists, will keep it and extract users info from it.
Creating log directory /var/log/clickhouse-server/.
Creating data directory /var/lib/clickhouse/.
Creating pid directory /var/run/clickhouse-server.
 chown -R 'clickhouse':'clickhouse' '/var/log/clickhouse-server/'
 chown -R 'clickhouse':'clickhouse' '/var/run/clickhouse-server'
 chown  'clickhouse':'clickhouse' '/var/lib/clickhouse/'
Password for the default user is an empty string. See /etc/clickhouse-server/users.xml and /etc/clickhouse-server/users.d to change it.
Setting capabilities for clickhouse binary. This is optional.
 chown -R 'clickhouse':'clickhouse' '/etc/clickhouse-server'
ClickHouse has been successfully installed.
Start clickhouse-server with:
 sudo clickhouse start --pid-path /var/run/clickhouse-server --config-path /etc/clickhouse-server --binary-path /usr/bin
Start clickhouse-client with:
 clickhouse-client
Created symlink /etc/systemd/system/multi-user.target.wants/clickhouse-server.service → /usr/lib/systemd/system/clickhouse-server.service.
... (omitted) ...
Installed products updated.
Installed:
  clickhouse-client-26.11.24.18-1.x86_64                                        
  clickhouse-common-static-26.11.24.18-1.x86_64                                 
  clickhouse-server-26.11.24.18-1.x86_64                                        
Complete!
clickhouse-client-26.11.24.18-1.x86_64
clickhouse-common-static-26.11.24.18-1.x86_64
clickhouse-server-26.11.24.18-1.x86_64
```

**Explanation**

Three packages were installed. The installer also created the `clickhouse` user and the data and log directories.

`Password for the default user is an empty string` means **the `default` user has no password**. Set one before you allow remote access.

## 0-5. Start the service

**Input**

```bash
systemctl enable --now clickhouse-server
for i in $(seq 60); do clickhouse-client -q 'SELECT 1' >/dev/null 2>&1 && break; sleep 1; done
systemctl status clickhouse-server --no-pager | head -12
```

**Output**

```text
● clickhouse-server.service - ClickHouse Server (analytic DBMS for big data)
     Loaded: loaded (/usr/lib/systemd/system/clickhouse-server.service; enabled; preset: disabled)
     Active: active (running) since Fri 2026-12-18 19:24:27 PST; 91ms ago
   Main PID: 1229978 (clickhouse-serv)
      Tasks: 207 (limit: 47645)
     Memory: 284.7M (peak: 284.9M)
        CPU: 771ms
     CGroup: /system.slice/clickhouse-server.service
             ├─1229965 clickhouse-watchdog "" "" "" "" "" "" "" --config=/etc/clickhouse-server/config.xml --pid-file=/run/clickhouse-server/clickhouse-server.pid
             └─1229978 /usr/bin/clickhouse-server --config=/etc/clickhouse-server/config.xml --pid-file=/run/clickhouse-server/clickhouse-server.pid

Dec 18 19:24:26 clickhouse-lab1.example.com systemd[1]: Starting ClickHouse Server (analytic DBMS for big data)...
```

**Explanation**

`enable --now` starts the service now and after every reboot. The loop waits until the server answers a query.

`clickhouse-watchdog` is the parent process that watches the server.

## 0-6. Connect for the first time

**Input**

```bash
clickhouse-client -q "SELECT version() AS version, currentUser() AS user, hostName() AS host, uptime() AS uptime_sec FORMAT PrettyCompact"
```

**Output**

```text
   ┌─version─────┬─user────┬─host────────────────────────┬─uptime_sec─┐
1. │ 26.11.24.18 │ default │ clickhouse-lab1.example.com │          0 │
   └─────────────┴─────────┴─────────────────────────────┴────────────┘
```

**Explanation**

You are connected to version 26.11.24.18 as the `default` user. `uptime_sec` is 0 because the server has just started.

## 0-7. Check the open ports

**Input**

```bash
ss -lntp | grep -E 'Local|clickhouse'
```

**Output**

```text
State  Recv-Q Send-Q Local Address:Port Peer Address:PortProcess                                       
LISTEN 0      4096       127.0.0.1:8123      0.0.0.0:*    users:(("clickhouse-serv",pid=1229978,fd=49))
LISTEN 0      4096       127.0.0.1:9009      0.0.0.0:*    users:(("clickhouse-serv",pid=1229978,fd=45))
LISTEN 0      4096       127.0.0.1:9005      0.0.0.0:*    users:(("clickhouse-serv",pid=1229978,fd=52))
LISTEN 0      4096       127.0.0.1:9004      0.0.0.0:*    users:(("clickhouse-serv",pid=1229978,fd=51))
LISTEN 0      4096       127.0.0.1:9000      0.0.0.0:*    users:(("clickhouse-serv",pid=1229978,fd=50))
```

**Explanation**

Every port listens on `127.0.0.1` only, so **nothing outside the server can connect**.

| Port | Used for |
|---|---|
| 8123 | HTTP |
| 9000 | Native ClickHouse protocol (`clickhouse-client`) |
| 9004 | MySQL compatibility |
| 9005 | PostgreSQL compatibility |
| 9009 | Replication traffic between servers |

---

[Index](README.md) | [Next](01-architecture.md)
