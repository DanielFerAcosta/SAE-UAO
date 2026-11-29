-- =====================================================================
-- 01 · Editar y desactivar horarios (RF-02)
-- =====================================================================

-- 1. Nueva columna: una franja desactivada no se ofrece a estudiantes.
alter table public.horarios
  add column if not exists activo boolean not null default true;

-- 2. La regla "sin cruces" solo aplica a franjas activas.
alter table public.horarios
  drop constraint if exists profesor_sin_cruces;

alter table public.horarios
  add constraint profesor_sin_cruces
  exclude using gist (
    profesor_id with =,
    tstzrange(inicio, fin, '[)') with &&
  )
  where (activo);

-- 3. Trigger que valida cualquier modificación de una franja.
create or replace function private.validar_cambio_horario()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.profesor_id is distinct from old.profesor_id
     or new.creado_en is distinct from old.creado_en
  then
    raise exception 'No se puede cambiar el profesor de una franja.';
  end if;

  if old.inicio <= now() then
    raise exception 'No puedes modificar una franja que ya comenzó.';
  end if;

  if new.inicio <= now() then
    raise exception 'La franja debe comenzar en el futuro.';
  end if;

  if exists (
    select 1
    from public.reservas r
    where r.horario_id = old.id
      and r.estado in ('pendiente', 'confirmada')
  ) then
    raise exception
      'Esta franja tiene una reserva activa. Cancélala antes de modificarla.';
  end if;

  return new;
end;
$$;

drop trigger if exists comprobar_cambio_horario on public.horarios;

create trigger comprobar_cambio_horario
  before update on public.horarios
  for each row
  execute function private.validar_cambio_horario();

-- 4. Permiso: el profesor actualiza sus propias franjas futuras.
drop policy if exists horarios_actualizar_propios on public.horarios;

create policy horarios_actualizar_propios
  on public.horarios
  for update
  to authenticated
  using (
    profesor_id = (select auth.uid())
    and (select private.mi_rol()) = 'profesor'
    and inicio > now()
  )
  with check (
    profesor_id = (select auth.uid())
    and inicio > now()
  );

grant update (asignatura_id, inicio, fin, activo)
  on public.horarios
  to authenticated;

-- 5. Los estudiantes solo ven franjas activas.
create or replace function public.buscar_asesorias_disponibles(
  p_asignatura uuid default null,
  p_fecha date default null
)
returns table (
  horario_id uuid,
  asignatura_id uuid,
  asignatura_nombre text,
  profesor_id uuid,
  profesor_nombre text,
  inicio timestamptz,
  fin timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Debes iniciar sesión.';
  end if;

  if not exists (
    select 1 from public.perfiles p
    where p.id = auth.uid() and p.rol = 'estudiante'
  ) then
    raise exception 'Esta consulta está disponible para estudiantes.';
  end if;

  return query
  select h.id, h.asignatura_id, a.nombre, h.profesor_id, p.nombre, h.inicio, h.fin
  from public.horarios h
  join public.asignaturas a on a.id = h.asignatura_id
  join public.perfiles p on p.id = h.profesor_id
  where h.inicio > now()
    and h.activo                       -- NUEVO
    and p.rol = 'profesor'
    and (p_asignatura is null or h.asignatura_id = p_asignatura)
    and (
      p_fecha is null
      or (h.inicio at time zone 'America/Bogota')::date = p_fecha
    )
    and not exists (
      select 1 from public.reservas r
      where r.horario_id = h.id and r.estado <> 'cancelada'
    )
  order by h.inicio
  limit 100;
end;
$$;