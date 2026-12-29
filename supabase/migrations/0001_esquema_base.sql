-- =====================================================
-- AUREA ESTUDIO CO - ERP - Módulo base (v0.1)
-- Clientes, proyectos, catálogos y cotizaciones con AIU
-- Pegar completo en Supabase > SQL Editor > Run
-- =====================================================

-- ---------- CLIENTES ----------
create table clientes (
  id uuid primary key default gen_random_uuid(),
  nombre text not null,
  documento text,                -- cédula o NIT
  telefono text,
  email text,
  direccion text,
  notas text,
  creado_en timestamptz not null default now()
);

-- ---------- PROYECTOS ----------
create table proyectos (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references clientes(id),
  nombre text not null,
  tipo text not null check (tipo in ('integral', 'carpinteria_modulos', 'carpinteria_material')),
  estado text not null default 'cotizado'
    check (estado in ('cotizado', 'aprobado', 'produccion', 'instalacion', 'entregado', 'cancelado')),
  direccion_obra text,
  creado_en timestamptz not null default now()
);

-- ---------- CATÁLOGOS ----------
-- Módulos base (cocinas): precio establecido
create table modulos_base (
  id uuid primary key default gen_random_uuid(),
  codigo text unique not null,
  nombre text not null,
  categoria text,                -- base, alacena, columna, etc.
  ancho_cm numeric,
  alto_cm numeric,
  fondo_cm numeric,
  material_estandar text,
  precio_base numeric not null default 0,
  activo boolean not null default true
);

-- Herrajes: precio de compra y de venta
create table herrajes (
  id uuid primary key default gen_random_uuid(),
  codigo text unique not null,
  nombre text not null,
  unidad text not null default 'und',
  precio_compra numeric not null default 0,
  precio_venta numeric not null default 0,
  activo boolean not null default true
);

-- Materiales (tableros, chapas, etc.)
create table materiales (
  id uuid primary key default gen_random_uuid(),
  codigo text unique not null,
  nombre text not null,
  unidad text not null default 'und',
  precio_unitario numeric not null default 0,
  proveedor text,
  activo boolean not null default true
);

-- ---------- COTIZACIONES ----------
create table cotizaciones (
  id uuid primary key default gen_random_uuid(),
  proyecto_id uuid not null references proyectos(id) on delete cascade,
  version int not null default 1,
  estado text not null default 'borrador' check (estado in ('borrador', 'enviada', 'aprobada', 'rechazada')),
  -- AIU: porcentajes sobre el costo directo (editables por cotización)
  pct_administracion numeric not null default 0,
  pct_imprevistos numeric not null default 0,
  pct_utilidad numeric not null default 0,
  pct_iva numeric not null default 19,
  iva_base text not null default 'utilidad' check (iva_base in ('utilidad', 'total')),
  notas text,
  creado_en timestamptz not null default now(),
  unique (proyecto_id, version)
);

-- Partidas: cada línea de la cotización
create table partidas (
  id uuid primary key default gen_random_uuid(),
  cotizacion_id uuid not null references cotizaciones(id) on delete cascade,
  orden int not null default 1,
  tipo text not null check (tipo in ('modulo', 'costeo', 'obra_civil', 'herraje')),
  descripcion text not null,
  cantidad numeric not null default 1,
  unidad text not null default 'und',
  -- Para tipo 'modulo': precio base del catálogo (queda copiado, no cambia si el catálogo cambia)
  modulo_id uuid references modulos_base(id),
  valor_unitario numeric not null default 0,
  recargo_unitario numeric not null default 0,   -- complejidad / variación del modelo base
  -- Para tipo 'costeo' y 'obra_civil': costos directos por componente
  costo_materiales numeric not null default 0,
  costo_herrajes numeric not null default 0,
  costo_mano_obra numeric not null default 0,
  costo_otros numeric not null default 0,
  -- Si es falso, el valor se suma tal cual (sin aplicar AIU), útil si el precio ya lo incluye
  aplica_aiu boolean not null default true,
  valor_directo numeric generated always as (
    cantidad * (valor_unitario + recargo_unitario)
    + costo_materiales + costo_herrajes + costo_mano_obra + costo_otros
  ) stored
);

-- ---------- TOTALES (se calculan solos) ----------
create view cotizacion_totales as
select
  t.cotizacion_id,
  t.directo_aiu,
  t.directo_fijo,
  t.administracion,
  t.imprevistos,
  t.utilidad,
  t.directo_aiu + t.administracion + t.imprevistos + t.utilidad + t.directo_fijo as subtotal,
  t.iva,
  t.directo_aiu + t.administracion + t.imprevistos + t.utilidad + t.directo_fijo + t.iva as total
from (
  select
    c.id as cotizacion_id,
    coalesce(sum(p.valor_directo) filter (where p.aplica_aiu), 0) as directo_aiu,
    coalesce(sum(p.valor_directo) filter (where not p.aplica_aiu), 0) as directo_fijo,
    coalesce(sum(p.valor_directo) filter (where p.aplica_aiu), 0) * c.pct_administracion / 100 as administracion,
    coalesce(sum(p.valor_directo) filter (where p.aplica_aiu), 0) * c.pct_imprevistos / 100 as imprevistos,
    coalesce(sum(p.valor_directo) filter (where p.aplica_aiu), 0) * c.pct_utilidad / 100 as utilidad,
    case c.iva_base
      when 'utilidad' then coalesce(sum(p.valor_directo) filter (where p.aplica_aiu), 0) * c.pct_utilidad / 100 * c.pct_iva / 100
      else (
        coalesce(sum(p.valor_directo), 0)
        + coalesce(sum(p.valor_directo) filter (where p.aplica_aiu), 0)
          * (c.pct_administracion + c.pct_imprevistos + c.pct_utilidad) / 100
      ) * c.pct_iva / 100
    end as iva
  from cotizaciones c
  left join partidas p on p.cotizacion_id = c.id
  group by c.id
) t;

-- ---------- SEGURIDAD ----------
-- Solo usuarios con sesión iniciada pueden ver y editar datos
alter table clientes enable row level security;
alter table proyectos enable row level security;
alter table modulos_base enable row level security;
alter table herrajes enable row level security;
alter table materiales enable row level security;
alter table cotizaciones enable row level security;
alter table partidas enable row level security;

create policy "acceso_autenticados" on clientes for all to authenticated using (true) with check (true);
create policy "acceso_autenticados" on proyectos for all to authenticated using (true) with check (true);
create policy "acceso_autenticados" on modulos_base for all to authenticated using (true) with check (true);
create policy "acceso_autenticados" on herrajes for all to authenticated using (true) with check (true);
create policy "acceso_autenticados" on materiales for all to authenticated using (true) with check (true);
create policy "acceso_autenticados" on cotizaciones for all to authenticated using (true) with check (true);
create policy "acceso_autenticados" on partidas for all to authenticated using (true) with check (true);

alter view cotizacion_totales set (security_invoker = true);
