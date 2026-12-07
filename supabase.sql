-- VideoTk: pega esto en Supabase → SQL Editor → New query → Run.
-- Crea la tabla de videos y hace que cada usuario solo pueda ver y tocar los suyos.

create table if not exists public.videos (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  url         text not null check (url ~* '^https?://'),
  title       text not null default '',
  source      text not null default '',
  thumbnail   text not null default '',
  description text not null default '',
  category    text not null default '' check (char_length(category) <= 40),
  created_at  timestamptz not null default now(),
  unique (user_id, url)
);

-- Para proyectos creados antes de que existieran las categorías.
alter table public.videos
  add column if not exists category text not null default ''
  check (char_length(category) <= 40);

create index if not exists videos_user_created_idx on public.videos (user_id, created_at desc);

alter table public.videos enable row level security;

drop policy if exists "videos: ver los propios" on public.videos;
drop policy if exists "videos: crear los propios" on public.videos;
drop policy if exists "videos: editar los propios" on public.videos;
drop policy if exists "videos: borrar los propios" on public.videos;

create policy "videos: ver los propios" on public.videos
  for select to authenticated using ((select auth.uid()) = user_id);

create policy "videos: crear los propios" on public.videos
  for insert to authenticated with check ((select auth.uid()) = user_id);

create policy "videos: editar los propios" on public.videos
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

create policy "videos: borrar los propios" on public.videos
  for delete to authenticated using ((select auth.uid()) = user_id);

-- Solo usuarios con sesión iniciada; los visitantes anónimos no tienen acceso.
revoke all on public.videos from anon;
grant select, insert, update, delete on public.videos to authenticated;

-- ---------- Categorías ----------
-- Cada usuario crea las suyas; un video puede tener una (o ninguna).

create table if not exists public.categories (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 40),
  created_at timestamptz not null default now(),
  unique (id, user_id)
);

-- Sin nombres repetidos por usuario ("Zelda" y "zelda" cuentan como el mismo).
create unique index if not exists categories_user_name_idx on public.categories (user_id, lower(name));

alter table public.categories enable row level security;

drop policy if exists "categorias: ver las propias" on public.categories;
drop policy if exists "categorias: crear las propias" on public.categories;
drop policy if exists "categorias: editar las propias" on public.categories;
drop policy if exists "categorias: borrar las propias" on public.categories;

create policy "categorias: ver las propias" on public.categories
  for select to authenticated using ((select auth.uid()) = user_id);
create policy "categorias: crear las propias" on public.categories
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "categorias: editar las propias" on public.categories
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "categorias: borrar las propias" on public.categories
  for delete to authenticated using ((select auth.uid()) = user_id);

revoke all on public.categories from anon;
grant select, insert, update, delete on public.categories to authenticated;

-- El video solo puede apuntar a una categoría de su mismo usuario.
-- Una categoría que tiene videos no se puede borrar: primero hay que cambiarlos de categoría.
-- ("no action" en vez de "restrict" para que al borrar la cuenta se borren videos y categorías sin error.)
alter table public.videos add column if not exists category_id uuid;
alter table public.videos drop constraint if exists videos_category_fk;
alter table public.videos add constraint videos_category_fk
  foreign key (category_id, user_id) references public.categories (id, user_id) on delete no action;
create index if not exists videos_category_idx on public.videos (category_id);

-- ---------- Orden manual ----------
-- Menor "position" = más arriba. Los videos nuevos reciben la menor (quedan arriba);
-- al arrastrar una tarjeta solo se cambia la suya (queda entre sus vecinas).
alter table public.videos add column if not exists position double precision;
update public.videos set position = -extract(epoch from created_at) where position is null;
alter table public.videos alter column position set default (-extract(epoch from now()));
alter table public.videos alter column position set not null;
create index if not exists videos_user_position_idx on public.videos (user_id, position);

-- ---------- Título propio ----------
-- El usuario puede ponerle su propio título; vacío = se muestra el que trae el video.
-- Al crear la columna, los videos que ya tenían descripción la copian como título (una sola vez).
do $$
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'videos' and column_name = 'custom_title') then
    alter table public.videos add column custom_title text not null default ''
      check (char_length(custom_title) <= 300);
    update public.videos
      set custom_title = left(btrim(regexp_replace(description, '\s+', ' ', 'g')), 300)
      where description <> '';
  end if;
end $$;

-- ---------- Visto ----------
-- Fecha en que el usuario marcó el video como visto (vacío = por ver).
alter table public.videos add column if not exists watched_at timestamptz;

-- Pasa a la tabla nueva las categorías escritas como texto en versiones anteriores.
insert into public.categories (user_id, name)
  select distinct on (user_id, lower(category)) user_id, category
  from public.videos where category <> ''
  on conflict do nothing;
update public.videos v set category_id = c.id
  from public.categories c
  where v.category <> '' and v.category_id is null
    and c.user_id = v.user_id and lower(c.name) = lower(v.category);

