-- AUREA ESTUDIO · Flujo completo de estados de proyecto (13 estados)
-- Ejecutar DESPUÉS de hacer una copia de seguridad de la base de datos.
-- No borra datos: solo amplía la lista de estados permitidos.

alter table public.proyectos drop constraint if exists proyectos_estado_check;

alter table public.proyectos
  add constraint proyectos_estado_check
  check (estado in (
    'levantamiento', 'cotizado', 'por_aprobar', 'aprobado', 'compras',
    'produccion', 'alistamiento', 'transporte', 'instalacion',
    'entregado', 'postventa', 'cierre', 'cancelado'
  ));

-- Comprobación: debe devolver la nueva restricción con los 13 estados.
select conname, pg_get_constraintdef(oid)
from pg_constraint
where conrelid = 'public.proyectos'::regclass and conname = 'proyectos_estado_check';
