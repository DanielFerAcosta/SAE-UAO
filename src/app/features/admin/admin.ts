import {
  Component,
  OnInit,
  computed,
  inject,
  signal,
} from '@angular/core';

import {
  FormControl,
  ReactiveFormsModule,
  Validators,
} from '@angular/forms';

import { Router, RouterLink } from '@angular/router';

import {
  AuthService,
  Perfil,
  Rol,
} from '../../core/services/auth.service';

import {
  AdminService,
  Asignacion,
  AsignaturaAdmin,
  Estadisticas,
  UsuarioAdmin,
} from '../../core/services/admin.service';

type Pestana = 'usuarios' | 'asignaturas' | 'docentes';

@Component({
  selector: 'app-admin',
  standalone: true,
  imports: [ReactiveFormsModule, RouterLink],
  templateUrl: './admin.html',
  styleUrl: './admin.scss',
})
export class Admin implements OnInit {
  private readonly auth = inject(AuthService);
  private readonly adminService = inject(AdminService);
  private readonly router = inject(Router);

  readonly perfil = signal<Perfil | null>(null);
  readonly estadisticas = signal<Estadisticas | null>(null);
  readonly usuarios = signal<UsuarioAdmin[]>([]);
  readonly asignaturas = signal<AsignaturaAdmin[]>([]);
  readonly asignaciones = signal<Asignacion[]>([]);

  readonly pestana = signal<Pestana>('usuarios');
  readonly busqueda = signal('');
  readonly profesorSeleccionado = signal('');

  readonly cargando = signal(true);
  readonly procesando = signal(false);
  readonly error = signal('');
  readonly mensaje = signal('');

  readonly roles: { valor: Rol; etiqueta: string }[] = [
    { valor: 'estudiante', etiqueta: 'Estudiante' },
    { valor: 'profesor', etiqueta: 'Profesor' },
    { valor: 'administrador', etiqueta: 'Administrador' },
  ];

  readonly nuevaAsignatura = new FormControl('', {
    nonNullable: true,
    validators: [Validators.required, Validators.maxLength(120)],
  });

  // Usuarios filtrados por nombre o correo.
  readonly usuariosFiltrados = computed(() => {
    const texto = this.busqueda().trim().toLowerCase();

    if (!texto) {
      return this.usuarios();
    }

    return this.usuarios().filter(
      (usuario) =>
        usuario.nombre.toLowerCase().includes(texto) ||
        usuario.correo.toLowerCase().includes(texto),
    );
  });

  readonly profesores = computed(() =>
    this.usuarios().filter((usuario) => usuario.rol === 'profesor'),
  );

  // Ids de las asignaturas del profesor elegido en la pestaña Docentes.
  readonly asignadasAlProfesor = computed(() => {
    const profesorId = this.profesorSeleccionado();

    return new Set(
      this.asignaciones()
        .filter((a) => a.profesor_id === profesorId)
        .map((a) => a.asignatura_id),
    );
  });

  async ngOnInit(): Promise<void> {
    try {
      this.perfil.set(await this.auth.obtenerPerfil());
      await this.cargarTodo();
    } catch (error: unknown) {
      this.mostrarError(error);
    } finally {
      this.cargando.set(false);
    }
  }

  private mostrarError(error: unknown): void {
    this.error.set(
      error instanceof Error
        ? error.message
        : 'Ocurrió un error. Intenta nuevamente.',
    );
  }

  private limpiarAvisos(): void {
    this.error.set('');
    this.mensaje.set('');
  }

  // Promise.all hace las cuatro consultas al mismo tiempo.
  async cargarTodo(): Promise<void> {
    const [estadisticas, usuarios, asignaturas, asignaciones] =
      await Promise.all([
        this.adminService.estadisticas(),
        this.adminService.listarUsuarios(),
        this.adminService.listarAsignaturas(),
        this.adminService.listarAsignaciones(),
      ]);

    this.estadisticas.set(estadisticas);
    this.usuarios.set(usuarios);
    this.asignaturas.set(asignaturas);
    this.asignaciones.set(asignaciones);
  }

  cambiarPestana(pestana: Pestana): void {
    this.pestana.set(pestana);
    this.limpiarAvisos();
  }

  esYoMismo(usuario: UsuarioAdmin): boolean {
    return usuario.id === this.perfil()?.id;
  }

  async cambiarRol(
    usuario: UsuarioAdmin,
    selector: HTMLSelectElement,
  ): Promise<void> {
    const nuevoRol = selector.value as Rol;

    if (this.procesando() || nuevoRol === usuario.rol) {
      return;
    }

    this.procesando.set(true);
    this.limpiarAvisos();

    try {
      await this.adminService.cambiarRol(usuario.id, nuevoRol);
      await this.cargarTodo();
      this.mensaje.set(`${usuario.nombre} ahora es ${nuevoRol}.`);
    } catch (error: unknown) {
      this.mostrarError(error);
      // Si falló, el selector vuelve a mostrar el rol que tenía.
      selector.value = usuario.rol;
    } finally {
      this.procesando.set(false);
    }
  }

  async crearAsignatura(): Promise<void> {
    const nombre = this.nuevaAsignatura.value.trim();

    if (this.procesando() || !nombre) {
      return;
    }

    this.procesando.set(true);
    this.limpiarAvisos();

    try {
      await this.adminService.crearAsignatura(nombre);
      this.nuevaAsignatura.reset('');
      await this.cargarTodo();
      this.mensaje.set(`Asignatura "${nombre}" creada.`);
    } catch (error: unknown) {
      this.mostrarError(error);
    } finally {
      this.procesando.set(false);
    }
  }

  docentesDe(asignaturaId: string): number {
    return this.asignaciones().filter(
      (a) => a.asignatura_id === asignaturaId,
    ).length;
  }

  async eliminarAsignatura(asignatura: AsignaturaAdmin): Promise<void> {
    if (
      this.procesando() ||
      !window.confirm(`¿Borrar la asignatura "${asignatura.nombre}"?`)
    ) {
      return;
    }

    this.procesando.set(true);
    this.limpiarAvisos();

    try {
      await this.adminService.eliminarAsignatura(asignatura.id);
      await this.cargarTodo();
      this.mensaje.set('Asignatura borrada.');
    } catch (error: unknown) {
      this.mostrarError(error);
    } finally {
      this.procesando.set(false);
    }
  }

  async alternarAsignacion(
    asignatura: AsignaturaAdmin,
    casilla: HTMLInputElement,
  ): Promise<void> {
    const profesorId = this.profesorSeleccionado();
    const asignar = casilla.checked;

    if (this.procesando() || !profesorId) {
      casilla.checked = !asignar;
      return;
    }

    this.procesando.set(true);
    this.limpiarAvisos();

    try {
      if (asignar) {
        await this.adminService.asignar(profesorId, asignatura.id);
      } else {
        await this.adminService.retirar(profesorId, asignatura.id);
      }

      this.asignaciones.set(await this.adminService.listarAsignaciones());
    } catch (error: unknown) {
      this.mostrarError(error);
      // Si falló, la casilla vuelve a su estado anterior.
      casilla.checked = !asignar;
    } finally {
      this.procesando.set(false);
    }
  }

  async cerrarSesion(): Promise<void> {
    await this.auth.cerrarSesion();
    await this.router.navigateByUrl('/login');
  }
}