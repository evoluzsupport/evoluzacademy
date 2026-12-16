-- Audit logs: who did what, and when. Run once on the Evoluz Academy project (SQL editor). Safe to run again.
-- Entries are written by database triggers, so every change is recorded whichever screen (or SQL) made it.
create table if not exists public.audit_logs (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  user_id text,              -- not a foreign key: history must survive when a person is removed
  user_name text not null,
  user_role text not null,
  action text not null,
  details text not null default ''
);
create index if not exists audit_logs_at_idx on public.audit_logs (at desc);

alter table public.audit_logs enable row level security;

-- admins can read; nobody can add, edit or delete entries from the app
drop policy if exists audit_logs_read on public.audit_logs;
create policy audit_logs_read on public.audit_logs for select using ((select public.is_admin()));

-- records one entry for the signed-in person (or "System" for SQL editor and server changes)
create or replace function public.write_audit(p_action text, p_details text)
returns void language plpgsql security definer set search_path = public as $$
declare who record;
begin
  select id, name, role::text as role into who from public.profiles where auth_user_id = auth.uid() limit 1;
  insert into public.audit_logs (user_id, user_name, user_role, action, details)
  values (who.id, coalesce(who.name, auth.jwt() ->> 'email', 'System'), coalesce(who.role, case when auth.uid() is null then 'system' else 'new user' end), p_action, left(coalesce(p_details, ''), 500));
end $$;
revoke all on function public.write_audit(text, text) from public, anon, authenticated;

-- the only thing the app may log itself: signing in and out
create or replace function public.log_activity(p_action text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and p_action in ('Signed in', 'Signed out') then
    perform public.write_audit(p_action, '');
  end if;
end $$;
revoke all on function public.log_activity(text) from public, anon;
grant execute on function public.log_activity(text) to authenticated;

-- a readable name for a changed row
create or replace function public.audit_label(r jsonb)
returns text language sql stable security definer set search_path = public as $$
  select concat_ws(' · ',
    coalesce(r ->> 'name', r ->> 'title', r ->> 'subject', r ->> 'topic', r ->> 'course_name', left(r ->> 'text', 60)),
    (select name from public.profiles where id = coalesce(r ->> 'trainee_id', r ->> 'raised_by', r ->> 'profile_id')),
    (select name from public.courses where id = r ->> 'course_id'),
    (select title from public.assessments where id = r ->> 'assessment_id'));
$$;
revoke all on function public.audit_label(jsonb) from public, anon, authenticated;

-- one entry per statement, so a bulk import or a logged session does not flood the list
create or replace function public.audit_change()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  -- columns that change on their own (autosaved answers, sign-in linking) are not activity
  skip text[] := array['answers', 'updated_at', 'auth_user_id', 'created_at'];
  noun text := tg_argv[0];
  changed_rows jsonb[];
  old_row jsonb;
  n int;
  info text;
  changed text;
begin
  begin
    if tg_op = 'INSERT' then
      select array_agg(to_jsonb(x)) into changed_rows from new_rows x;
    elsif tg_op = 'DELETE' then
      select array_agg(to_jsonb(x)) into changed_rows from old_rows x;
    else
      select array_agg(d.j) into changed_rows from (
        select to_jsonb(x) as j from new_rows x
        where not exists (select 1 from old_rows o where to_jsonb(o) - skip = to_jsonb(x) - skip)
      ) d;
    end if;
    n := coalesce(cardinality(changed_rows), 0);
    if n = 0 then return null; end if;

    select string_agg(l, ', ') into info from (
      select distinct public.audit_label(u.r) as l from unnest(changed_rows[1:5]) as u(r)
    ) s where l <> '';
    if n > 5 then info := concat(info, ' and more'); end if;

    -- for a single edit, say what changed
    if tg_op = 'UPDATE' and n = 1 then
      select to_jsonb(o) into old_row from old_rows o
      where coalesce(to_jsonb(o) ->> 'id', '') = coalesce(changed_rows[1] ->> 'id', '') limit 1;
      if old_row is not null then
        select string_agg(
          case when e.key in ('name', 'email', 'role', 'status', 'job_role', 'priority', 'due')
            then format('%s: %s → %s', replace(e.key, '_', ' '), coalesce(old_row ->> e.key, '—'), coalesce(e.value #>> '{}', '—'))
            else replace(e.key, '_', ' ') || ' changed'
          end, '; ') into changed
        from jsonb_each(changed_rows[1] - skip) e
        where e.value is distinct from old_row -> e.key;
        info := concat_ws(' — ', nullif(info, ''), changed);
      end if;
    end if;

    perform public.write_audit(
      case tg_op when 'INSERT' then 'Added ' when 'UPDATE' then 'Updated ' else 'Deleted ' end
        || case when n = 1 then noun else n || ' × ' || noun end,
      info);
  exception when others then
    -- logging must never block the change itself
    raise warning 'audit log failed on %: %', tg_table_name, sqlerrm;
  end;
  return null;
end $$;

do $$
declare
  t record;
begin
  for t in select * from (values
    ('profiles', 'user'), ('courses', 'course'), ('topics', 'topic'), ('assignments', 'course assignment'),
    ('sessions', 'training session'), ('progress', 'progress record'), ('assessments', 'assessment'),
    ('assessment_questions', 'assessment question'), ('assessment_assignments', 'assigned assessment'),
    ('tickets', 'ticket'), ('calendar_connections', 'calendar connection')
  ) as v(tbl, noun)
  loop
    continue when to_regclass('public.' || t.tbl) is null;
    execute format('drop trigger if exists audit_ins on public.%I', t.tbl);
    execute format('drop trigger if exists audit_upd on public.%I', t.tbl);
    execute format('drop trigger if exists audit_del on public.%I', t.tbl);
    execute format('create trigger audit_ins after insert on public.%I referencing new table as new_rows for each statement execute function public.audit_change(%L)', t.tbl, t.noun);
    execute format('create trigger audit_upd after update on public.%I referencing old table as old_rows new table as new_rows for each statement execute function public.audit_change(%L)', t.tbl, t.noun);
    execute format('create trigger audit_del after delete on public.%I referencing old table as old_rows for each statement execute function public.audit_change(%L)', t.tbl, t.noun);
  end loop;
end $$;
