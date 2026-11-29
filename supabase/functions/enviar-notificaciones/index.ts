import { createClient } from 'npm:@supabase/supabase-js@2';

interface Notificacion {
  id: string;
  tipo: 'reserva_confirmada' | 'reserva_cancelada' | 'recordatorio';
  correo: string;
  destinatario_nombre: string;
  es_profesor: boolean;
  estudiante_nombre: string;
  profesor_nombre: string;
  asignatura_nombre: string;
  inicio: string;
  fin: string;
  tema: string | null;
}

interface Correo {
  asunto: string;
  html: string;
  texto: string;
}

// SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY las pone Supabase solo.
// Las demás las creas como "secrets".
const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_ROLE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const RESEND_API_KEY = Deno.env.get('RESEND_API_KEY') ?? '';
const CRON_SECRET = Deno.env.get('CRON_SECRET') ?? '';
const REMITENTE =
  Deno.env.get('CORREO_REMITENTE') ?? 'SAE UAO <onboarding@resend.dev>';
const APP_URL = Deno.env.get('APP_URL') ?? '';

const supabase = createClient(SUPABASE_URL, SERVICE_ROLE_KEY);

const esperar = (ms: number) =>
  new Promise((resolve) => setTimeout(resolve, ms));

function escaparHtml(texto: string): string {
  return texto
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
}

function fechaLarga(iso: string): string {
  return new Intl.DateTimeFormat('es-CO', {
    timeZone: 'America/Bogota',
    weekday: 'long',
    day: 'numeric',
    month: 'long',
    year: 'numeric',
  }).format(new Date(iso));
}

function hora(iso: string): string {
  return new Intl.DateTimeFormat('es-CO', {
    timeZone: 'America/Bogota',
    hour: '2-digit',
    minute: '2-digit',
    hour12: true,
  }).format(new Date(iso));
}

function armarCorreo(n: Notificacion): Correo {
  const otraPersona = n.es_profesor
    ? `el estudiante ${n.estudiante_nombre}`
    : `el profesor ${n.profesor_nombre}`;

  const cuando =
    `${fechaLarga(n.inicio)}, de ${hora(n.inicio)} a ${hora(n.fin)} (hora de Colombia)`;

  let asunto: string;
  let intro: string;

  switch (n.tipo) {
    case 'reserva_confirmada':
      asunto = `Asesoría confirmada: ${n.asignatura_nombre}`;
      intro = n.es_profesor
        ? `${n.estudiante_nombre} reservó una asesoría contigo.`
        : `Tu asesoría con ${n.profesor_nombre} quedó confirmada.`;
      break;
    case 'reserva_cancelada':
      asunto = `Asesoría cancelada: ${n.asignatura_nombre}`;
      intro = `Se canceló la asesoría con ${otraPersona}.`;
      break;
    case 'recordatorio':
      asunto = `Recordatorio: asesoría de ${n.asignatura_nombre}`;
      intro = `Te recordamos tu asesoría con ${otraPersona}.`;
      break;
  }

  const filas: [string, string][] = [
    ['Asignatura', n.asignatura_nombre],
    ['Fecha', cuando],
    ['Tema', n.tema ?? 'Sin tema registrado'],
  ];

  const texto = [
    `Hola, ${n.destinatario_nombre}:`,
    '',
    intro,
    '',
    ...filas.map(([campo, valor]) => `${campo}: ${valor}`),
    '',
    APP_URL ? `Revisa tus reservas en ${APP_URL}` : '',
    'SAE UAO · Sistema de Asesorías Estudiantiles',
  ].join('\n');

  const html = `
    <div style="font-family: Arial, sans-serif; max-width: 520px; color: #292929">
      <h2 style="color: #e00000; margin-bottom: 4px">SAE UAO</h2>
      <p>Hola, ${escaparHtml(n.destinatario_nombre)}:</p>
      <p>${escaparHtml(intro)}</p>
      <table style="border-collapse: collapse; width: 100%">
        ${filas
          .map(
            ([campo, valor]) => `
          <tr>
            <td style="padding: 6px 0; color: #777; width: 110px">${campo}</td>
            <td style="padding: 6px 0"><strong>${escaparHtml(valor)}</strong></td>
          </tr>`,
          )
          .join('')}
      </table>
      ${
        APP_URL
          ? `<p><a href="${APP_URL}" style="color: #e00000">Ver mis reservas</a></p>`
          : ''
      }
      <p style="color: #999; font-size: 12px">
        Sistema de Asesorías Estudiantiles · Universidad Autónoma de Occidente
      </p>
    </div>`;

  return { asunto, html, texto };
}

async function enviarCorreo(para: string, correo: Correo): Promise<void> {
  const respuesta = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${RESEND_API_KEY}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      from: REMITENTE,
      to: [para],
      subject: correo.asunto,
      html: correo.html,
      text: correo.texto,
    }),
  });

  if (!respuesta.ok) {
    throw new Error(`Resend ${respuesta.status}: ${await respuesta.text()}`);
  }
}

Deno.serve(async (req) => {
  // La función es pública en internet: solo responde a quien sabe el secreto.
  if (!CRON_SECRET || req.headers.get('Authorization') !== `Bearer ${CRON_SECRET}`) {
    return new Response('No autorizado', { status: 401 });
  }

  if (!RESEND_API_KEY) {
    return new Response('Falta el secreto RESEND_API_KEY', { status: 500 });
  }

  const { data: recordatorios, error: errorRecordatorios } =
    await supabase.rpc('preparar_recordatorios');

  if (errorRecordatorios) {
    return new Response(errorRecordatorios.message, { status: 500 });
  }

  const { data, error } = await supabase.rpc('tomar_notificaciones', {
    p_limite: 20,
  });

  if (error) {
    return new Response(error.message, { status: 500 });
  }

  let enviadas = 0;
  let fallidas = 0;

  for (const notificacion of (data ?? []) as Notificacion[]) {
    try {
      await enviarCorreo(notificacion.correo, armarCorreo(notificacion));
      await supabase.rpc('marcar_notificacion', {
        p_id: notificacion.id,
        p_enviada: true,
      });
      enviadas++;
    } catch (e) {
      await supabase.rpc('marcar_notificacion', {
        p_id: notificacion.id,
        p_enviada: false,
        p_error: e instanceof Error ? e.message : String(e),
      });
      fallidas++;
    }

    // El plan gratuito de Resend permite pocas peticiones por segundo.
    await esperar(600);
  }

  return Response.json({ recordatorios, enviadas, fallidas });
});