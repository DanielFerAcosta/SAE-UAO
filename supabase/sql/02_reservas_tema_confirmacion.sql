-- =====================================================================
-- 02 · Reserva con tema y confirmación inmediata (RF-04, RF-06)
-- =====================================================================

-- 1. Columna del tema (opcional en la tabla para no romper reservas viejas).
alter table public.reservas
  add column if not exists tema text;

alter table public.reservas
  drop constraint if exists reservas_tema_valido;

alter table public.reservas
  add constraint reservas_tema_valido
  check (tema is null or char_length(btrim(tema)) between 5 and 300);

-- 2. Nueva versión del trigger de reservas (cambios marcados NUEVO).
create or replace function private.validar_reserva()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  usuario_actual uuid := auth.uid();
  docente uuid;
  inicio_horario timestamptz;
  fin_horario timestamptz;
  horario_activo boolean;
begin
  if usuario_actual is null then
    raise exception 'Debes iniciar sesión.';
  end if;

  select h.profesor_id, h.inicio, h.fin, h.activo
  into docente, inicio_horario, fin_horario, horario_activo
  from public.horarios h
  where h.id = new.horario_id
  for update;

  if not found then
    raise exception 'El horario no existe.';
  end if;

  if tg_op = 'INSERT' then
    if new.estudiante_id <> usuario_actual then
      raise exception 'Solo puedes reservar a tu nombre.';
    end if;

    if not exists (
      select 1 from public.perfiles p
      where p.id = usuario_actual and p.rol = 'estudiante'
    ) then
      raise exception 'Solo los estudiantes pueden crear reservas.';
    end if;

    if inicio_horario <= now() then
      raise exception 'No puedes reservar un horario que ya comenzó.';
    end if;

    -- NUEVO: la franja debe estar activa.
    if not horario_activo then
      raise exception 'Esta franja ya no está disponible.';
    end if;

    -- NUEVO: el tema es obligatorio.
    new.tema := btrim(coalesce(new.tema, ''));

    if char_length(new.tema) < 5 then
      raise exception 'Describe el tema de la asesoría (mínimo 5 caracteres).';
    end if;

    -- NUEVO: confirmación inmediata.
    new.estado := 'confirmada';

    return new;
  end if;

  if new.id is distinct from old.id
     or new.horario_id is distinct from old.horario_id
     or new.estudiante_id is distinct from old.estudiante_id
     or new.creada_en is distinct from old.creada_en
     or new.tema is distinct from old.tema            -- NUEVO
  then
    raise exception 'Solo se permite modificar el estado de la reserva.';
  end if;

  if usuario_actual <> old.estudiante_id and usuario_actual <> docente then
    raise exception 'No tienes permisos para gestionar esta reserva.';
  end if;

  if new.estado = old.estado then
    return new;
  end if;

  if old.estado in ('cancelada', 'realizada') then
    raise exception 'Una reserva finalizada no puede cambiar de estado.';
  end if;

  if usuario_actual = old.estudiante_id then
    if new.estado <> 'cancelada' then
      raise exception 'El estudiante solo puede cancelar su reserva.';
    end if;

    if inicio_horario <= now() then
      raise exception 'Ya comenzó la asesoría; no puedes cancelarla.';
    end if;

    return new;
  end if;

  if new.estado = 'confirmada' and old.estado = 'pendiente'
     and inicio_horario > now() then
    return new;
  end if;

  if new.estado = 'cancelada' and inicio_horario > now() then
    return new;
  end if;

  if new.estado = 'realizada' and old.estado = 'confirmada'
     and fin_horario <= now() then
    return new;
  end if;

  raise exception 'El cambio de estado no está permitido para esta reserva.';
end;
$$;

-- 3. La política RLS ahora espera el estado que pone el trigger.
drop policy if exists reservas_crear_estudiante on public.reservas;

create policy reservas_crear_estudiante
  on public.reservas
  for insert
  to authenticated
  with check (
    estudiante_id = (select auth.uid())
    and (select private.mi_rol()) = 'estudiante'
    and estado = 'confirmada'
    and exists (
      select 1 from public.horarios h
      where h.id = reservas.horario_id
        and h.inicio > now()
        and h.activo
    )
  );

grant insert (tema) on public.reservas to authenticated;

-- 4. El listado incluye el tema (cambia lo que devuelve: drop + create).
drop function if exists public.listar_mis_reservas();

create function public.listar_mis_reservas()
returns table (
  id uuid,
  horario_id uuid,
  estudiante_id uuid,
  estudiante_nombre text,
  profesor_id uuid,
  profesor_nombre text,
  asignatura_nombre text,
  inicio timestamptz,
  fin timestamptz,
  estado text,
  tema text,
  creada_en timestamptz
)
language sql
stable
set search_path = ''
as $$
  select r.id, h.id, r.estudiante_id, estudiante.nombre,
         h.profesor_id, profesor.nombre, a.nombre,
         h.inicio, h.fin, r.estado, r.tema, r.creada_en
  from public.reservas r
  join public.horarios h on h.id = r.horario_id
  join public.asignaturas a on a.id = h.asignatura_id
  join public.perfiles estudiante on estudiante.id = r.estudiante_id
  join public.perfiles profesor on profesor.id = h.profesor_id
  where r.estudiante_id = auth.uid()
     or h.profesor_id = auth.uid()
  order by h.inicio desc, r.creada_en desc;
$$;

revoke execute on function public.listar_mis_reservas() from public, anon;
grant execute on function public.listar_mis_reservas() to authenticated;

-- 5. Resumen del profesor: próximas y por cerrar (ya no hay pendientes).
create or replace function public.resumen_profesor()
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  resultado jsonb;
begin
  if auth.uid() is null then
    raise exception 'Debes iniciar sesión.';
  end if;

  if not exists (
    select 1 from public.perfiles p
    where p.id = auth.uid() and p.rol = 'profesor'
  ) then
    raise exception 'Esta consulta es exclusiva para profesores.';
  end if;

  select jsonb_build_object(
    'disponibles', (
      select count(*) from public.horarios h
      where h.profesor_id = auth.uid() and h.inicio > now() and h.activo
        and not exists (
          select 1 from public.reservas r
          where r.horario_id = h.id and r.estado <> 'cancelada'
        )
    ),
    'proximas', (
      select count(*) from public.reservas r
      join public.horarios h on h.id = r.horario_id
      where h.profesor_id = auth.uid()
        and r.estado in ('pendiente', 'confirmada')
        and h.inicio > now()
    ),
    'por_cerrar', (
      select count(*) from public.reservas r
      join public.horarios h on h.id = r.horario_id
      where h.profesor_id = auth.uid()
        and r.estado = 'confirmada'
        and h.fin <= now()
    ),
    'realizadas', (
      select count(*) from public.reservas r
      join public.horarios h on h.id = r.horario_id
      where h.profesor_id = auth.uid() and r.estado = 'realizada'
    )
  )
  into resultado;

  return resultado;
end;
$$;