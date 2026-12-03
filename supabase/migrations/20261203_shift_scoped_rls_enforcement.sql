-- Enforce shift-scoped RLS after the preview app has been updated.
-- Project: uvijhjprsfllubpyizst
-- Managers keep full read access. Mutations are restricted by can_manage_shift().
-- Said (employee 19) remains the global Supervisor.

CREATE OR REPLACE FUNCTION public.can_manage_leave_request(p_request_data jsonb)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT CASE
        WHEN COALESCE(p_request_data ->> 'employeeId', '') ~ '^[0-9]+$'
        THEN public.can_manage_employee((p_request_data ->> 'employeeId')::bigint)
        ELSE false
    END;
$$;

GRANT EXECUTE ON FUNCTION public.can_manage_leave_request(jsonb) TO authenticated;

-- Replace all existing employees policies so permissive legacy policies cannot bypass scope.
DO $$
DECLARE p record;
BEGIN
    FOR p IN SELECT policyname FROM pg_policies
             WHERE schemaname='public' AND tablename='employees'
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.employees', p.policyname);
    END LOOP;
END $$;

CREATE POLICY employees_manager_read_all
ON public.employees FOR SELECT TO authenticated
USING (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
    OR EXISTS (SELECT 1 FROM public.profiles p
               WHERE p.id=auth.uid() AND p.employee_id=employees.id)
);

CREATE POLICY employees_scoped_insert
ON public.employees FOR INSERT TO authenticated
WITH CHECK (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
    AND public.can_manage_shift(employee_data ->> 'shift')
);

CREATE POLICY employees_scoped_update
ON public.employees FOR UPDATE TO authenticated
USING (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
    AND public.can_manage_shift(employee_data ->> 'shift')
)
WITH CHECK (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
    AND public.can_manage_shift(employee_data ->> 'shift')
);

CREATE POLICY employees_scoped_delete
ON public.employees FOR DELETE TO authenticated
USING (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
    AND public.can_manage_shift(employee_data ->> 'shift')
);

-- Leave requests: managers can view all, but only decide requests for employees in their shift.
DO $$
DECLARE p record;
BEGIN
    FOR p IN SELECT policyname FROM pg_policies
             WHERE schemaname='public' AND tablename='leave_requests'
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.leave_requests', p.policyname);
    END LOOP;
END $$;

CREATE POLICY leave_requests_read_all_managers_or_own
ON public.leave_requests FOR SELECT TO authenticated
USING (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
    OR EXISTS (SELECT 1 FROM public.profiles p
               WHERE p.id=auth.uid()
                 AND p.employee_id::text = leave_requests.request_data ->> 'employeeId')
);

CREATE POLICY leave_requests_insert_own
ON public.leave_requests FOR INSERT TO authenticated
WITH CHECK (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid()
              AND p.employee_id::text = leave_requests.request_data ->> 'employeeId')
);

CREATE POLICY leave_requests_scoped_decision
ON public.leave_requests FOR UPDATE TO authenticated
USING (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
    AND public.can_manage_leave_request(request_data)
)
WITH CHECK (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
    AND public.can_manage_leave_request(request_data)
);

-- Break sessions: full manager visibility; own employee controls own session;
-- managers may end sessions only for employees in their permitted shift.
DO $$
DECLARE p record;
BEGIN
    FOR p IN SELECT policyname FROM pg_policies
             WHERE schemaname='public' AND tablename='employee_break_sessions'
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.employee_break_sessions', p.policyname);
    END LOOP;
END $$;

CREATE POLICY break_sessions_read_all_managers_or_own
ON public.employee_break_sessions FOR SELECT TO authenticated
USING (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
    OR EXISTS (SELECT 1 FROM public.profiles p
               WHERE p.id=auth.uid() AND p.employee_id=employee_break_sessions.employee_id)
);

CREATE POLICY break_sessions_insert_own
ON public.employee_break_sessions FOR INSERT TO authenticated
WITH CHECK (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.employee_id=employee_break_sessions.employee_id)
);

CREATE POLICY break_sessions_update_scoped_or_own
ON public.employee_break_sessions FOR UPDATE TO authenticated
USING (
    public.can_manage_employee(employee_id)
    OR EXISTS (SELECT 1 FROM public.profiles p
               WHERE p.id=auth.uid() AND p.employee_id=employee_break_sessions.employee_id)
)
WITH CHECK (
    public.can_manage_employee(employee_id)
    OR EXISTS (SELECT 1 FROM public.profiles p
               WHERE p.id=auth.uid() AND p.employee_id=employee_break_sessions.employee_id)
);

-- Snapshot archive: managers can read all snapshots, but can create/delete only
-- snapshots for their shift. ALL snapshots are reserved for Said (employee 19).
DO $$
DECLARE p record;
BEGIN
    FOR p IN SELECT policyname FROM pg_policies
             WHERE schemaname='public' AND tablename='schedule_snapshots'
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.schedule_snapshots', p.policyname);
    END LOOP;
END $$;

CREATE POLICY snapshots_read_all_managers
ON public.schedule_snapshots FOR SELECT TO authenticated
USING (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
);

CREATE POLICY snapshots_insert_scoped
ON public.schedule_snapshots FOR INSERT TO authenticated
WITH CHECK (
    created_by=auth.uid()
    AND (
        (snapshot_data ->> 'shiftCode' = 'ALL'
         AND EXISTS (SELECT 1 FROM public.profiles p
                     WHERE p.id=auth.uid() AND p.role='Supervisor' AND p.employee_id=19))
        OR public.can_manage_shift(snapshot_data ->> 'shiftCode')
    )
);

CREATE POLICY snapshots_delete_scoped
ON public.schedule_snapshots FOR DELETE TO authenticated
USING (
    (snapshot_data ->> 'shiftCode' = 'ALL'
     AND EXISTS (SELECT 1 FROM public.profiles p
                 WHERE p.id=auth.uid() AND p.role='Supervisor' AND p.employee_id=19))
    OR public.can_manage_shift(snapshot_data ->> 'shiftCode')
);

-- Legacy shared schedule row remains readable by managers.
-- Only Said may write it (for the one-time roster metadata and global WFM settings).
DO $$
DECLARE p record;
BEGIN
    FOR p IN SELECT policyname FROM pg_policies
             WHERE schemaname='public' AND tablename='schedule_state'
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.schedule_state', p.policyname);
    END LOOP;
END $$;

CREATE POLICY schedule_state_manager_read
ON public.schedule_state FOR SELECT TO authenticated
USING (
    EXISTS (SELECT 1 FROM public.profiles p
            WHERE p.id=auth.uid() AND p.role IN ('Supervisor','Team Leader'))
);

CREATE POLICY schedule_state_said_insert
ON public.schedule_state FOR INSERT TO authenticated
WITH CHECK (
    id=1 AND EXISTS (SELECT 1 FROM public.profiles p
                     WHERE p.id=auth.uid() AND p.role='Supervisor' AND p.employee_id=19)
);

CREATE POLICY schedule_state_said_update
ON public.schedule_state FOR UPDATE TO authenticated
USING (
    id=1 AND EXISTS (SELECT 1 FROM public.profiles p
                     WHERE p.id=auth.uid() AND p.role='Supervisor' AND p.employee_id=19)
)
WITH CHECK (
    id=1 AND EXISTS (SELECT 1 FROM public.profiles p
                     WHERE p.id=auth.uid() AND p.role='Supervisor' AND p.employee_id=19)
);
