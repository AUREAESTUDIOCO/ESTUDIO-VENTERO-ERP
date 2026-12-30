-- AUREA ESTUDIO · Nombres de los miembros del equipo (solo administradores)
-- Ejecutar DESPUÉS de hacer una copia de seguridad de la base de datos.
-- No modifica tablas ni la función aurea_equipo: agrega una función aparte.
-- El nombre de cada usuario se guarda en su cuenta (user_metadata.nombre).

create or replace function public.aurea_nombres_equipo()
returns table(user_id uuid, nombre text)
language sql stable security definer set search_path = public, auth
as $$
  select m.user_id,
         coalesce(nullif(trim(u.raw_user_meta_data->>'nombre'), ''), '') as nombre
  from public.miembros m
  join auth.users u on u.id = m.user_id
  where m.empresa_id = public.aurea_empresa_actual()
    and public.aurea_rol_actual() = 'admin'
$$;

revoke all on function public.aurea_nombres_equipo() from public, anon;
grant execute on function public.aurea_nombres_equipo() to authenticated;

-- Comprobación: como administrador, debe listar los miembros de tu empresa con su nombre.
-- select * from public.aurea_nombres_equipo();
