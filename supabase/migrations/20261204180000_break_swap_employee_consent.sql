-- Employee-consent workflow for break swaps.
-- Requests do not change schedules until the target employee approves.

create table if not exists public.break_schedule_swap_requests (
    id uuid primary key default gen_random_uuid(),
    schedule_date date not null,
    requester_employee_id bigint not null references public.employees(id) on delete cascade,
    target_employee_id bigint not null references public.employees(id) on delete cascade,
    requester_user_id uuid not null references auth.users(id) on delete cascade,
    target_user_id uuid not null references auth.users(id) on delete cascade,
    requester_start_at timestamptz not null,
    target_start_at timestamptz not null,
    status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
    responded_by uuid references auth.users(id) on delete set null,
    responded_at timestamptz,
    created_at timestamptz not null default now(),
    constraint break_swap_different_employees check (requester_employee_id <> target_employee_id)
);

create index if not exists break_swap_requests_target_pending_idx
    on public.break_schedule_swap_requests(target_user_id, schedule_date, created_at desc)
    where status = 'pending';
create index if not exists break_swap_requests_requester_idx
    on public.break_schedule_swap_requests(requester_user_id, schedule_date, created_at desc);
create unique index if not exists break_swap_requests_one_pending_pair_idx
    on public.break_schedule_swap_requests(
        schedule_date,
        least(requester_employee_id, target_employee_id),
        greatest(requester_employee_id, target_employee_id)
    )
    where status = 'pending';

alter table public.break_schedule_swap_requests enable row level security;
drop policy if exists break_swap_requests_read_participants_manager on public.break_schedule_swap_requests;
create policy break_swap_requests_read_participants_manager
on public.break_schedule_swap_requests for select to authenticated
using (
    requester_user_id = auth.uid()
    or target_user_id = auth.uid()
    or exists (
        select 1 from public.profiles p
        where p.id = auth.uid() and p.role in ('Supervisor','Team Leader')
    )
);
revoke all on public.break_schedule_swap_requests from anon, authenticated;
grant select on public.break_schedule_swap_requests to authenticated;

-- Disable the legacy immediate-swap RPC so no old client can bypass consent.
revoke all on function public.swap_employee_break_schedule(date,bigint) from public, anon, authenticated;

