-- AUREA · Migración: aislar por empresa las 9 tablas de almacén, compras, costos y solicitudes.
-- Antes de ejecutar: haz una copia de seguridad del proyecto en Supabase.
-- Los registros existentes se asignan a la empresa indicada en la variable emp (abajo).

do $$
declare
  emp uuid;
  n int;
  t text;
begin
  -- Empresa a la que se asignan los registros existentes (cuenta juanpaventeroibass).
  -- Para cambiarla, reemplaza este ID por el de la otra empresa.
  emp := '62d5ceba-08e4-4add-8074-b7ec6792eb84';
  select count(*) into n from empresas where id = emp;
  if n <> 1 then
    raise exception 'La empresa % no existe. Migración detenida.', emp;
  end if;

  -- Grupo A: operación (almacén, solicitudes, horas y gastos de proyecto)
  -- Grupo B: compras y presupuestos (solo admin)
  for t in select unnest(array['almacen_minimos','almacen_movimientos','solicitud_lineas',
                              'solicitudes_material','proyecto_horas','proyecto_gastos',
                              'ordenes_compra','orden_compra_lineas','proyecto_presupuestos']) loop

    execute format('alter table %I add column if not exists empresa_id uuid references empresas(id) default aurea_empresa_actual()', t);
    execute format('update %I set empresa_id = %L where empresa_id is null', t, emp);
    execute format('alter table %I alter column empresa_id set not null', t);
    execute format('alter table %I enable row level security', t);
    execute format('create index if not exists %I on %I (empresa_id)', 'idx_' || t || '_empresa', t);
  end loop;
end $$;

-- Quitar las políticas abiertas (using true) de las 9 tablas
drop policy if exists almacen_min_auth on almacen_minimos;
drop policy if exists almacen_mov_auth on almacen_movimientos;
drop policy if exists sol_lin_auth on solicitud_lineas;
drop policy if exists sol_auth on solicitudes_material;
drop policy if exists horas_auth on proyecto_horas;
drop policy if exists gastos_auth on proyecto_gastos;
drop policy if exists oc_auth on ordenes_compra;
drop policy if exists oc_lin_auth on orden_compra_lineas;
drop policy if exists pres_auth on proyecto_presupuestos;

-- Grupo A: operación
do $$
declare t text;
begin
  foreach t in array array['almacen_minimos','almacen_movimientos','solicitud_lineas',
                           'solicitudes_material','proyecto_horas','proyecto_gastos'] loop
    execute format('drop policy if exists emp_sel on %I', t);
    execute format('drop policy if exists emp_ins on %I', t);
    execute format('drop policy if exists emp_upd on %I', t);
    execute format('drop policy if exists emp_del on %I', t);
    execute format('create policy emp_sel on %I for select to authenticated using (empresa_id = (select aurea_empresa_actual()))', t);
    execute format('create policy emp_ins on %I for insert to authenticated with check (empresa_id = (select aurea_empresa_actual()) and aurea_puede(%L::text[]))', t, '{admin,asesor,disenador,produccion}');
    execute format('create policy emp_upd on %I for update to authenticated using (empresa_id = (select aurea_empresa_actual()) and aurea_puede(%L::text[])) with check (empresa_id = (select aurea_empresa_actual()) and aurea_puede(%L::text[]))', t, '{admin,asesor,disenador,produccion}', '{admin,asesor,disenador,produccion}');
    execute format('create policy emp_del on %I for delete to authenticated using (empresa_id = (select aurea_empresa_actual()) and aurea_puede(%L::text[]))', t, '{admin,asesor,disenador,produccion}');
  end loop;
end $$;

-- Grupo B: compras y presupuestos (solo admin)
do $$
declare t text;
begin
  foreach t in array array['ordenes_compra','orden_compra_lineas','proyecto_presupuestos'] loop
    execute format('drop policy if exists emp_sel on %I', t);
    execute format('drop policy if exists emp_ins on %I', t);
    execute format('drop policy if exists emp_upd on %I', t);
    execute format('drop policy if exists emp_del on %I', t);
    execute format('create policy emp_sel on %I for select to authenticated using (empresa_id = (select aurea_empresa_actual()) and aurea_puede(%L::text[]))', t, '{admin}');
    execute format('create policy emp_ins on %I for insert to authenticated with check (empresa_id = (select aurea_empresa_actual()) and aurea_puede(%L::text[]))', t, '{admin}');
    execute format('create policy emp_upd on %I for update to authenticated using (empresa_id = (select aurea_empresa_actual()) and aurea_puede(%L::text[])) with check (empresa_id = (select aurea_empresa_actual()) and aurea_puede(%L::text[]))', t, '{admin}', '{admin}');
    execute format('create policy emp_del on %I for delete to authenticated using (empresa_id = (select aurea_empresa_actual()) and aurea_puede(%L::text[]))', t, '{admin}');
  end loop;
end $$;

-- Verificación (solo lectura): cada tabla debe mostrar 4 políticas y ninguna con "true"
select tablename, policyname, cmd, qual
from pg_policies
where schemaname = 'public'
  and tablename in ('almacen_minimos','almacen_movimientos','solicitud_lineas','solicitudes_material',
                    'proyecto_horas','proyecto_gastos','ordenes_compra','orden_compra_lineas','proyecto_presupuestos')
order by tablename, cmd;
