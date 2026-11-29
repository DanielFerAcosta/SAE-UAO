-- =====================================================================
-- 03 · Notificaciones por correo y recordatorios (RF-12, RF-13)
-- =====================================================================

-- 1. Bandeja de salida.
create table if not exists public.notificaciones (
  id uuid primary key default gen_random_uuid(),
  reserva_id uuid not null references public.reservas(id) on delete cascade,
  destinatario_id uuid not null references public.perfiles(id) on delete cascade,
  tipo text not null
    check (tipo in ('reserva_confirmada', 'reserva_cancelada', 'recordatorio')),
  estado text not null default 'pendiente'
    check (estado in ('pendiente', 'enviando', 'enviada', 'fallida', 'descartada')),
  intentos integer not null default 0 check (intentos >= 0),
  ultimo_intento_en timestamptz,
  enviada_en timestamptz,
  ultimo_error text,
  creada_en timestamptz not null default now(),
  constraint notificacion_unica unique (reserva_id, destinatario_id, tipo)
);

create index if not exists notificaciones_estado_idx
  on public.notificaciones (estado, creada_en);

alter table public.notificaciones enable row level security;
revoke all on public.notificaciones from anon, authenticated;

-- 2. Trigger: al confirmar o cancelar, encola un correo para cada uno.
create or replace function private.encolar_notificaciones()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  tipo_correo text;
  docente uuid;
begin
  if new.estado = 'confirmada'
     and (tg_op = 'INSERT' or old.estado is distinct from 'confirmada')
  then
    tipo_correo := 'reserva_confirmada';
  elsif tg_op = 'UPDATE'
     and new.estado = 'cancelada'
     and old.estado is distinct from 'cancelada'
  then
    tipo_correo := 'reserva_cancelada';
  else
    return new;
  end if;

  select h.profesor_id into docente
  from public.horarios h
  where h.id = new.horario_id;

  insert into public.notificaciones (reserva_id, destinatario_id, tipo)
  values
    (new.id, new.estudiante_id, tipo_correo),
    (new.id, docente, tipo_correo)
  on conflict (reserva_id, destinatario_id, tipo) do nothing;

  return new;
end;
$$;

drop trigger if exists encolar_notificaciones on public.reservas;

create trigger encolar_notificaciones
  after insert or update of estado on public.reservas
  for each row
  execute function private.encolar_notificaciones();

-- 3. Recordatorios para asesorías de las próximas 24 h
--    (si se reservó con menos de 24 h, basta el correo de confirmación).
create or replace function public.preparar_recordatorios()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  total integer;
begin
  insert into public.notificaciones (reserva_id, destinatario_id, tipo)
  select r.id, destinatario.id, 'recordatorio'
  from public.reservas r
  join public.horarios h on h.id = r.horario_id
  cross join lateral (
    values (r.estudiante_id), (h.profesor_id)
  ) as destinatario(id)
  where r.estado = 'confirmada'
    and h.inicio > now()
    and h.inicio <= now() + interval '24 hours'
    and r.creada_en <= h.inicio - interval '24 hours'
  on conflict (reserva_id, destinatario_id, tipo) do nothing;

  get diagnostics total = row_count;
  return total;
end;
$$;

-- 4. La Edge Function toma un lote de correos para enviar.
create or replace function public.tomar_notificaciones(p_limite integer default 20)
returns table (
  id uuid,
  tipo text,
  correo text,
  destinatario_nombre text,
  es_profesor boolean,
  estudiante_nombre text,
  profesor_nombre text,
  asignatura_nombre text,
  inicio timestamptz,
  fin timestamptz,
  tema text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Recordatorios que ya no aplican (reserva cancelada o ya pasó).
  update public.notificaciones n
  set estado = 'descartada'
  from public.reservas r
  join public.horarios h on h.id = r.horario_id
  where n.reserva_id = r.id
    and n.tipo = 'recordatorio'
    and n.estado in ('pendiente', 'fallida')
    and (r.estado <> 'confirmada' or h.inicio <= now());

  return query
  with lote as (
    select n.id
    from public.notificaciones n
    where n.estado = 'pendiente'
       or (n.estado = 'fallida' and n.intentos < 3)
       or (n.estado = 'enviando' and n.ultimo_intento_en < now() - interval '15 minutes')
    order by n.creada_en
    limit p_limite
    for update skip locked
  ),
  tomadas as (
    update public.notificaciones n
    set estado = 'enviando',
        intentos = n.intentos + 1,
        ultimo_intento_en = now()
    from lote
    where n.id = lote.id
    returning n.*
  )
  select
    t.id,
    t.tipo,
    u.email::text,
    destinatario.nombre,
    t.destinatario_id = h.profesor_id,
    estudiante.nombre,
    profesor.nombre,
    a.nombre,
    h.inicio,
    h.fin,
    r.tema
  from tomadas t
  join auth.users u on u.id = t.destinatario_id
  join public.perfiles destinatario on destinatario.id = t.destinatario_id
  join public.reservas r on r.id = t.reserva_id
  join public.horarios h on h.id = r.horario_id
  join public.asignaturas a on a.id = h.asignatura_id
  join public.perfiles estudiante on estudiante.id = r.estudiante_id
  join public.perfiles profesor on profesor.id = h.profesor_id;
end;
$$;

-- 5. La Edge Function informa si el correo salió o falló.
create or replace function public.marcar_notificacion(
  p_id uuid,
  p_enviada boolean,
  p_error text default null
)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.notificaciones
  set estado = case when p_enviada then 'enviada' else 'fallida' end,
      enviada_en = case when p_enviada then now() else null end,
      ultimo_error = left(p_error, 500)
  where id = p_id;
$$;

-- 6. Solo la Edge Function (service_role) puede llamarlas.
revoke execute on function public.preparar_recordatorios() from public, anon, authenticated;
revoke execute on function public.tomar_notificaciones(integer) from public, anon, authenticated;
revoke execute on function public.marcar_notificacion(uuid, boolean, text) from public, anon, authenticated;

grant execute on function public.preparar_recordatorios() to service_role;
grant execute on function public.tomar_notificaciones(integer) to service_role;
grant execute on function public.marcar_notificacion(uuid, boolean, text) to service_role;