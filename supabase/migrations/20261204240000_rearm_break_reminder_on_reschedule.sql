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
-- matches the currently saved break time.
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

-- Immediate recovery scan: if a break is already within the next 12 minutes
-- when this migration is run, issue its reminder now instead of waiting for
-- the next cron tick. The unique dispatch key prevents duplicate reminders.
do $$
declare
    v_now timestamptz := now();
    v_schedule_date date;
    v_break record;
    v_inserted_id bigint;
begin
    v_schedule_date := (v_now at time zone 'Asia/Hebron')::date
        - case
            when extract(hour from v_now at time zone 'Asia/Hebron') < 8
            then 1 else 0
          end;

    for v_break in
        select b.employee_id,
               b.planned_start_at,
               coalesce(e.employee_data ->> 'name', 'الموظف #' || b.employee_id::text) as employee_name
          from public.break_schedule_items b
          join public.employees e on e.id = b.employee_id
         where b.schedule_date = v_schedule_date
           and b.is_exempt = false
           and b.planned_start_at > v_now
           and b.planned_start_at <= v_now + interval '12 minutes'
           and not exists (
               select 1
                 from public.employee_break_sessions s
                where s.employee_id = b.employee_id
                  and s.ended_at is null
           )
    loop
        v_inserted_id := null;
        insert into public.schedule_reminder_dispatches
            (schedule_date, employee_id, reminder_type, scheduled_for)
        values
            (v_schedule_date, v_break.employee_id, 'break_start', v_break.planned_start_at)
        on conflict (schedule_date, employee_id, reminder_type) do nothing
        returning id into v_inserted_id;

        if v_inserted_id is not null then
            perform public.notify_break_employee_and_supervisors(
                v_break.employee_id,
                'تذكير: موعد الاستراحة بعد 10 دقائق',
                format('تنبيه للموظف %s: تبدأ استراحتك بعد 10 دقائق تقريبًا، الساعة %s.',
                    v_break.employee_name,
                    to_char(v_break.planned_start_at at time zone 'Asia/Hebron', 'HH24:MI'))
            );
        end if;
    end loop;
end;
$$;
