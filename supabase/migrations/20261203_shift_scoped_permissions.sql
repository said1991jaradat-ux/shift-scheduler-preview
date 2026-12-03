-- Shift-scoped schedule storage (additive preparation)
-- Safe to run before the application update: does not drop or alter existing policies.
-- Run in Supabase SQL Editor for project uvijhjprsfllubpyizst.

CREATE TABLE IF NOT EXISTS public.shift_schedule_state (
    shift_code text PRIMARY KEY CHECK (shift_code IN ('A', 'B', 'C')),
    daily_supervisors jsonb NOT NULL DEFAULT '{}'::jsonb,
    hourly_required_targets jsonb NOT NULL DEFAULT '{}'::jsonb,
    updated_by uuid REFERENCES auth.users(id),
    updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.shift_schedule_state ENABLE ROW LEVEL SECURITY;

-- Determine the shifts a signed-in manager may edit.
-- Said (employee 19) is the global supervisor; Adel (3) owns A; Sameh/Hindi (34) owns C.
-- Team Leaders may edit only the shift recorded on their own employee row.
CREATE OR REPLACE FUNCTION public.can_manage_shift(p_shift text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT COALESCE((
        SELECT CASE
            WHEN p.role = 'Supervisor' AND p.employee_id = 19 THEN true
            WHEN p.role = 'Supervisor' AND p.employee_id = 3 THEN p_shift = 'A'
            WHEN p.role = 'Supervisor' AND p.employee_id = 34 THEN p_shift = 'C'
            WHEN p.role = 'Team Leader' THEN e.employee_data ->> 'shift' = p_shift
            ELSE false
        END
        FROM public.profiles p
        LEFT JOIN public.employees e ON e.id = p.employee_id
        WHERE p.id = auth.uid()
        LIMIT 1
    ), false);
$$;

CREATE OR REPLACE FUNCTION public.can_manage_employee(p_employee_id bigint)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT COALESCE((
        SELECT public.can_manage_shift(e.employee_data ->> 'shift')
        FROM public.employees e
        WHERE e.id = p_employee_id
    ), false);
$$;

-- Backfill the three 8-hour slices from the current 24-hour shared row.
-- Existing schedule_state remains untouched as a rollback/reference copy.
INSERT INTO public.shift_schedule_state
    (shift_code, daily_supervisors, hourly_required_targets, updated_at)
SELECT
    shifts.shift_code,
    COALESCE((
        SELECT jsonb_object_agg(day_key, slice_values)
        FROM (
            SELECT d.day_key,
                   COALESCE((
                       SELECT jsonb_agg(v.value ORDER BY v.ordinality)
                       FROM jsonb_array_elements(
                           COALESCE(ss.daily_supervisors -> d.day_key, '[]'::jsonb)
                       ) WITH ORDINALITY AS v(value, ordinality)
                       WHERE v.ordinality > shifts.shift_index * 8
                         AND v.ordinality <= (shifts.shift_index + 1) * 8
                   ), '[]'::jsonb) AS slice_values
            FROM generate_series(0, 6) AS d(day_num)
            CROSS JOIN LATERAL (SELECT d.day_num::text AS day_key) d2
            CROSS JOIN LATERAL (SELECT d2.day_key) d3
        ) days(day_key, slice_values)
    ), '{}'::jsonb),
    COALESCE((
        SELECT jsonb_object_agg(day_key, slice_values)
        FROM (
            SELECT d.day_key,
                   COALESCE((
                       SELECT jsonb_agg(v.value ORDER BY v.ordinality)
                       FROM jsonb_array_elements(
                           COALESCE(ss.hourly_required_targets -> d.day_key, '[]'::jsonb)
                       ) WITH ORDINALITY AS v(value, ordinality)
                       WHERE v.ordinality > shifts.shift_index * 8
                         AND v.ordinality <= (shifts.shift_index + 1) * 8
                   ), '[]'::jsonb) AS slice_values
            FROM generate_series(0, 6) AS d(day_num)
            CROSS JOIN LATERAL (SELECT d.day_num::text AS day_key) d2
            CROSS JOIN LATERAL (SELECT d2.day_key) d3
        ) days(day_key, slice_values)
    ), '{}'::jsonb),
    now()
FROM public.schedule_state ss
CROSS JOIN (
    VALUES ('A', 0), ('B', 1), ('C', 2)
) AS shifts(shift_code, shift_index)
WHERE ss.id = 1
ON CONFLICT (shift_code) DO NOTHING;

-- Everyone with a manager role may view the three shift-specific schedule fragments.
DROP POLICY IF EXISTS shift_schedule_state_manager_read ON public.shift_schedule_state;
CREATE POLICY shift_schedule_state_manager_read
ON public.shift_schedule_state
FOR SELECT
TO authenticated
USING (
    EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = auth.uid()
          AND p.role IN ('Supervisor', 'Team Leader')
    )
);

-- Writes are limited to the authorized shift. Said can write all three.
DROP POLICY IF EXISTS shift_schedule_state_scoped_insert ON public.shift_schedule_state;
CREATE POLICY shift_schedule_state_scoped_insert
ON public.shift_schedule_state
FOR INSERT
TO authenticated
WITH CHECK (public.can_manage_shift(shift_code));

DROP POLICY IF EXISTS shift_schedule_state_scoped_update ON public.shift_schedule_state;
CREATE POLICY shift_schedule_state_scoped_update
ON public.shift_schedule_state
FOR UPDATE
TO authenticated
USING (public.can_manage_shift(shift_code))
WITH CHECK (public.can_manage_shift(shift_code));

GRANT SELECT, INSERT, UPDATE ON public.shift_schedule_state TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_manage_shift(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_manage_employee(bigint) TO authenticated;
