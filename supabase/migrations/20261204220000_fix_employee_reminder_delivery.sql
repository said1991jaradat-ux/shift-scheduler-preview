-- Ensure scheduled reminders always reach the employee, even when the employee
-- record has no shift label. A missing shift may limit shift-specific manager
-- routing, but must never suppress the employee's own notification.

create or replace function public.notify_break_employee_and_supervisors(
    p_employee_id bigint,
    p_title text,
    p_message text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_shift text;
begin
    select e.employee_data ->> 'shift'
      into v_shift
      from public.employees e
     where e.id = p_employee_id;

    -- Do not return when v_shift is null: the employee still needs the notice.
    insert into public.user_notifications
        (recipient_user_id, recipient_employee_id, title, message, created_by)
    select distinct
        p.id,
        p.employee_id,
        left(coalesce(p_title, ''), 200),
        left(coalesce(p_message, ''), 2000),
        auth.uid()
    from public.profiles p
    left join public.employees manager_employee on manager_employee.id = p.employee_id
    where p.employee_id = p_employee_id
       or (
            p.role = 'Supervisor'
            and (
                p.employee_id = 19
                or (p.employee_id = 3 and v_shift = 'A')
                or (p.employee_id = 34 and v_shift = 'C')
            )
       )
       or (
            p.role = 'Team Leader'
            and v_shift is not null
            and manager_employee.employee_data ->> 'shift' = v_shift
       );
end;
$$;

revoke all on function public.notify_break_employee_and_supervisors(bigint,text,text)
    from public, anon, authenticated;
