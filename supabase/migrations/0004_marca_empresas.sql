-- VENTRO · Migración: marca por empresa (nombre, logo PNG sin fondo y marca de agua).
-- Antes de ejecutar: copia de seguridad del proyecto en Supabase.

-- 1) Columnas nuevas en empresas
alter table empresas add column if not exists logo_path text;
alter table empresas add column if not exists es_principal boolean not null default false;
alter table empresas add column if not exists marca_agua text not null default 'RESPALDADO POR VENTRO by ESTUDIO VENTERO';

-- 2) VENTERO ESTUDIO (empresa de prueba y principal): sin marca de agua
update empresas set es_principal = true where id = '62d5ceba-08e4-4add-8074-b7ec6792eb84';

-- Los administradores de empresas cliente no pueden modificar la identidad ni la marca global.
create or replace function public.aurea_proteger_empresa_marca()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role'
     and current_user not in ('postgres', 'supabase_admin')
     and (new.id is distinct from old.id
       or new.es_principal is distinct from old.es_principal
       or new.marca_agua is distinct from old.marca_agua) then
    raise exception 'La identidad y la marca de agua solo se pueden cambiar desde el servidor.';
  end if;
  return new;
end;
$$;

drop trigger if exists empresas_proteger_marca on public.empresas;
create trigger empresas_proteger_marca
before update on public.empresas
for each row execute function public.aurea_proteger_empresa_marca();

-- 3) Solo el administrador de la empresa puede cambiar su nombre y logo.
drop policy if exists emp_admin_upd on empresas;
create policy emp_admin_upd on empresas for update to authenticated
  using (id = (select aurea_empresa_actual()) and aurea_puede('{admin}'::text[]))
  with check (id = (select aurea_empresa_actual()) and aurea_puede('{admin}'::text[]));

-- 4) Bucket privado para logos (solo PNG, máximo 2 MB)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('logos', 'logos', false, 2097152, array['image/png'])
on conflict (id) do update set public = false, file_size_limit = 2097152, allowed_mime_types = array['image/png'];

-- 5) Cada empresa solo accede a su carpeta <empresa_id>/...; escribir solo admin
drop policy if exists logos_sel on storage.objects;
drop policy if exists logos_ins on storage.objects;
drop policy if exists logos_upd on storage.objects;
drop policy if exists logos_del on storage.objects;
create policy logos_sel on storage.objects for select to authenticated
  using (bucket_id = 'logos' and (storage.foldername(name))[1] = (select aurea_empresa_actual())::text);
create policy logos_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'logos' and (storage.foldername(name))[1] = (select aurea_empresa_actual())::text and aurea_puede('{admin}'::text[]));
create policy logos_upd on storage.objects for update to authenticated
  using (bucket_id = 'logos' and (storage.foldername(name))[1] = (select aurea_empresa_actual())::text and aurea_puede('{admin}'::text[]))
  with check (bucket_id = 'logos' and (storage.foldername(name))[1] = (select aurea_empresa_actual())::text and aurea_puede('{admin}'::text[]));
create policy logos_del on storage.objects for delete to authenticated
  using (bucket_id = 'logos' and (storage.foldername(name))[1] = (select aurea_empresa_actual())::text and aurea_puede('{admin}'::text[]));

-- Verificación (solo lectura)
select id, nombre, es_principal, marca_agua, logo_path from empresas order by nombre;
select id, public, file_size_limit, allowed_mime_types from storage.buckets where id = 'logos';
