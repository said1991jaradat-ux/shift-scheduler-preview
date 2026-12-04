-- Repair date-key matching for manager-entered one-day schedule actions.
-- Use explicit digit ranges so PostgreSQL regex parsing is unambiguous.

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
            (employee_id, schedule_date, action_type, departure_slot, updated_at)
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
            now()
        from jsonb_each(new.employee_data -> 'dayAdjustments') as entry
        where entry.key ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
          and entry.value ->> 'type' in ('leave','departure')
        on conflict (employee_id, schedule_date) do update
            set action_type = excluded.action_type,
                departure_slot = excluded.departure_slot,
                updated_at = excluded.updated_at;
    end if;
    return new;
end;
$$;

-- Rebuild all published actions from the current employee records.
delete from public.employee_day_schedule_actions;

insert into public.employee_day_schedule_actions
    (employee_id, schedule_date, action_type, departure_slot, updated_at)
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
    now()
from public.employees e
cross join lateral jsonb_each(e.employee_data -> 'dayAdjustments') as entry
where jsonb_typeof(e.employee_data -> 'dayAdjustments') = 'object'
  and entry.key ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
  and entry.value ->> 'type' in ('leave','departure')
on conflict (employee_id, schedule_date) do update
    set action_type = excluded.action_type,
        departure_slot = excluded.departure_slot,
        updated_at = excluded.updated_at;
