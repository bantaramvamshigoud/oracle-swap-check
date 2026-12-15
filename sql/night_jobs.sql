-- night_jobs.sql
-- What ran on the database in the last 8 days, to line up against swap bursts.
-- Run in CDB$ROOT as SYSDBA. CDB_ views are used on purpose: from the root,
-- the DBA_ views miss jobs that live inside a PDB.
set lines 200 pages 200 trimspool on

prompt == Statistics gathering, automatic and manual
select con_id, operation, target,
       to_char(start_time,'DD-MON HH24:MI') started,
       to_char(end_time,'DD-MON HH24:MI') ended,
       round((cast(end_time as date) - cast(start_time as date)) * 1440) mins,
       status
from cdb_optstat_operations
where start_time > systimestamp - interval '8' day
order by start_time;

prompt == Automatic maintenance tasks
select con_id, client_name, window_name,
       to_char(job_start_time,'DD-MON HH24:MI') started, job_duration, job_status
from cdb_autotask_job_history
where job_start_time > systimestamp - interval '8' day
order by job_start_time;

prompt == Scheduler jobs longer than 2 minutes
select con_id, owner, job_name,
       to_char(actual_start_date,'DD-MON HH24:MI') started, run_duration, status
from cdb_scheduler_job_run_details
where actual_start_date > systimestamp - interval '8' day
  and run_duration > interval '2' minute
order by actual_start_date;

prompt == RMAN backups
select to_char(start_time,'DD-MON HH24:MI') started, to_char(end_time,'HH24:MI') ended,
       input_type, status, round(elapsed_seconds/60) mins
from v$rman_backup_job_details
where start_time > sysdate - 8
order by start_time;
