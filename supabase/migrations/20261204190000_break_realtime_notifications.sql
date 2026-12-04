-- Real-time break notifications for the employee and their direct shift supervisors.
-- Additive only: existing break/session rows, policies and RPC contracts remain unchanged.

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

    if v_shift is null then
        return;
    end if;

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
            and manager_employee.employee_data ->> 'shift' = v_shift
       );
end;
$$;

revoke all on function public.notify_break_employee_and_supervisors(bigint,text,text)
    from public, anon, authenticated;

create or replace function public.notify_break_schedule_item_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_employee_name text;
    v_message text;
    v_time text;
begin
    if TG_OP = 'UPDATE'
       and OLD.planned_start_at is not distinct from NEW.planned_start_at
       and OLD.is_exempt is not distinct from NEW.is_exempt
       and OLD.exception_note is not distinct from NEW.exception_note then
        return NEW;
    end if;

    select coalesce(e.employee_data ->> 'name', 'الموظف #' || NEW.employee_id::text)
      into v_employee_name
      from public.employees e
     where e.id = NEW.employee_id;

    if NEW.planned_start_at is not null then
        v_time := to_char(NEW.planned_start_at at time zone 'Asia/Hebron', 'HH24:MI');
    else
        v_time := null;
    end if;

    if NEW.is_exempt then
        v_message := format('تم استثناء %s من جدول الاستراحات. %s',
            v_employee_name, coalesce(NEW.exception_note, ''));
    else
        v_message := format('تم تحديث موعد استراحة %s إلى %s.',
            v_employee_name, coalesce(v_time, 'غير محدد'));
    end if;

    perform public.notify_break_employee_and_supervisors(
        NEW.employee_id, 'تحديث جدول الاستراحات', v_message
    );
    return NEW;
end;
$$;

drop trigger if exists break_schedule_item_notify on public.break_schedule_items;
create trigger break_schedule_item_notify
after insert or update on public.break_schedule_items
for each row execute function public.notify_break_schedule_item_change();

create or replace function public.notify_employee_break_session_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_employee_name text;
    v_title text;
    v_message text;
begin
    select coalesce(e.employee_data ->> 'name', 'الموظف #' || NEW.employee_id::text)
      into v_employee_name
      from public.employees e
     where e.id = NEW.employee_id;

    if TG_OP = 'INSERT' then
        v_title := 'بدء الاستراحة';
        v_message := format('بدأ %s الاستراحة الآن.', v_employee_name);
    elsif OLD.ended_at is null and NEW.ended_at is not null then
        v_title := 'إنهاء الاستراحة';
        v_message := format('أنهى %s الاستراحة وعاد إلى العمل.', v_employee_name);
    else
        return NEW;
    end if;

    perform public.notify_break_employee_and_supervisors(
        NEW.employee_id, v_title, v_message
    );
    return NEW;
end;
$$;

drop trigger if exists employee_break_session_notify on public.employee_break_sessions;
create trigger employee_break_session_notify
after insert or update on public.employee_break_sessions
for each row execute function public.notify_employee_break_session_change();

create or replace function public.notify_break_swap_request_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_requester_name text;
    v_target_name text;
    v_title text;
    v_message text;
begin
    select coalesce(e.employee_data ->> 'name', 'موظف')
      into v_requester_name
      from public.employees e where e.id = NEW.requester_employee_id;

    select coalesce(e.employee_data ->> 'name', 'موظف')
      into v_target_name
      from public.employees e where e.id = NEW.target_employee_id;

    if TG_OP = 'INSERT' then
        v_title := 'طلب تبديل استراحة جديد';
        v_message := format('طلب %s تبديل موعد استراحته معك. موعده %s وموعدك %s.',
            v_requester_name,
            to_char(NEW.requester_start_at at time zone 'Asia/Hebron', 'HH24:MI'),
            to_char(NEW.target_start_at at time zone 'Asia/Hebron', 'HH24:MI'));
    elsif OLD.status is distinct from NEW.status then
        v_title := 'تحديث طلب تبديل الاستراحة';
        v_message := case NEW.status
            when 'approved' then format('وافق %s على طلب تبديل الاستراحة بينكما.', v_target_name)
            when 'rejected' then format('رفض %s طلب تبديل الاستراحة بينكما.', v_target_name)
            else format('تم تحديث حالة طلب التبديل بين %s و%s إلى %s.',
                v_requester_name, v_target_name, NEW.status)
        end;
    else
        return NEW;
    end if;

    -- Notify both employees and the managers responsible for either employee's shift.
    insert into public.user_notifications
        (recipient_user_id, recipient_employee_id, title, message, created_by)
    select distinct
        p.id,
        p.employee_id,
        left(v_title, 200),
        left(v_message, 2000),
        auth.uid()
    from public.profiles p
    left join public.employees manager_employee on manager_employee.id = p.employee_id
    where p.employee_id in (NEW.requester_employee_id, NEW.target_employee_id)
       or (
            p.role = 'Supervisor'
            and (
                p.employee_id = 19
                or (p.employee_id = 3 and exists (
                    select 1 from public.employees e
                    where e.id in (NEW.requester_employee_id, NEW.target_employee_id)
                      and e.employee_data ->> 'shift' = 'A'
                ))
                or (p.employee_id = 34 and exists (
                    select 1 from public.employees e
                    where e.id in (NEW.requester_employee_id, NEW.target_employee_id)
                      and e.employee_data ->> 'shift' = 'C'
                ))
            )
       )
       or (
            p.role = 'Team Leader'
            and manager_employee.employee_data ->> 'shift' in (
                select e.employee_data ->> 'shift'
                from public.employees e
                where e.id in (NEW.requester_employee_id, NEW.target_employee_id)
            )
       );

    return NEW;
end;
$$;

drop trigger if exists break_swap_request_notify on public.break_schedule_swap_requests;
create trigger break_swap_request_notify
after insert or update on public.break_schedule_swap_requests
for each row execute function public.notify_break_swap_request_change();
