-- VENTRO · Migración: el logo de la empresa principal es la marca de todo el ERP
-- (pie de página y marca de agua). Todas las empresas pueden LEERLO; solo la principal lo cambia.
-- Antes de ejecutar: copia de seguridad del proyecto en Supabase.

-- 1) Cualquier usuario autenticado puede leer los logos de la empresa principal
drop policy if exists logos_principal_sel on storage.objects;
create policy logos_principal_sel on storage.objects for select to authenticated
  using (bucket_id = 'logos' and exists (
    select 1 from empresas e
    where e.id::text = (storage.foldername(name))[1] and e.es_principal));

-- 2) Función que devuelve solo la ruta del logo principal (no expone otros datos de la empresa)
create or replace function aurea_logo_principal()
returns text language sql stable security definer set search_path = public
as $$ select logo_path from empresas where es_principal limit 1 $$;
revoke all on function aurea_logo_principal() from public;
grant execute on function aurea_logo_principal() to authenticated;

-- Verificación (solo lectura)
select aurea_logo_principal() as ruta_logo_principal;
