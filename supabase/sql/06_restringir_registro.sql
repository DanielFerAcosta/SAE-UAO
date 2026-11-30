-- =====================================================================
-- 06 · Registro solo con correo institucional
-- Quita la excepción de la cuenta de prueba: desde ahora solo se pueden
-- crear cuentas con correo @uao.edu.co.
-- Las cuentas que ya existen no se ven afectadas (el hook solo actúa
-- al registrar usuarios nuevos).
-- Ejecutar completo en Supabase → SQL Editor.
-- =====================================================================

create or replace function public.validar_correo_institucional(evento jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  correo text;
begin
  correo := lower(
    btrim(coalesce(evento -> 'user' ->> 'email', ''))
  );

  -- Solo el dominio institucional exacto (no subdominios ni otros).
  if correo ~ '^[^@[:space:]]+@uao[.]edu[.]co$' then
    return '{}'::jsonb;
  end if;

  return jsonb_build_object(
    'error',
    jsonb_build_object(
      'http_code', 403,
      'message', 'Solo se permiten correos institucionales @uao.edu.co.'
    )
  );
end;
$$;

-- Solo Supabase Auth puede ejecutar el hook.
revoke execute on function public.validar_correo_institucional(jsonb)
  from public, anon, authenticated;

grant execute on function public.validar_correo_institucional(jsonb)
  to supabase_auth_admin;