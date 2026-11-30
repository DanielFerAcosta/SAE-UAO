import { Injectable, inject } from '@angular/core';
import { AuthService, Rol } from './auth.service';

export interface UsuarioAdmin {
  id: string;
  nombre: string;
  correo: string;
  rol: Rol;
  creado_en: string;
}

export interface AsignaturaAdmin {
  id: string;
  nombre: string;
}

export interface Estadisticas {
  estudiantes: number;
  profesores: number;
  asignaturas: number;
  reservas_mes: number;
  realizadas_mes: number;
  canceladas_mes: number;
}

export interface Asignacion {
  profesor_id: string;
  asignatura_id: string;
}

/**
 * Operaciones del administrador. La seguridad real está en la base de
 * datos (políticas y funciones que verifican private.es_admin()); aquí
 * solo llamamos y traducimos los errores.
 */
@Injectable({
  providedIn: 'root',
})
export class AdminService {
  private readonly auth = inject(AuthService);

  private get db() {
    return this.auth.supabase;
  }

  async estadisticas(): Promise<Estadisticas> {
    const { data, error } = await this.db.rpc('admin_estadisticas');

    if (error || !data) {
      throw new Error('No fue posible cargar las estadísticas.');
    }

    return data as Estadisticas;
  }

  async listarUsuarios(): Promise<UsuarioAdmin[]> {
    const { data, error } = await this.db.rpc('admin_listar_usuarios');

    if (error) {
      throw new Error('No fue posible cargar los usuarios.');
    }

    return (data ?? []) as UsuarioAdmin[];
  }

  async cambiarRol(usuarioId: string, rol: Rol): Promise<void> {
    const { error } = await this.db.rpc('admin_cambiar_rol', {
      p_usuario: usuarioId,
      p_rol: rol,
    });

    if (error) {
      // P0001 = mensaje escrito por nosotros con "raise exception".
      throw new Error(
        error.code === 'P0001'
          ? error.message
          : 'No fue posible cambiar el rol.',
      );
    }
  }

  async listarAsignaturas(): Promise<AsignaturaAdmin[]> {
    const { data, error } = await this.db
      .from('asignaturas')
      .select('id, nombre')
      .order('nombre');

    if (error) {
      throw new Error('No fue posible cargar las asignaturas.');
    }

    return data ?? [];
  }

  async crearAsignatura(nombre: string): Promise<void> {
    const { error } = await this.db
      .from('asignaturas')
      .insert({ nombre: nombre.trim() });

    if (error) {
      throw new Error(
        error.code === '23505'
          ? 'Ya existe una asignatura con ese nombre.'
          : 'No fue posible crear la asignatura.',
      );
    }
  }

  async eliminarAsignatura(id: string): Promise<void> {
    const { error } = await this.db
      .from('asignaturas')
      .delete()
      .eq('id', id);

    if (error) {
      throw new Error(
        error.code === '23503'
          ? 'No se puede borrar: la asignatura tiene docentes asignados.'
          : 'No fue posible borrar la asignatura.',
      );
    }
  }

  async listarAsignaciones(): Promise<Asignacion[]> {
    const { data, error } = await this.db
      .from('profesor_asignaturas')
      .select('profesor_id, asignatura_id');

    if (error) {
      throw new Error('No fue posible cargar las asignaciones.');
    }

    return data ?? [];
  }

  async asignar(profesorId: string, asignaturaId: string): Promise<void> {
    const { error } = await this.db
      .from('profesor_asignaturas')
      .insert({
        profesor_id: profesorId,
        asignatura_id: asignaturaId,
      });

    if (error) {
      throw new Error('No fue posible asignar la asignatura.');
    }
  }

  async retirar(profesorId: string, asignaturaId: string): Promise<void> {
    const { error } = await this.db
      .from('profesor_asignaturas')
      .delete()
      .eq('profesor_id', profesorId)
      .eq('asignatura_id', asignaturaId);

    if (error) {
      throw new Error(
        error.code === '23503'
          ? 'No se puede retirar: el docente ya publicó horarios de esa asignatura.'
          : 'No fue posible retirar la asignatura.',
      );
    }
  }
}