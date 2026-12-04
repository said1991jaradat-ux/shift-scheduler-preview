-- Apply manager-entered date-only leave/departure actions to scheduled reminders.
-- Full-day administrative leave suppresses work and break reminders for that date.
-- Early departure suppresses only break reminders planned at/after the departure time.
-- Future dispatch rows are reset when an employee's dayAdjustments JSON changes,
-- so clearing or revising an action lets the dispatcher evaluate the new state.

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
    v_count integer := 0;
    v_inserted_id bigint;
begin
    -- The operational schedule day runs from 08:00 through 07:59.
    v_schedule_date := v_local_now::date
        - case when extract(hour from v_local_now) < 8 then 1 else 0 end;

    -- Work-start reminders. A manager-entered full-day leave suppresses this.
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
           and coalesce(
               e.employee_data -> 'dayAdjustments' -> v_schedule_date::text ->> 'type',
               ''
           ) <> 'leave'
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

    -- Break reminders also honor full-day leave and early-departure cutoff.
    for v_employee in
        select b.employee_id,
               b.planned_start_at,
               coalesce(e.employee_data ->> 'name', 'الموظف #' || b.employee_id::text) as employee_name
          from public.break_schedule_items b
          join public.employees e on e.id = b.employee_id
         where b.schedule_date = v_schedule_date
           and b.is_exempt = false
           and b.planned_start_at is not null
           and coalesce(
               e.employee_data -> 'dayAdjustments' -> v_schedule_date::text ->> 'type',
               ''
           ) <> 'leave'
           and case
               when e.employee_data -> 'dayAdjustments' -> v_schedule_date::text ->> 'type' = 'departure'
               then b.planned_start_at < (
                   (
                       v_schedule_date::timestamp
                       + interval '8 hours'
                       + make_interval(hours =>
                           (e.employee_data -> 'dayAdjustments' -> v_schedule_date::text ->> 'departureSlot')::integer
                       )
                   ) at time zone 'Asia/Hebron'
               )
               else true
           end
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

-- Re-arm future reminders when an administrator changes or removes a
-- date-specific action in employee_data.dayAdjustments.
create or replace function public.reset_future_reminders_after_employee_day_adjustment()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if (OLD.employee_data -> 'dayAdjustments')
       is distinct from
       (NEW.employee_data -> 'dayAdjustments') then
        delete from public.schedule_reminder_dispatches d
         where d.employee_id = NEW.id
           and d.scheduled_for > now();
    end if;
    return NEW;
end;
$$;

drop trigger if exists employee_day_adjustment_reset_reminders on public.employees;
create trigger employee_day_adjustment_reset_reminders
after update of employee_data on public.employees
for each row
execute function public.reset_future_reminders_after_employee_day_adjustment();

-- Keep the one-minute dispatcher installed exactly once.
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
