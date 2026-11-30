-- =====================================================================
-- 05 · Rol administrador
-- Permite que una persona de la universidad gestione usuarios,
-- asignaturas y asignación de docentes desde la app, sin SQL.
-- Ejecutar completo en Supabase → SQL Editor.
-- =====================================================================

-- 1. Nuevo valor permitido para el rol.
alter table public.perfiles
  drop constraint if exists perfiles_rol_check;

alter table public.perfiles
  add constraint perfiles_rol_check
  check (rol in ('estudiante', 'profesor', 'administrador'));

-- 2. Función auxiliar: ¿el usuario actual es administrador?
create or replace function private.es_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.perfiles p
    where p.id = auth.uid()
      and p.rol = 'administrador'
  );
$$;

-- 3. Asignaturas: el administrador las crea, renombra y borra.
--    (Borrar falla si la asignatura ya tiene docentes u horarios.)
drop policy if exists asignaturas_admin_crear on public.asignaturas;
drop policy if exists asignaturas_admin_editar on public.asignaturas;
drop policy if exists asignaturas_admin_borrar on public.asignaturas;

create policy asignaturas_admin_crear on public.asignaturas
  for insert to authenticated
  with check ((select private.es_admin()));

create policy asignaturas_admin_editar on public.asignaturas
  for update to authenticated
  using ((select private.es_admin()))
  with check ((select private.es_admin()));

create policy asignaturas_admin_borrar on public.asignaturas
  for delete to authenticated
  using ((select private.es_admin()));

grant insert (nombre), update (nombre), delete
  on public.asignaturas
  to authenticated;

-- 4. Asignar y retirar asignaturas a los docentes.
drop policy if exists profesor_asignaturas_admin_crear on public.profesor_asignaturas;
drop policy if exists profesor_asignaturas_admin_borrar on public.profesor_asignaturas;

create policy profesor_asignaturas_admin_crear on public.profesor_asignaturas
  for insert to authenticated
  with check ((select private.es_admin()));

create policy profesor_asignaturas_admin_borrar on public.profesor_asignaturas
  for delete to authenticated
  using ((select private.es_admin()));

grant insert, delete on public.profesor_asignaturas to authenticated;

-- 5. Listado de usuarios con su correo (el correo vive en auth.users,
--    que la app no puede leer directamente).
create or replace function public.admin_listar_usuarios()
returns table (
  id uuid,
  nombre text,
  correo text,
  rol text,
  creado_en timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.es_admin() then
    raise exception 'Solo un administrador puede ver los usuarios.';
  end if;

  return query
  select p.id, p.nombre, u.email::text, p.rol, p.creado_en
  from public.perfiles p
  join auth.users u on u.id = p.id
  order by p.nombre;
end;
$$;

-- 6. Cambiar el rol de un usuario.
create or replace function public.admin_cambiar_rol(
  p_usuario uuid,
  p_rol text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.es_admin() then
    raise exception 'Solo un administrador puede cambiar roles.';
  end if;

  if p_usuario = auth.uid() then
    raise exception 'No puedes cambiar tu propio rol.';
  end if;

  if p_rol not in ('estudiante', 'profesor', 'administrador') then
    raise exception 'Rol no válido.';
  end if;

  -- El trigger comprobar_cambio_rol impide quitarle el rol a un
  -- profesor que aún tiene asignaturas.
  update public.perfiles
  set rol = p_rol
  where id = p_usuario;

  if not found then
    raise exception 'El usuario no existe.';
  end if;
end;
$$;

-- 7. Cifras generales para el tablero del administrador.
create or replace function public.admin_estadisticas()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.es_admin() then
    raise exception 'Solo un administrador puede ver las estadísticas.';
  end if;

  return jsonb_build_object(
    'estudiantes', (select count(*) from public.perfiles where rol = 'estudiante'),
    'profesores',  (select count(*) from public.perfiles where rol = 'profesor'),
    'asignaturas', (select count(*) from public.asignaturas),
    'reservas_mes', (
      select count(*) from public.reservas r
      where r.creada_en >= date_trunc('month', now())
    ),
    'realizadas_mes', (
      select count(*) from public.reservas r
      join public.horarios h on h.id = r.horario_id
      where r.estado = 'realizada'
        and h.inicio >= date_trunc('month', now())
    ),
    'canceladas_mes', (
      select count(*) from public.reservas r
      join public.horarios h on h.id = r.horario_id
      where r.estado = 'cancelada'
        and h.inicio >= date_trunc('month', now())
    )
  );
end;
$$;

revoke execute on function public.admin_listar_usuarios() from public, anon;
revoke execute on function public.admin_cambiar_rol(uuid, text) from public, anon;
revoke execute on function public.admin_estadisticas() from public, anon;

grant execute on function public.admin_listar_usuarios() to authenticated;
grant execute on function public.admin_cambiar_rol(uuid, text) to authenticated;
grant execute on function public.admin_estadisticas() to authenticated;

-- 8. Crear el PRIMER administrador (cambia el correo por el tuyo).
--    Los siguientes se pueden nombrar desde la app.
-- update public.perfiles
-- set rol = 'administrador'
-- where id = (select id from auth.users where email = 'TU_CORREO@uao.edu.co');