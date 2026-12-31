import { inject } from '@angular/core';
import { CanActivateFn, Router, Routes } from '@angular/router';
import { ChatStoreService } from './core/services/chat-store.service';
import { ChatApiService } from './core/services/chat-api.service';

const authGuard: CanActivateFn = async () => {
  const store = inject(ChatStoreService);
  const router = inject(Router);
  await store.ensureSessionReady();
  if (store.isAuthenticated()) {
    return true;
  }
  return router.createUrlTree(['/setup']);
};

const guestGuard: CanActivateFn = async () => {
  const store = inject(ChatStoreService);
  const router = inject(Router);
  await store.ensureSessionReady();
  if (!store.isAuthenticated()) {
    return true;
  }
  return router.createUrlTree(['/chats']);
};

const analyticsGuard: CanActivateFn = async () => {
  const store = inject(ChatStoreService);
  const router = inject(Router);
  const api = inject(ChatApiService);
  await store.ensureSessionReady();
  if (!store.isAuthenticated()) return router.createUrlTree(['/chats']);
  try {
    const user = await api.getSessionUser();
    return user === store.currentUser() && api.analyticsAccess()
      ? true
      : router.createUrlTree(['/chats']);
  } catch {
    return router.createUrlTree(['/chats']);
  }
};

export const routes: Routes = [
  {
    path: '',
    pathMatch: 'full',
    redirectTo: 'chats'
  },
  {
    path: 'setup/verify',
    canActivate: [guestGuard],
    loadComponent: () =>
      import('./features/setup/setup-verify.component').then((m) => m.SetupVerifyComponent)
  },
  {
    path: 'setup',
    canActivate: [guestGuard],
    loadComponent: () =>
      import('./features/setup/setup.component').then((m) => m.SetupComponent)
  },
  {
    path: 'analytics',
    canActivate: [analyticsGuard],
    loadComponent: () =>
      import('./features/analytics/analytics-dashboard.component').then((m) => m.AnalyticsDashboardComponent)
  },
  {
    path: 'chats',
    canActivate: [authGuard],
    loadComponent: () =>
      import('./features/chat/chat-shell.component').then((m) => m.ChatShellComponent)
  },
  {
    path: '**',
    redirectTo: 'chats'
  }
];
