-- Store the duration of a date-specific early departure without exposing
-- administrative notes to employee accounts.
alter table public.employee_day_schedule_actions
    add column if not exists departure_minutes integer not null default 0;

alter table public.employee_day_schedule_actions
    drop constraint if exists employee_day_schedule_actions_departure_minutes_check;

alter table public.employee_day_schedule_actions
    add constraint employee_day_schedule_actions_departure_minutes_check
    check (
        departure_minutes between 0 and 180
        and (action_type = 'departure' or departure_minutes = 0)
    );

create or replace function public.sync_employee_day_schedule_actions()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    delete from public.employee_day_schedule_actions
     where employee_id = new.id;

    if jsonb_typeof(new.employee_data -> 'dayAdjustments') = 'object' then
        insert into public.employee_day_schedule_actions
            (employee_id, schedule_date, action_type, departure_slot, departure_minutes, updated_at)
        select
            new.id,
            entry.key::date,
            entry.value ->> 'type',
            case
                when entry.value ->> 'type' = 'departure'
                 and coalesce(entry.value ->> 'departureSlot', '') ~ '^[0-9]+$'
                then (entry.value ->> 'departureSlot')::integer
                else null
            end,
            case
                when entry.value ->> 'type' = 'departure'
                 and coalesce(entry.value ->> 'departureMinutes', '') ~ '^[0-9]+$'
                then least(180, greatest(0, (entry.value ->> 'departureMinutes')::integer))
                else 0
            end,
            now()
        from jsonb_each(new.employee_data -> 'dayAdjustments') as entry
        where entry.key ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
          and entry.value ->> 'type' in ('leave','departure')
        on conflict (employee_id, schedule_date) do update
            set action_type = excluded.action_type,
                departure_slot = excluded.departure_slot,
                departure_minutes = excluded.departure_minutes,
                updated_at = excluded.updated_at;
    end if;
    return new;
end;
$$;

-- Rebuild the public schedule projection from the private employee records.
delete from public.employee_day_schedule_actions;

insert into public.employee_day_schedule_actions
    (employee_id, schedule_date, action_type, departure_slot, departure_minutes, updated_at)
select
    e.id,
    entry.key::date,
    entry.value ->> 'type',
    case
        when entry.value ->> 'type' = 'departure'
         and coalesce(entry.value ->> 'departureSlot', '') ~ '^[0-9]+$'
        then (entry.value ->> 'departureSlot')::integer
        else null
    end,
    case
        when entry.value ->> 'type' = 'departure'
         and coalesce(entry.value ->> 'departureMinutes', '') ~ '^[0-9]+$'
        then least(180, greatest(0, (entry.value ->> 'departureMinutes')::integer))
        else 0
    end,
    now()
from public.employees e
cross join lateral jsonb_each(e.employee_data -> 'dayAdjustments') as entry
where jsonb_typeof(e.employee_data -> 'dayAdjustments') = 'object'
  and entry.key ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  and entry.value ->> 'type' in ('leave','departure')
on conflict (employee_id, schedule_date) do update
    set action_type = excluded.action_type,
        departure_slot = excluded.departure_slot,
        departure_minutes = excluded.departure_minutes,
        updated_at = excluded.updated_at;
