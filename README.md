# oracle-swap-check

Your swap chart keeps climbing. These scripts tell you whether that matters.

They come from a post I wrote after watching swap on an OCI Base Database system climb from zero to 38% in three weeks: [Your swap Utilization chart keeps climbing. Don't panic yet.](ADD-MEDIUM-LINK)

The short version: the Swap Utilization chart shows how full swap is, not how busy. What matters is whether anything is being read back from swap, who owns what's sitting there, and whether the SGA can be swapped at all. Two shell scripts and two SQL files answer those questions.

| File | What it does | Changes anything? |
| --- | --- | --- |
| `swap_by_owner.sh` | Accounts for all swap in use, shared memory included, and groups processes by kind | No |
| `swap_metric.sh` | Publishes swap-in and swap-out MB to OCI Monitoring as custom metrics, so you can alarm on real swapping | Posts metrics only |
| `sql/awr_swap_history.sql` | Swap traffic per hour from AWR (`DBA_HIST_OSSTAT`) | No |
| `sql/night_jobs.sql` | Stats runs, maintenance tasks, scheduler jobs and RMAN backups from the last 8 days, to line up against swap bursts | No |

## First, the 10-second check

```bash
vmstat 1 10
```

If `si` and `so` stay at 0, nothing is being swapped right now, whatever the chart says. The scripts below tell you why the chart looks the way it does.

## swap_by_owner.sh

`VmSwap` in `/proc/<pid>/status` only counts a process's private memory. On a Grid/ASM host that misses a lot: ASM runs on automatic memory management, so its SGA sits in ordinary pages under `/dev/shm` and can be swapped. This script reads each instance's shared memory once, from its PMON, and accounts for the rest.

```bash
sudo ./swap_by_owner.sh        # top 3 processes per group
sudo ./swap_by_owner.sh 5      # top 5
```

It needs root to read the instances' shared memory. Without root it still runs, with a warning, and the shared-memory line reads 0.

Sample output from a 32 GB Base Database VM (rounded, processes trimmed):

```text
Swap in use: 3720 MB
  2295 MB  private memory of processes (listed below)
  1179 MB  shared memory of Oracle instances (mostly SGA)
   246 MB  the rest: files in tmpfs (/dev/shm, /tmp, /run) and swap cache

ASM / Grid                                  925 MB   40%
Oracle background (ora_*)                   735 MB   32%
Monitoring and management (AHF, DCS, OEM)   538 MB   23%
...
```

Groups: Oracle background, remote sessions, local sessions, ASM / Grid, listener, ORDS, monitoring and management (AHF, DCS, OEM agents), other Java, everything else.

## swap_metric.sh

Base Database publishes `SwapUtilization`, which is occupancy. It doesn't publish a swap-in rate. This script reads `pswpin` and `pswpout` from `/proc/vmstat` and posts the MB moved since its last run as `SwapInMB` and `SwapOutMB` in the `custom_dbhost` namespace.

1. Edit the top of the script: `COMPARTMENT_OCID`, `REGION`, and `AUTH` (instance principal by default; set `AUTH=""` to use `~/.oci/config`).
2. Allow the host to post metrics, for example:
   ```text
   allow dynamic-group <db-hosts> to use metrics in compartment <compartment>
     where target.metrics.namespace = 'custom_dbhost'
   ```
3. Dry run. The first run saves a baseline, the second prints the JSON it would post:
   ```bash
   sudo DRYRUN=1 ./swap_metric.sh
   sudo DRYRUN=1 ./swap_metric.sh
   ```
4. Schedule it in root's crontab:
   ```text
   */5 * * * * /usr/local/bin/swap_metric.sh
   ```

Notes:

- State is kept in `/var/lib/swap_metric`, readable by root only. Never point it at `/tmp` or `/var/tmp`: root reads that file, and anything world-writable can be tampered with.
- A reboot is detected by boot ID, so the counter reset doesn't post a false spike.
- The state is saved only after OCI accepts the post, and the reply's `failed-metrics-count` is checked, so a failed post loses nothing and a rejected metric is reported.
- Custom metrics go to the `telemetry-ingestion` endpoint, not `telemetry`.

Suggested alarms:

| Alarm | Query | Meaning |
| --- | --- | --- |
| Swap is thrashing | `SwapInMB[5m].sum() > 30`, pending 15 minutes | Processes are reading memory back from disk |
| Memory is short | Memory Utilization > 90 for 15 minutes | Less than 10% available (that chart plots memory in use) |
| Swap is nearly full | `SwapUtilization > 90` | The next burst has nowhere to go |

Set thresholds from a week of your own numbers.

## SQL

Both files run in `CDB$ROOT` as SYSDBA.

- `awr_swap_history.sql` uses `DBA_HIST_OSSTAT` (`VM_OUT_BYTES`, `VM_IN_BYTES`). AWR keeps 8 days by default, so run it soon after you notice the chart.
- `night_jobs.sql` uses `CDB_OPTSTAT_OPERATIONS`, `CDB_AUTOTASK_JOB_HISTORY`, `CDB_SCHEDULER_JOB_RUN_DETAILS` and `V$RMAN_BACKUP_JOB_DETAILS`.

The `DBA_HIST` views need the Diagnostics Pack. OCI Base Database Enterprise Edition with license included has it; on BYOL, check your licence.

## Tested on

- OCI Base Database VM, Oracle AI Database 26ai (23.26.4), Grid Infrastructure with ASM, Oracle Linux 8.10.
- `swap_metric.sh` was tested against a stand-in for the `oci` command. The real post to OCI Monitoring, and instance principal sign-in from a DB system node, still need confirming on your own tenancy.
- The ORDS, OEM agent and remote-session groups in `swap_by_owner.sh` weren't exercised, because nothing in them was swapped on the test host. If you run it on a host that has them, I'd like to see the output: open an issue.

## Please don't

Run `swapoff -a && swapon -a` to empty the chart. It forces everything in swap back into RAM at once, which can trigger the OOM killer, and the pages go straight back out on the next burst. Oracle's Linux team explains why in their [Linux swapping FAQ](https://blogs.oracle.com/linux/linux-swapping-faq).

## Licence

MIT. See `LICENSE`.
