-- CLIENT PRO v4.7 | تحكم الأدمن: كود لكل ثيم + قفل/فتح لكل حساب | شغّله مرة واحدة في SQL Editor
-- بيضيف عمود وجدول جديد و5 دوال للأدمن، وبيحدّث دالتين قديمتين بنفس الاسم (قفل + استخدام الكود).
-- الأكواد القديمة (من غير ثيم) تفضل شغالة كـ"كود يفتح الكل".

begin;

alter table public.unlock_codes add column if not exists theme_key text;

create table if not exists public.theme_grants (
  user_id uuid not null references auth.users(id) on delete cascade,
  theme_key text not null,
  code_id bigint,
  granted_at timestamptz not null default now(),
  primary key (user_id, theme_key)
);
alter table public.theme_grants enable row level security;
revoke all on public.theme_grants from anon, authenticated;

create or replace function public.clientpro_is_admin() returns boolean
language sql security definer set search_path = public stable as $$
  select auth.uid() is not null
     and exists (select 1 from public.user_settings u where u.user_id = auth.uid() and u.is_admin);
$$;

-- القفل القديم: بقى true كمان لو الحساب معاه أي ثيم مفتوح (عشان نسخة v4.6.1 تفضل شغالة)
create or replace function public.clientpro_lock_status() returns boolean
language sql security definer set search_path = public stable as $$
  select auth.uid() is not null and (
    coalesce((select value from public.app_config where key='lock_enabled'),'true') <> 'true'
    or exists (select 1 from public.user_settings u where u.user_id = auth.uid() and (u.is_admin or u.themes_unlocked))
    or exists (select 1 from public.unlock_codes c where c.redeemed_by = auth.uid() and not c.revoked and c.theme_key is null)
    or exists (select 1 from public.theme_grants g where g.user_id = auth.uid())
  );
$$;

-- الجديد: قايمة الثيمات المفتوحة للحساب الحالي ('all' = كلها)
create or replace function public.clientpro_unlocked_items() returns text[]
language plpgsql security definer set search_path = public stable as $$
begin
  if auth.uid() is null then return '{}'::text[]; end if;
  if coalesce((select value from public.app_config where key='lock_enabled'),'true') <> 'true'
     or exists (select 1 from public.user_settings u where u.user_id = auth.uid() and (u.is_admin or u.themes_unlocked))
     or exists (select 1 from public.unlock_codes c where c.redeemed_by = auth.uid() and not c.revoked and c.theme_key is null)
  then return array['all']; end if;
  return coalesce(array(select g.theme_key from public.theme_grants g where g.user_id = auth.uid() order by g.theme_key), '{}'::text[]);
end $$;

create or replace function public.clientpro_redeem_code(p_code text) returns boolean
language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_key text;
begin
  if auth.uid() is null then return false; end if;
  update public.unlock_codes set redeemed_by = auth.uid(), redeemed_at = now()
   where id = (select id from public.unlock_codes
               where code = trim(p_code) and not revoked and redeemed_by is null
                 and (user_id is null or user_id = auth.uid())
               limit 1 for update)
  returning id, theme_key into v_id, v_key;
  if v_id is null then return false; end if;
  if v_key is not null then
    insert into public.theme_grants(user_id, theme_key, code_id) values (auth.uid(), v_key, v_id)
    on conflict (user_id, theme_key) do update set code_id = excluded.code_id;
  end if;
  return true;
end $$;

create or replace function public.clientpro_admin_list_codes()
returns table(id bigint, code text, label text, theme_key text, redeemed_email text, redeemed_at timestamptz, revoked boolean, created_at timestamptz)
language plpgsql security definer set search_path = public as $$
begin
  if not public.clientpro_is_admin() then raise exception 'not admin'; end if;
  return query
    select c.id, c.code, c.label, c.theme_key,
           (select a.email::text from auth.users a where a.id = c.redeemed_by),
           c.redeemed_at, c.revoked, c.created_at
      from public.unlock_codes c
     order by c.created_at desc;
end $$;

