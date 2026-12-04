-- Publish only the schedule effect of manager-entered date-specific actions.
-- Agents can read action type and departure time, but never the manager's private note.
create table if not exists public.employee_day_schedule_actions (
    employee_id bigint not null references public.employees(id) on delete cascade,
    schedule_date date not null,
    action_type text not null check (action_type in ('leave','departure')),
    departure_slot integer,
    updated_at timestamptz not null default now(),
    primary key (employee_id, schedule_date),
    constraint employee_day_schedule_actions_departure_check
        check (
            (action_type = 'leave' and departure_slot is null)
            or (action_type = 'departure' and departure_slot between 0 and 23)
        )
);

alter table public.employee_day_schedule_actions enable row level security;
drop policy if exists employee_day_schedule_actions_authenticated_read on public.employee_day_schedule_actions;
create policy employee_day_schedule_actions_authenticated_read
on public.employee_day_schedule_actions for select to authenticated
using (true);

revoke all on public.employee_day_schedule_actions from anon, public;
grant select on public.employee_day_schedule_actions to authenticated;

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
        where entry.key ~ '^\\d{4}-\\d{2}-\\d{2}$'
          and entry.value ->> 'type' in ('leave','departure')
        on conflict (employee_id, schedule_date) do update
            set action_type = excluded.action_type,
                departure_slot = excluded.departure_slot,
                updated_at = excluded.updated_at;
    end if;
    return new;
end;
$$;

drop trigger if exists employees_sync_day_schedule_actions on public.employees;
create trigger employees_sync_day_schedule_actions
after insert or update of employee_data on public.employees
for each row execute function public.sync_employee_day_schedule_actions();

-- Backfill actions already stored by managers before this migration.
do $$
declare r record;
begin
    for r in select id, employee_data from public.employees loop
        delete from public.employee_day_schedule_actions where employee_id = r.id;
        if jsonb_typeof(r.employee_data -> 'dayAdjustments') = 'object' then
            insert into public.employee_day_schedule_actions
                (employee_id, schedule_date, action_type, departure_slot)
            select
                r.id,
                entry.key::date,
                entry.value ->> 'type',
                case
                    when entry.value ->> 'type' = 'departure'
                     and coalesce(entry.value ->> 'departureSlot', '') ~ '^[0-9]+$'
                    then (entry.value ->> 'departureSlot')::integer
                    else null
                end
            from jsonb_each(r.employee_data -> 'dayAdjustments') as entry
            where entry.key ~ '^\\d{4}-\\d{2}-\\d{2}$'
              and entry.value ->> 'type' in ('leave','departure')
            on conflict (employee_id, schedule_date) do update
                set action_type = excluded.action_type,
                    departure_slot = excluded.departure_slot,
                    updated_at = now();
        end if;
    end loop;
end;
$$;
