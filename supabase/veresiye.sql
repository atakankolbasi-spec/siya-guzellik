-- SİYA — Veresiye (borç / ödeme) tablosu + yedeklemeye ekleme
-- Supabase paneli → SQL Editor → New query → tamamını yapıştırıp RUN.
-- Güvenle tekrar çalıştırılabilir. kurulum.sql, yedekleme.sql ve giderler.sql daha önce çalıştırılmış olmalı.

create table if not exists public.veresiyeler (
  id text primary key,
  musteri_id text,
  tarih date,
  veri jsonb not null default '{}',
  olusturma timestamptz not null default now(),
  guncelleme timestamptz not null default now()
);
create index if not exists veresiyeler_musteri_idx on public.veresiyeler (musteri_id);

drop trigger if exists dokun on public.veresiyeler;
create trigger dokun before update on public.veresiyeler for each row execute function public.dokun();

-- Veresiye kayıtlarını tüm aktif kullanıcılar okur, ekler, düzenler; silme yetkisi "silebilir" kuralına bağlıdır
alter table public.veresiyeler enable row level security;
drop policy if exists veresiyeler_oku on public.veresiyeler;
drop policy if exists veresiyeler_ekle on public.veresiyeler;
drop policy if exists veresiyeler_guncelle on public.veresiyeler;
drop policy if exists veresiyeler_sil on public.veresiyeler;
create policy veresiyeler_oku on public.veresiyeler for select to authenticated using (public.aktif_kullanici());
create policy veresiyeler_ekle on public.veresiyeler for insert to authenticated with check (public.aktif_kullanici());
create policy veresiyeler_guncelle on public.veresiyeler for update to authenticated using (public.aktif_kullanici()) with check (public.aktif_kullanici());
create policy veresiyeler_sil on public.veresiyeler for delete to authenticated using (public.silebilir());

revoke all on public.veresiyeler from anon;
grant select, insert, update, delete on public.veresiyeler to authenticated;
grant all on public.veresiyeler to service_role;

-- Anlık güncelleme
do $$
begin
  begin
    alter publication supabase_realtime add table public.veresiyeler;
  exception when duplicate_object then null;
  end;
end $$;

-- Gece yedeği artık veresiyeleri de içerir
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
    'veresiyeler', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from public.veresiyeler t), '[]'::jsonb),
    'ayarlar',    coalesce((select jsonb_agg(to_jsonb(t)) from public.ayarlar t), '[]'::jsonb)
  );
  o := jsonb_build_object(
    'musteri', jsonb_array_length(v->'musteriler'),
    'ziyaret', jsonb_array_length(v->'ziyaretler'),
    'randevu', jsonb_array_length(v->'randevular'),
    'urun', jsonb_array_length(v->'urunler'),
    'satis', jsonb_array_length(v->'urun_satis'),
    'gider', jsonb_array_length(v->'giderler'),
    'veresiye', jsonb_array_length(v->'veresiyeler')
  );

  insert into public.yedekler (tur, ozet, veri) values (tur, o, v) returning id into yeni;
  delete from public.yedekler where yedekler.tur = 'otomatik' and olusturma < now() - interval '45 days';
  return yeni;
end $$;

revoke all on function public.yedek_al(text) from public, anon;
grant execute on function public.yedek_al(text) to authenticated, service_role;

-- Kontrol: veresiyeler tablosunda RLS açık olmalı
select c.relname as tablo, c.relrowsecurity as rls_acik
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relname = 'veresiyeler';
