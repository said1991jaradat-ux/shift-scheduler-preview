-- Make the 10-minute reminder dispatch tolerant of minute-level cron timing.
-- pg_cron runs once per minute; a narrow one-minute window can be skipped when
-- consecutive runs straddle the edge by a few seconds. The unique dispatch key
-- still guarantees that each employee receives each reminder type once per day.

create or replace function public.dispatch_upcoming_schedule_reminders()
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_now timestamptz := now();
    v_local_now timestamp := now() at time zone 'Asia/Hebron';
    v_schedule_date date;
    v_employee record;
    v_scheduled_for timestamptz;
    v_employee_name text;
    v_count integer := 0;
    v_inserted_id bigint;
begin
    -- The operational schedule day runs from 08:00 through 07:59.
    v_schedule_date := v_local_now::date
        - case when extract(hour from v_local_now) < 8 then 1 else 0 end;

    -- Work-start reminders: first assigned hourly slot in the employee's daily roster.
    for v_employee in
        select e.id as employee_id,
               coalesce(e.employee_data ->> 'name', 'الموظف #' || e.id::text) as employee_name,
               min(slot.ordinality)::integer - 1 as first_slot
          from public.employees e
          cross join lateral jsonb_array_elements(
              case
                  when jsonb_typeof(e.employee_data -> 'hourly' -> (extract(dow from v_schedule_date)::integer)::text) = 'array'
                  then e.employee_data -> 'hourly' -> (extract(dow from v_schedule_date)::integer)::text
                  else '[]'::jsonb
              end
          ) with ordinality as slot(value, ordinality)
         where slot.value is not null
           and slot.value <> 'null'::jsonb
           and slot.value <> 'false'::jsonb
           and slot.value <> '""'::jsonb
           and not (
               coalesce(e.employee_data -> 'offDays', '[]'::jsonb)
               @> jsonb_build_array(extract(dow from v_schedule_date)::integer)
           )
         group by e.id, e.employee_data
    loop
        -- Slot 0 starts at 08:00; slot 23 starts at 07:00 the next morning.
        v_scheduled_for := (
            v_schedule_date::timestamp
            + interval '8 hours'
            + make_interval(hours => v_employee.first_slot)
        ) at time zone 'Asia/Hebron';

        -- Wider than one minute so a small cron start-time offset cannot miss it.
        if v_scheduled_for >= v_now + interval '9 minutes'
           and v_scheduled_for < v_now + interval '11 minutes' then
            v_inserted_id := null;
            insert into public.schedule_reminder_dispatches
                (schedule_date, employee_id, reminder_type, scheduled_for)
            values (v_schedule_date, v_employee.employee_id, 'work_start', v_scheduled_for)
            on conflict (schedule_date, employee_id, reminder_type) do nothing
            returning id into v_inserted_id;

            if v_inserted_id is not null then
                perform public.notify_break_employee_and_supervisors(
                    v_employee.employee_id,
                    'تذكير: موعد بدء الدوام بعد 10 دقائق',
                    format('تنبيه للموظف %s: يبدأ دوامك بعد 10 دقائق، الساعة %s.',
                        v_employee.employee_name,
                        to_char(v_scheduled_for at time zone 'Asia/Hebron', 'HH24:MI'))
                );
                v_count := v_count + 1;
            end if;
        end if;
    end loop;

    -- Break reminders use the persisted break schedule, not a browser timer.
    for v_employee in
        select b.employee_id,
               b.planned_start_at,
               coalesce(e.employee_data ->> 'name', 'الموظف #' || b.employee_id::text) as employee_name
          from public.break_schedule_items b
          join public.employees e on e.id = b.employee_id
         where b.schedule_date = v_schedule_date
           and b.is_exempt = false
           and b.planned_start_at is not null
           and not exists (
               select 1
                 from public.employee_break_sessions s
                where s.employee_id = b.employee_id
                  and s.ended_at is null
           )
    loop
        if v_employee.planned_start_at >= v_now + interval '9 minutes'
           and v_employee.planned_start_at < v_now + interval '11 minutes' then
            v_inserted_id := null;
            insert into public.schedule_reminder_dispatches
                (schedule_date, employee_id, reminder_type, scheduled_for)
            values (v_schedule_date, v_employee.employee_id, 'break_start', v_employee.planned_start_at)
            on conflict (schedule_date, employee_id, reminder_type) do nothing
            returning id into v_inserted_id;

            if v_inserted_id is not null then
                perform public.notify_break_employee_and_supervisors(
                    v_employee.employee_id,
                    'تذكير: موعد الاستراحة بعد 10 دقائق',
                    format('تنبيه للموظف %s: تبدأ استراحتك بعد 10 دقائق، الساعة %s.',
                        v_employee.employee_name,
                        to_char(v_employee.planned_start_at at time zone 'Asia/Hebron', 'HH24:MI'))
                );
                v_count := v_count + 1;
            end if;
        end if;
    end loop;

    return v_count;
end;
$$;

revoke all on function public.dispatch_upcoming_schedule_reminders() from public, anon, authenticated;

-- Ensure the periodic dispatcher remains installed exactly once.
do $$
declare
    v_job_id bigint;
begin
    for v_job_id in
        select jobid from cron.job where jobname = 'shift-scheduler-10-minute-reminders'
    loop
        perform cron.unschedule(v_job_id);
    end loop;

    perform cron.schedule(
        'shift-scheduler-10-minute-reminders',
        '* * * * *',
        'select public.dispatch_upcoming_schedule_reminders();'
    );
end;
$$;
