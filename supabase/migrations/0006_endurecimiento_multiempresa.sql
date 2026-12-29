-- Endurecimiento idempotente para instalaciones que ya aplicaron 0001-0005.
-- Los datos históricos deben tener empresa_id válido antes de aplicar esta migración.

do $$
declare
  t text;
  p record;
  col smallint;
  idx record;
begin
  -- Las tablas de primer nivel deben tener dueño de empresa antes de aplicar RLS.
  foreach t in array array['clientes', 'proyectos', 'modulos_base', 'herrajes', 'materiales'] loop
    if to_regclass(format('public.%I', t)) is null then
      raise exception 'Falta la tabla public.%; no se puede aplicar aislamiento multiempresa.', t;
    end if;
    if not exists (
      select 1 from information_schema.columns
      where table_schema = 'public' and table_name = t and column_name = 'empresa_id'
    ) then
      raise exception 'Falta %.empresa_id; revisa la migración multiempresa antes de continuar.', t;
    end if;
    execute format('alter table public.%I alter column empresa_id set default public.aurea_empresa_actual()', t);
  end loop;

  -- Quitar políticas anteriores completas para que una política permisiva no se combine por OR.
  foreach t in array array['clientes', 'proyectos', 'modulos_base', 'herrajes', 'materiales', 'cotizaciones', 'partidas'] loop
    if to_regclass(format('public.%I', t)) is null then
      raise exception 'Falta la tabla public.%; no se puede aplicar RLS.', t;
    end if;
    execute format('alter table public.%I enable row level security', t);
    for p in
      select policyname from pg_policies
      where schemaname = 'public' and tablename = t
    loop
      execute format('drop policy %I on public.%I', p.policyname, t);
    end loop;
  end loop;

  -- Quitar UNIQUE(codigo) global y recrear UNIQUE(empresa_id, codigo).
  foreach t in array array['modulos_base', 'herrajes', 'materiales'] loop
    select attnum into col
    from pg_attribute
    where attrelid = format('public.%I', t)::regclass and attname = 'codigo' and not attisdropped;

    for p in
      select conname
      from pg_constraint
      where conrelid = format('public.%I', t)::regclass
        and contype = 'u'
        and conkey = array[col]::smallint[]
    loop
      execute format('alter table public.%I drop constraint %I', t, p.conname);
    end loop;

    for idx in
      select index_class.relname
      from pg_index i
      join pg_class table_class on table_class.oid = i.indrelid
      join pg_namespace n on n.oid = table_class.relnamespace
      join pg_class index_class on index_class.oid = i.indexrelid
      where n.nspname = 'public'
        and table_class.relname = t
        and i.indisunique
        and i.indnatts = 1
        and i.indkey[0] = col
    loop
      execute format('drop index if exists public.%I', idx.relname);
    end loop;

    execute format(
      'create unique index if not exists %I on public.%I (empresa_id, codigo)',
      t || '_empresa_codigo_uidx', t
    );
  end loop;
end $$;

-- Clientes y proyectos: empresa obligatoria; los asesores con solo_propios solo ven filas propias.
create policy emp_sel on public.clientes for select to authenticated
  using (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_ve_fila(creado_por));
create policy emp_ins on public.clientes for insert to authenticated
  with check (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and public.aurea_ve_fila(creado_por));
create policy emp_upd on public.clientes for update to authenticated
  using (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and public.aurea_ve_fila(creado_por))
  with check (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and public.aurea_ve_fila(creado_por));
create policy emp_del on public.clientes for delete to authenticated
  using (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and public.aurea_ve_fila(creado_por));

create policy emp_sel on public.proyectos for select to authenticated
  using (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_ve_fila(creado_por));
create policy emp_ins on public.proyectos for insert to authenticated
  with check (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and public.aurea_ve_fila(creado_por));
create policy emp_upd on public.proyectos for update to authenticated
  using (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and public.aurea_ve_fila(creado_por))
  with check (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and public.aurea_ve_fila(creado_por));
create policy emp_del on public.proyectos for delete to authenticated
  using (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and public.aurea_ve_fila(creado_por));

-- Los catálogos con empresa_id NULL son filas base compartidas; las filas privadas siguen aisladas.
do $$
declare
  t text;
  roles text[];