-- ---------- Fotos de perfil ----------
-- Carpeta pública "avatars" (máx. 1 MB, solo imágenes). Cada usuario solo puede
-- subir, cambiar o borrar archivos dentro de su carpeta (la que se llama como su id).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 1048576, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = excluded.public, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "avatars: ver la propia" on storage.objects;
drop policy if exists "avatars: subir la propia" on storage.objects;
drop policy if exists "avatars: cambiar la propia" on storage.objects;
drop policy if exists "avatars: borrar la propia" on storage.objects;

create policy "avatars: ver la propia" on storage.objects for select to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "avatars: subir la propia" on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "avatars: cambiar la propia" on storage.objects for update to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "avatars: borrar la propia" on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid())::text);

-- ---------- Favoritos y links rotos ----------
alter table public.videos add column if not exists favorite boolean not null default false;
-- Cuándo se detectó que el link ya no funciona (vacío = funciona o no se ha revisado).
alter table public.videos add column if not exists broken_at timestamptz;

-- ---------- Miniaturas guardadas ----------
-- Las miniaturas de Instagram y Facebook caducan a los pocos días: la app las copia aquí
-- (o sube la imagen que elija el usuario). Carpeta pública, una por usuario.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('thumbs', 'thumbs', true, 524288, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = excluded.public, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "thumbs: ver las propias" on storage.objects;
drop policy if exists "thumbs: subir las propias" on storage.objects;
drop policy if exists "thumbs: cambiar las propias" on storage.objects;
drop policy if exists "thumbs: borrar las propias" on storage.objects;

create policy "thumbs: ver las propias" on storage.objects for select to authenticated
  using (bucket_id = 'thumbs' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "thumbs: subir las propias" on storage.objects for insert to authenticated
  with check (bucket_id = 'thumbs' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "thumbs: cambiar las propias" on storage.objects for update to authenticated
  using (bucket_id = 'thumbs' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'thumbs' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "thumbs: borrar las propias" on storage.objects for delete to authenticated
  using (bucket_id = 'thumbs' and (storage.foldername(name))[1] = (select auth.uid())::text);

-- ---------- Respaldos automáticos ----------
-- Copia semanal de los videos en una carpeta privada del usuario (se guardan las últimas).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('backups', 'backups', false, 5242880, array['application/json'])
on conflict (id) do update set public = excluded.public, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "backups: ver los propios" on storage.objects;
drop policy if exists "backups: subir los propios" on storage.objects;
drop policy if exists "backups: cambiar los propios" on storage.objects;
drop policy if exists "backups: borrar los propios" on storage.objects;

create policy "backups: ver los propios" on storage.objects for select to authenticated
  using (bucket_id = 'backups' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "backups: subir los propios" on storage.objects for insert to authenticated
  with check (bucket_id = 'backups' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "backups: cambiar los propios" on storage.objects for update to authenticated
  using (bucket_id = 'backups' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'backups' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "backups: borrar los propios" on storage.objects for delete to authenticated
  using (bucket_id = 'backups' and (storage.foldername(name))[1] = (select auth.uid())::text);

-- ---------- Listas compartidas ----------
-- Un link de solo lectura para una categoría. Quien lo abre ve los videos (link, título y miniatura),
-- nunca las descripciones ni el resto de la cuenta.
create table if not exists public.shared_lists (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  category_id uuid not null,
  created_at  timestamptz not null default now(),
  unique (user_id, category_id),
  foreign key (category_id, user_id) references public.categories (id, user_id) on delete cascade
);

alter table public.shared_lists enable row level security;

drop policy if exists "listas: ver las propias" on public.shared_lists;
drop policy if exists "listas: crear las propias" on public.shared_lists;
drop policy if exists "listas: borrar las propias" on public.shared_lists;

create policy "listas: ver las propias" on public.shared_lists
  for select to authenticated using ((select auth.uid()) = user_id);
create policy "listas: crear las propias" on public.shared_lists
  for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "listas: borrar las propias" on public.shared_lists
  for delete to authenticated using ((select auth.uid()) = user_id);

revoke all on public.shared_lists from anon;
grant select, insert, delete on public.shared_lists to authenticated;

-- Lo único que puede leer un visitante sin cuenta: la lista cuyo id conoce.
create or replace function public.shared_list(list_id uuid)
returns json
language sql
stable
security definer
set search_path = public
as $$
  select json_build_object(
    'name', c.name,
    'videos', coalesce((
      select json_agg(json_build_object(
        'id', v.id, 'url', v.url, 'title', v.title, 'custom_title', v.custom_title,
        'source', v.source, 'thumbnail', v.thumbnail, 'created_at', v.created_at
      ) order by v.position, v.created_at desc)
      from public.videos v
      where v.user_id = s.user_id and v.category_id = s.category_id
    ), '[]'::json)
  )
  from public.shared_lists s
  join public.categories c on c.id = s.category_id and c.user_id = s.user_id
  where s.id = list_id;
$$;

revoke all on function public.shared_list(uuid) from public;
grant execute on function public.shared_list(uuid) to anon, authenticated;
