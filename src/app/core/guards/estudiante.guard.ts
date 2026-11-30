import { inject } from '@angular/core';
import { CanActivateFn, Router } from '@angular/router';
import { AuthService, rutaPorRol } from '../services/auth.service';

export const estudianteGuard: CanActivateFn = async () => {
  const auth = inject(AuthService);
  const router = inject(Router);

  try {
    const perfil = await auth.obtenerPerfil();

    if (perfil.rol === 'estudiante') {
      return true;
    }

    return router.createUrlTree([rutaPorRol(perfil.rol)]);
  } catch {
    return router.createUrlTree(['/login']);
  }
};