create or replace function public.request_employee_break_swap(
    p_schedule_date date,
    p_other_employee_id bigint
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_actor public.profiles%rowtype;
    v_target public.profiles%rowtype;
    v_own_start timestamptz;
    v_other_start timestamptz;
    v_own_exempt boolean;
    v_other_exempt boolean;
    v_request_id uuid;
begin
    select * into v_actor from public.profiles where id = auth.uid();
    if not found or v_actor.employee_id is null or v_actor.role <> 'Agent' then
        raise exception 'Only an authenticated employee can request a swap';
    end if;
    if v_actor.employee_id = p_other_employee_id then
        raise exception 'Choose another employee';
    end if;

    select * into v_target from public.profiles
     where employee_id = p_other_employee_id and role = 'Agent'
     limit 1;
    if not found then raise exception 'The selected employee account was not found'; end if;

    select planned_start_at, is_exempt into v_own_start, v_own_exempt
      from public.break_schedule_items
     where schedule_date = p_schedule_date and employee_id = v_actor.employee_id
     for update;
    if not found or v_own_start is null or v_own_exempt then
        raise exception 'Your break is not eligible for swapping';
    end if;

    select planned_start_at, is_exempt into v_other_start, v_other_exempt
      from public.break_schedule_items
     where schedule_date = p_schedule_date and employee_id = p_other_employee_id
     for update;
    if not found or v_other_start is null or v_other_exempt then
        raise exception 'The selected employee has no eligible scheduled break';
    end if;

    if exists (
        select 1 from public.employee_break_sessions
        where employee_id in (v_actor.employee_id, p_other_employee_id) and ended_at is null
    ) then
        raise exception 'A break has already started; the schedule can no longer be swapped';
    end if;

    if exists (
        select 1 from public.break_schedule_swap_requests
        where schedule_date = p_schedule_date and status = 'pending'
          and ((requester_employee_id = v_actor.employee_id and target_employee_id = p_other_employee_id)
            or (requester_employee_id = p_other_employee_id and target_employee_id = v_actor.employee_id))
    ) then
        raise exception 'There is already a pending swap request between these employees';
    end if;

    insert into public.break_schedule_swap_requests (
        schedule_date, requester_employee_id, target_employee_id,
        requester_user_id, target_user_id, requester_start_at, target_start_at
    ) values (
        p_schedule_date, v_actor.employee_id, p_other_employee_id,
        auth.uid(), v_target.id, v_own_start, v_other_start
    ) returning id into v_request_id;

    return jsonb_build_object('ok', true, 'request_id', v_request_id, 'status', 'pending');
end;
$$;

create or replace function public.respond_employee_break_swap(
    p_request_id uuid,
    p_approve boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_actor public.profiles%rowtype;
    v_req public.break_schedule_swap_requests%rowtype;
    v_own_start timestamptz;
    v_other_start timestamptz;
    v_own_exempt boolean;
    v_other_exempt boolean;
begin
    select * into v_actor from public.profiles where id = auth.uid();
    if not found or v_actor.employee_id is null or v_actor.role <> 'Agent' then
        raise exception 'Only the requested employee can respond';
    end if;

    select * into v_req from public.break_schedule_swap_requests
     where id = p_request_id for update;
    if not found then raise exception 'Swap request not found'; end if;
    if v_req.target_user_id <> auth.uid() or v_req.target_employee_id <> v_actor.employee_id then
        raise exception 'Only the employee receiving this request can respond';
    end if;
    if v_req.status <> 'pending' then raise exception 'This request has already been answered'; end if;

    if p_approve then
        select planned_start_at, is_exempt into v_own_start, v_own_exempt
          from public.break_schedule_items
         where schedule_date = v_req.schedule_date and employee_id = v_req.requester_employee_id
         for update;
        if not found then raise exception 'The requester schedule no longer exists'; end if;

        select planned_start_at, is_exempt into v_other_start, v_other_exempt
          from public.break_schedule_items
         where schedule_date = v_req.schedule_date and employee_id = v_req.target_employee_id
         for update;
        if not found then raise exception 'Your schedule no longer exists'; end if;

        if v_own_exempt or v_other_exempt
           or v_own_start is distinct from v_req.requester_start_at
           or v_other_start is distinct from v_req.target_start_at then
            raise exception 'The schedule changed after this request was sent; ask for a new request';
        end if;

        if exists (
            select 1 from public.employee_break_sessions
            where employee_id in (v_req.requester_employee_id, v_req.target_employee_id)
              and ended_at is null
        ) then
            raise exception 'A break has already started; this request can no longer be approved';
        end if;

        update public.break_schedule_items
           set planned_start_at = v_other_start, updated_by = auth.uid(), updated_at = now()
         where schedule_date = v_req.schedule_date and employee_id = v_req.requester_employee_id;
        update public.break_schedule_items
           set planned_start_at = v_own_start, updated_by = auth.uid(), updated_at = now()
         where schedule_date = v_req.schedule_date and employee_id = v_req.target_employee_id;

        insert into public.break_schedule_events (
            schedule_date, actor_user_id, actor_employee_id,
            first_employee_id, second_employee_id, first_old_start, second_old_start
        ) values (
            v_req.schedule_date, auth.uid(), v_actor.employee_id,
            v_req.requester_employee_id, v_req.target_employee_id,
            v_own_start, v_other_start
        );
    end if;

    update public.break_schedule_swap_requests
       set status = case when p_approve then 'approved' else 'rejected' end,
           responded_by = auth.uid(), responded_at = now()
     where id = p_request_id;

    return jsonb_build_object('ok', true, 'status', case when p_approve then 'approved' else 'rejected' end);
end;
$$;

revoke all on function public.request_employee_break_swap(date,bigint) from public, anon;
revoke all on function public.respond_employee_break_swap(uuid,boolean) from public, anon;
grant execute on function public.request_employee_break_swap(date,bigint) to authenticated;
grant execute on function public.respond_employee_break_swap(uuid,boolean) to authenticated;

do $$
begin
    if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime' and schemaname = 'public'
          and tablename = 'break_schedule_swap_requests'
    ) then
        alter publication supabase_realtime add table public.break_schedule_swap_requests;
    end if;
end $$;
