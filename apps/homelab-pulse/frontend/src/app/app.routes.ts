import { Routes } from '@angular/router';

export const routes: Routes = [
  {
    path: '',
    pathMatch: 'full',
    title: 'Overview · HomeLab Pulse',
    loadComponent: () => import('./overview/overview').then((m) => m.OverviewPage),
  },
  {
    path: 'machines',
    title: 'Machines · HomeLab Pulse',
    loadComponent: () => import('./dashboard/machines').then((m) => m.MachinesPage),
  },
  {
    path: 'machines/:alias',
    title: 'Machine · HomeLab Pulse',
    loadComponent: () => import('./dashboard/machine-detail').then((m) => m.MachineDetailPage),
  },
  {
    path: 'sites',
    loadComponent: () => import('./sites/sites-shell').then((m) => m.SitesShell),
    children: [
      {
        path: '',
        pathMatch: 'full',
        title: 'Sites · HomeLab Pulse',
        loadComponent: () => import('./sites/sites-page').then((m) => m.SitesPage),
      },
      {
        path: ':alias',
        title: 'Site · HomeLab Pulse',
        loadComponent: () => import('./sites/site-page').then((m) => m.SitePage),
      },
    ],
  },
  {
    path: 'services',
    title: 'Services · HomeLab Pulse',
    loadComponent: () => import('./dashboard/services').then((m) => m.ServicesPage),
  },
  {
    path: 'pipelines',
    title: 'Pipelines · HomeLab Pulse',
    loadComponent: () => import('./dashboard/pipelines').then((m) => m.PipelinesPage),
  },
  {
    path: 'engineering',
    title: 'Engineering · HomeLab Pulse',
    loadComponent: () => import('./dashboard/engineering').then((m) => m.EngineeringPage),
  },
  { path: '**', redirectTo: '' },
];