begin
  foreach t in array array['modulos_base', 'herrajes', 'materiales'] loop
    roles := array['admin', 'asesor', 'disenador', 'produccion'];
    execute format(
      'create policy emp_sel on public.%I for select to authenticated using (empresa_id is null or empresa_id = (select public.aurea_empresa_actual()))',
      t
    );
    execute format(
      'create policy emp_ins on public.%I for insert to authenticated with check (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede(%L::text[]))',
      t, roles
    );
    execute format(
      'create policy emp_upd on public.%I for update to authenticated using (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede(%L::text[])) with check (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede(%L::text[]))',
      t, roles, roles
    );
    execute format(
      'create policy emp_del on public.%I for delete to authenticated using (empresa_id = (select public.aurea_empresa_actual()) and public.aurea_puede(%L::text[]))',
      t, roles
    );
  end loop;
end $$;

-- Cotizaciones y partidas heredan el límite de empresa y solo_propios del proyecto padre.
create policy emp_sel on public.cotizaciones for select to authenticated
  using (exists (
    select 1 from public.proyectos p
    where p.id = cotizaciones.proyecto_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ));
create policy emp_ins on public.cotizaciones for insert to authenticated
  with check (public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and exists (
    select 1 from public.proyectos p
    where p.id = cotizaciones.proyecto_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ));
create policy emp_upd on public.cotizaciones for update to authenticated
  using (public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and exists (
    select 1 from public.proyectos p
    where p.id = cotizaciones.proyecto_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ))
  with check (public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and exists (
    select 1 from public.proyectos p
    where p.id = cotizaciones.proyecto_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ));
create policy emp_del on public.cotizaciones for delete to authenticated
  using (public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and exists (
    select 1 from public.proyectos p
    where p.id = cotizaciones.proyecto_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ));

create policy emp_sel on public.partidas for select to authenticated
  using (exists (
    select 1 from public.cotizaciones c
    join public.proyectos p on p.id = c.proyecto_id
    where c.id = partidas.cotizacion_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ));
create policy emp_ins on public.partidas for insert to authenticated
  with check (public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and exists (
    select 1 from public.cotizaciones c
    join public.proyectos p on p.id = c.proyecto_id
    where c.id = partidas.cotizacion_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ));
create policy emp_upd on public.partidas for update to authenticated
  using (public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and exists (
    select 1 from public.cotizaciones c
    join public.proyectos p on p.id = c.proyecto_id
    where c.id = partidas.cotizacion_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ))
  with check (public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and exists (
    select 1 from public.cotizaciones c
    join public.proyectos p on p.id = c.proyecto_id
    where c.id = partidas.cotizacion_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ));
create policy emp_del on public.partidas for delete to authenticated
  using (public.aurea_puede('{admin,asesor,disenador,produccion}'::text[]) and exists (
    select 1 from public.cotizaciones c
    join public.proyectos p on p.id = c.proyecto_id
    where c.id = partidas.cotizacion_id
      and p.empresa_id = (select public.aurea_empresa_actual())
      and public.aurea_ve_fila(p.creado_por)
  ));

-- La marca no se controla con la política de empresa: el trigger también protege escrituras REST.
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

-- Mantener idéntica y determinista la empresa seleccionada por el contexto HTTP y las políticas RLS.
create or replace function public.aurea_empresa_actual()
returns uuid
language sql stable security definer set search_path = public
as $$
  select m.empresa_id
  from public.miembros m
  join public.empresas e on e.id = m.empresa_id
  where m.user_id = auth.uid() and m.activo and e.activa
  order by m.creado_en desc, m.empresa_id
  limit 1
$$;

create or replace function public.aurea_rol_actual()
returns text
language sql stable security definer set search_path = public
as $$
  select m.rol
  from public.miembros m
  join public.empresas e on e.id = m.empresa_id
  where m.user_id = auth.uid() and m.activo and e.activa
  order by m.creado_en desc, m.empresa_id
  limit 1
$$;

create or replace function public.aurea_mi_empresa()
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  uid uuid := auth.uid();
  mail text;
  inv record;
  r jsonb;
