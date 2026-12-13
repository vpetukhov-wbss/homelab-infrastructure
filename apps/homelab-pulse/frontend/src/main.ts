import { bootstrapApplication } from '@angular/platform-browser';
import { appConfig } from './app/app.config';
import { App } from './app/app';
import { applyOwnerMark, browserStorage } from './app/pulse/visitors';

applyOwnerMark(window.location, window.history, browserStorage());
bootstrapApplication(App, appConfig).catch((err) => console.error(err));
