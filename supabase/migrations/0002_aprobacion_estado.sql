-- AUREA ESTUDIO · Estado «por_aprobar» para proyectos
-- Ejecutar una vez en Supabase → SQL Editor. Es repetible (no falla si ya se aplicó).

do $$
declare
  c record;
begin
  -- Quitar la restricción CHECK actual de proyectos.estado (su nombre puede variar).
  for c in
    select conname from pg_constraint
    where conrelid = 'public.proyectos'::regclass
      and contype = 'c'
      and conkey = array[
        (select attnum from pg_attribute
         where attrelid = 'public.proyectos'::regclass and attname = 'estado' and not attisdropped)
      ]::smallint[]
      and pg_get_constraintdef(oid) ilike '%cotizado%'   -- solo la que enumera los estados
  loop
    execute format('alter table public.proyectos drop constraint %I', c.conname);
  end loop;

  -- Volver a crearla incluyendo «por_aprobar» entre «cotizado» y «aprobado».
  alter table public.proyectos
    add constraint proyectos_estado_check
    check (estado in ('cotizado', 'por_aprobar', 'aprobado', 'produccion', 'instalacion', 'entregado', 'cancelado'));
end $$;

-- Comprobación: debe devolver una fila con la nueva lista de estados.
select pg_get_constraintdef(oid) as restriccion
from pg_constraint
where conrelid = 'public.proyectos'::regclass and conname = 'proyectos_estado_check';