begin
  if uid is null then raise exception 'No autenticado'; end if;
  select lower(email) into mail from auth.users where id = uid;
  if not exists (select 1 from public.miembros where user_id = uid) then
    select * into inv
    from public.invitaciones
    where email = mail and aceptada_en is null and expira_en > now()
    order by creado_en desc
    limit 1;
    if found then
      insert into public.miembros(user_id, empresa_id, rol, email)
      values (uid, inv.empresa_id, inv.rol, mail);
      update public.invitaciones set aceptada_en = now() where id = inv.id;
    end if;
  end if;
  select jsonb_build_object(
    'empresa_id', e.id, 'empresa', e.nombre, 'rol', m.rol, 'email', m.email,
    'activo', m.activo and e.activa, 'catalogo_ok', e.catalogo_ok, 'solo_propios', e.solo_propios
  )
  into r
  from public.miembros m
  join public.empresas e on e.id = m.empresa_id
  where m.user_id = uid
  order by (m.activo and e.activa) desc, m.creado_en desc, m.empresa_id
  limit 1;
  return coalesce(r, jsonb_build_object('sin_empresa', true, 'email', mail));
end;
$$;
drop trigger if exists empresas_proteger_marca on public.empresas;
create trigger empresas_proteger_marca
before update on public.empresas
for each row execute function public.aurea_proteger_empresa_marca();

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('logos', 'logos', false, 2097152, array['image/png'])
on conflict (id) do update
set public = false, file_size_limit = 2097152, allowed_mime_types = array['image/png'];

-- Solo una empresa principal; conservar como principal el ID configurado por 0004.
update public.empresas
set es_principal = false
where es_principal and id <> '62d5ceba-08e4-4add-8074-b7ec6792eb84';
create unique index if not exists empresas_una_principal_idx
  on public.empresas (es_principal) where es_principal = true;

create or replace function public.aurea_logo_principal()
returns text
language sql stable security definer set search_path = public
as $$ select logo_path from public.empresas where es_principal order by id limit 1 $$;
revoke all on function public.aurea_logo_principal() from public;
grant execute on function public.aurea_logo_principal() to authenticated;

-- Contador serializado por token para que solicitudes paralelas no evadan el bloqueo.
create table if not exists public.aprobacion_intentos (
  token text primary key check (token ~ '^[a-f0-9]{48}$'),
  intentos integer not null default 0 check (intentos >= 0),
  bloqueado_hasta timestamptz,
  actualizado_en timestamptz not null default now()
);
alter table public.aprobacion_intentos enable row level security;
revoke all on public.aprobacion_intentos from public, anon, authenticated;
grant select on public.aprobacion_intentos to service_role;

create or replace function public.aurea_aprobacion_intento(p_token text, p_correcto boolean)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  r public.aprobacion_intentos%rowtype;
  ahora timestamptz := clock_timestamp();
begin
  if p_token !~ '^[a-f0-9]{48}$' then
    raise exception 'Token no válido';
  end if;

  insert into public.aprobacion_intentos(token)
  values (p_token)
  on conflict (token) do nothing;

  select * into r
  from public.aprobacion_intentos
  where token = p_token
  for update;

  if r.bloqueado_hasta is not null and r.bloqueado_hasta > ahora then
    return jsonb_build_object('permitido', false, 'bloqueadoHasta', r.bloqueado_hasta, 'intentos', r.intentos);
  end if;

  if p_correcto then
    update public.aprobacion_intentos
    set intentos = 0, bloqueado_hasta = null, actualizado_en = ahora
    where token = p_token;
    return jsonb_build_object('permitido', true, 'intentos', 0);
  end if;

  if r.bloqueado_hasta is not null then
    r.intentos := 0;
  end if;
  r.intentos := r.intentos + 1;
  r.bloqueado_hasta := case
    when r.intentos >= 5 then ahora + interval '10 minutes'
    else null
  end;
  update public.aprobacion_intentos
  set intentos = r.intentos, bloqueado_hasta = r.bloqueado_hasta, actualizado_en = ahora
  where token = p_token;
  return jsonb_build_object(
    'permitido', true,
    'intentos', r.intentos,
    'bloqueadoHasta', r.bloqueado_hasta
  );
end;
$$;
revoke all on function public.aurea_aprobacion_intento(text, boolean) from public, anon, authenticated;
grant execute on function public.aurea_aprobacion_intento(text, boolean) to service_role;
