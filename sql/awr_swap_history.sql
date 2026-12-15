-- awr_swap_history.sql
-- Swap traffic per AWR snapshot (MB paged out and in), last 14 days.
-- Run in CDB$ROOT as SYSDBA. Needs the Diagnostics Pack licence.
-- Hours with no traffic are left out (delta > 0); treat them as 0.
set lines 200 pages 200 trimspool on

select to_char(end_interval_time,'DD-MON HH24:MI') snap_end,
       round(sum(case when stat_name='VM_OUT_BYTES' then delta end)/1048576) out_mb,
       round(sum(case when stat_name='VM_IN_BYTES'  then delta end)/1048576) in_mb
from (select sn.snap_id, sn.end_interval_time, o.stat_name,
             o.value - lag(o.value) over (partition by o.instance_number, o.stat_name
                                          order by o.snap_id) delta
      from dba_hist_osstat o
      join dba_hist_snapshot sn
        on sn.snap_id = o.snap_id and sn.dbid = o.dbid
       and sn.instance_number = o.instance_number
      where o.stat_name in ('VM_IN_BYTES','VM_OUT_BYTES')
        and o.dbid = (select dbid from v$database)
        and sn.end_interval_time > systimestamp - interval '14' day)
where delta > 0          -- skips the reset after an instance restart
group by snap_id, end_interval_time
order by snap_id;
