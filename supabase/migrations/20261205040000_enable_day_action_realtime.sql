-- Enable live change events for the public date-specific schedule projection.
do $$
begin
    if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
       and not exists (
           select 1 from pg_publication_tables
            where pubname = 'supabase_realtime'
              and schemaname = 'public'
              and tablename = 'employee_day_schedule_actions'
       ) then
        alter publication supabase_realtime
            add table public.employee_day_schedule_actions;
    end if;
end;
$$;
