-- Allow only the employee who created a pending break-swap request to cancel it.
-- Cancellation never changes either employee's scheduled break time.

create or replace function public.cancel_employee_break_swap(
    p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_req public.break_schedule_swap_requests%rowtype;
begin
    select * into v_req
      from public.break_schedule_swap_requests
     where id = p_request_id
     for update;

    if not found then
        raise exception 'Swap request not found';
    end if;

    if v_req.requester_user_id <> auth.uid() then
        raise exception 'Only the employee who sent this request can cancel it';
    end if;

    if v_req.status <> 'pending' then
        raise exception 'Only a pending swap request can be cancelled';
    end if;

    update public.break_schedule_swap_requests
       set status = 'cancelled',
           responded_by = auth.uid(),
           responded_at = now()
     where id = p_request_id;

    return jsonb_build_object('ok', true, 'status', 'cancelled');
end;
$$;

revoke all on function public.cancel_employee_break_swap(uuid) from public, anon;
grant execute on function public.cancel_employee_break_swap(uuid) to authenticated;
