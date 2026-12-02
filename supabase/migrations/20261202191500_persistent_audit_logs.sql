-- Persistent audit trail for Shift Scheduler Preview
create table if not exists public.audit_logs (
    id bigint generated always as identity primary key,
    actor_user_id uuid not null references auth.users(id) on delete restrict,
    employee_id bigint references public.employees(id) on delete set null,
    actor_name text not null,
    actor_role text not null,
    action text not null,
    target text not null default '',
    reason text not null default '',
    day_index integer,
    created_at timestamptz not null default now()
);

create index if not exists audit_logs_created_at_idx on public.audit_logs (created_at desc);
create index if not exists audit_logs_actor_user_id_idx on public.audit_logs (actor_user_id);

alter table public.audit_logs enable row level security;

drop policy if exists audit_logs_manager_read on public.audit_logs;
create policy audit_logs_manager_read on public.audit_logs
for select to authenticated
using (exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role in ('Supervisor','Team Leader')
));

drop policy if exists audit_logs_own_read on public.audit_logs;
create policy audit_logs_own_read on public.audit_logs
for select to authenticated
using (actor_user_id = auth.uid());

revoke all on public.audit_logs from anon, authenticated;
grant select on public.audit_logs to authenticated;
grant usage, select on sequence public.audit_logs_id_seq to authenticated;

create or replace function public.append_audit_log(
    p_action text,
    p_target text default '',
    p_reason text default '',
    p_day_index integer default null
)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare
    v_profile public.profiles%rowtype;
    v_id bigint;
begin
    select * into v_profile
    from public.profiles
    where id = auth.uid();

    if not found then
        raise exception 'Authenticated profile not found';
    end if;

    insert into public.audit_logs (
        actor_user_id, employee_id, actor_name, actor_role,
        action, target, reason, day_index
    ) values (
        auth.uid(),
        v_profile.employee_id,
        coalesce(nullif(v_profile.full_name, ''), v_profile.email),
        v_profile.role,
        left(coalesce(p_action, ''), 200),
        left(coalesce(p_target, ''), 500),
        left(coalesce(p_reason, ''), 1000),
        p_day_index
    )
    returning id into v_id;

    return v_id;
end;
$$;

revoke all on function public.append_audit_log(text,text,text,integer) from public, anon;
grant execute on function public.append_audit_log(text,text,text,integer) to authenticated;

-- Publish the immutable audit table so manager dashboards receive new entries instantly.
do $
begin
    if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = 'audit_logs'
    ) then
        alter publication supabase_realtime add table public.audit_logs;
    end if;
end $;
