-- Re-arm the 10-minute break reminder whenever a planned break time changes.
-- The dispatcher has one unique row per employee/day/type. Without clearing a
-- stale dispatch, changing a break after its earlier reminder would suppress
-- the reminder for the newly assigned time.

create or replace function public.reset_break_start_reminder_on_reschedule()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if OLD.planned_start_at is distinct from NEW.planned_start_at
       or OLD.is_exempt is distinct from NEW.is_exempt then
        delete from public.schedule_reminder_dispatches d
         where d.schedule_date = NEW.schedule_date
           and d.employee_id = NEW.employee_id
           and d.reminder_type = 'break_start'
           and (
               NEW.is_exempt
               or NEW.planned_start_at is null
               or d.scheduled_for is distinct from NEW.planned_start_at
           );
    end if;

    return NEW;
end;
$$;

drop trigger if exists break_schedule_reset_reminder on public.break_schedule_items;
create trigger break_schedule_reset_reminder
after update of planned_start_at, is_exempt
on public.break_schedule_items
for each row
execute function public.reset_break_start_reminder_on_reschedule();

-- Reconcile existing current-day dispatches whose stored target no longer
-- matches the currently saved break time. This includes Hamdan's rescheduled
-- break and is safe for other employees whose breaks were also moved.
with operational_day as (
    select (
        (now() at time zone 'Asia/Hebron')::date
        - case
            when extract(hour from now() at time zone 'Asia/Hebron') < 8
            then 1 else 0
          end
    ) as schedule_date
)
delete from public.schedule_reminder_dispatches d
using public.break_schedule_items b, operational_day od
where d.schedule_date = od.schedule_date
  and b.schedule_date = d.schedule_date
  and b.employee_id = d.employee_id
  and d.reminder_type = 'break_start'
  and (
      b.is_exempt
      or b.planned_start_at is null
      or d.scheduled_for is distinct from b.planned_start_at
  );
