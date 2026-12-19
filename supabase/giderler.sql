-- SİYA — Giderler tablosu (yalnızca yönetici) + yedeklemeye ekleme
-- Supabase paneli → SQL Editor → New query → tamamını yapıştırıp RUN.
-- Güvenle tekrar çalıştırılabilir. kurulum.sql ve yedekleme.sql daha önce çalıştırılmış olmalı.

create table if not exists public.giderler (
  id text primary key,
  tarih date,
  veri jsonb not null default '{}',
  olusturma timestamptz not null default now(),
  guncelleme timestamptz not null default now()
);
create index if not exists giderler_tarih_idx on public.giderler (tarih);

drop trigger if exists dokun on public.giderler;
create trigger dokun before update on public.giderler for each row execute function public.dokun();

-- Giderleri yalnızca yönetici okur, ekler, düzenler ve siler
alter table public.giderler enable row level security;
drop policy if exists giderler_oku on public.giderler;
drop policy if exists giderler_ekle on public.giderler;
drop policy if exists giderler_guncelle on public.giderler;
drop policy if exists giderler_sil on public.giderler;
create policy giderler_oku on public.giderler for select to authenticated using (public.yonetici());
create policy giderler_ekle on public.giderler for insert to authenticated with check (public.yonetici());
create policy giderler_guncelle on public.giderler for update to authenticated using (public.yonetici()) with check (public.yonetici());
create policy giderler_sil on public.giderler for delete to authenticated using (public.yonetici());

revoke all on public.giderler from anon;
grant select, insert, update, delete on public.giderler to authenticated;
grant all on public.giderler to service_role;

-- Anlık güncelleme
do $$
begin
  begin
    alter publication supabase_realtime add table public.giderler;
  exception when duplicate_object then null;
  end;
end $$;

-- Gece yedeği artık giderleri de içerir
create or replace function public.yedek_al(tur text default 'otomatik') returns bigint
language plpgsql security definer set search_path = public as $$
declare yeni bigint; v jsonb; o jsonb;
begin
  if auth.uid() is not null and not public.yonetici() then
    raise exception 'Bu işlem yöneticiye aittir.' using errcode = '42501';
  end if;
  if tur not in ('otomatik', 'elle') then tur := 'elle'; end if;

  v := jsonb_build_object(
    'musteriler', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.musteriler t), '[]'::jsonb),
    'ziyaretler', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.ziyaretler t), '[]'::jsonb),
    'randevular', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.randevular t), '[]'::jsonb),
    'hizmetler',  coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.hizmetler t), '[]'::jsonb),
    'urunler',    coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.urunler t), '[]'::jsonb),
    'urun_satis', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.urun_satis t), '[]'::jsonb),
    'giderler',   coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.giderler t), '[]'::jsonb),
    'ayarlar',    coalesce((select jsonb_agg(to_jsonb(t)) from public.ayarlar t), '[]'::jsonb)
  );
  o := jsonb_build_object(
    'musteri', jsonb_array_length(v->'musteriler'),
    'ziyaret', jsonb_array_length(v->'ziyaretler'),
    'randevu', jsonb_array_length(v->'randevular'),
    'urun', jsonb_array_length(v->'urunler'),
    'satis', jsonb_array_length(v->'urun_satis'),
    'gider', jsonb_array_length(v->'giderler')
  );

  insert into public.yedekler (tur, ozet, veri) values (tur, o, v) returning id into yeni;
  delete from public.yedekler where yedekler.tur = 'otomatik' and olusturma < now() - interval '45 days';
  return yeni;
end $$;

revoke all on function public.yedek_al(text) from public, anon;
grant execute on function public.yedek_al(text) to authenticated, service_role;

-- Kontrol: giderler tablosunda RLS açık olmalı
select c.relname as tablo, c.relrowsecurity as rls_acik
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relname = 'giderler';