create or replace function public.clientpro_admin_create_code(p_label text, p_item text) returns text
language plpgsql security definer set search_path = public as $$
declare v_code text; v_label text := nullif(trim(coalesce(p_label,'')),'');
begin
  if not public.clientpro_is_admin() then raise exception 'not admin'; end if;
  if v_label is null then raise exception 'label required'; end if;
  if p_item is null or not (p_item = any (array['atlas','studio','barq','pulse','royal','nile','sahara','layl'])) then
    raise exception 'bad item'; end if;
  v_code := substr(replace(gen_random_uuid()::text,'-',''),1,10);
  insert into public.unlock_codes(code,label,theme_key) values (v_code, v_label, p_item);
  return v_code;
end $$;

create or replace function public.clientpro_admin_revoke_code(p_id bigint) returns boolean
language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  if not public.clientpro_is_admin() then raise exception 'not admin'; end if;
  update public.unlock_codes set revoked = true where id = p_id;
  get diagnostics v_n = row_count;
  delete from public.theme_grants where code_id = p_id;
  return v_n > 0;
end $$;

create or replace function public.clientpro_admin_list_users()
returns table(user_id uuid, email text, is_admin boolean, items text[])
language plpgsql security definer set search_path = public as $$
begin
  if not public.clientpro_is_admin() then raise exception 'not admin'; end if;
  return query
    select a.id, a.email::text, coalesce(s.is_admin,false),
           case when coalesce(s.themes_unlocked,false)
                  or exists (select 1 from public.unlock_codes c where c.redeemed_by = a.id and not c.revoked and c.theme_key is null)
                then array['all']
                else coalesce(array(select g.theme_key from public.theme_grants g where g.user_id = a.id order by g.theme_key), '{}'::text[]) end
      from auth.users a
      left join public.user_settings s on s.user_id = a.id
     order by coalesce(s.is_admin,false) desc, a.created_at;
end $$;

-- p_item = اسم ثيم أو '*' لكل الثيمات. p_on = true فتح، false قفل
create or replace function public.clientpro_admin_set_item(p_user uuid, p_item text, p_on boolean) returns boolean
language plpgsql security definer set search_path = public as $$
declare v_all text[] := array['atlas','studio','barq','pulse','royal','nile','sahara','layl']; v_t text[];
begin
  if not public.clientpro_is_admin() then raise exception 'not admin'; end if;
  if p_item <> '*' and not (p_item = any (v_all)) then raise exception 'bad item'; end if;
  v_t := case when p_item = '*' then v_all else array[p_item] end;
  -- لو الحساب مفتوح "كله" بالطريقة القديمة، نحوله لثيمات منفصلة الأول
  if exists (select 1 from public.unlock_codes c where c.redeemed_by = p_user and not c.revoked and c.theme_key is null)
     or exists (select 1 from public.user_settings s where s.user_id = p_user and s.themes_unlocked and not s.is_admin) then
    update public.unlock_codes set revoked = true where redeemed_by = p_user and not revoked and theme_key is null;
    update public.user_settings set themes_unlocked = false where user_id = p_user and not is_admin;
    insert into public.theme_grants(user_id, theme_key) select p_user, unnest(v_all) on conflict do nothing;
  end if;
  if p_on then
    insert into public.theme_grants(user_id, theme_key) select p_user, unnest(v_t) on conflict do nothing;
  else
    delete from public.theme_grants where user_id = p_user and theme_key = any (v_t);
  end if;
  return true;
end $$;

revoke all on function public.clientpro_is_admin() from public, anon;
revoke all on function public.clientpro_unlocked_items() from public, anon;
revoke all on function public.clientpro_admin_list_codes() from public, anon;
revoke all on function public.clientpro_admin_create_code(text,text) from public, anon;
revoke all on function public.clientpro_admin_revoke_code(bigint) from public, anon;
revoke all on function public.clientpro_admin_list_users() from public, anon;
revoke all on function public.clientpro_admin_set_item(uuid,text,boolean) from public, anon;
grant execute on function public.clientpro_is_admin() to authenticated;
grant execute on function public.clientpro_unlocked_items() to authenticated;
grant execute on function public.clientpro_admin_list_codes() to authenticated;
grant execute on function public.clientpro_admin_create_code(text,text) to authenticated;
grant execute on function public.clientpro_admin_revoke_code(bigint) to authenticated;
grant execute on function public.clientpro_admin_list_users() to authenticated;
grant execute on function public.clientpro_admin_set_item(uuid,text,boolean) to authenticated;

commit;
