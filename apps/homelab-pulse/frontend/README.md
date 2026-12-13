# HomeLab Pulse dashboard

Angular PWA for the public HomeLab Pulse REST and SignalR endpoints.

## Local development

Run the .NET receiver on loopback port 5080 and configure an approved synthetic node using the [backend instructions](../backend/README.md). From this directory, run `npm ci` and `npm start`. The development server forwards the public `/api` and `/hubs` routes to the backend.

Run `npm test -- --watch=false`, `npm run check:format`, and `npm run build` before publishing changes. The production output is in `dist/pulse-dashboard/browser`.

## Public data

The dashboard reads the public overview, machine, service, fleet history and application history endpoints. It applies newer overview revisions from REST and SignalR and resynchronizes after reconnect. Polling keeps REST data available when the live transport is interrupted. The service worker caches the application shell and assets. API and hub traffic remains network-only.

Each machine's page also lists the services that machine hosts, from the same service endpoint. The Pipelines page (`/pipelines`) reads `/api/v1/pipelines.json` and the hub event `PipelinesUpdated` and shows, per pipeline, the last seven days of runs, the success rate and durations, what went live, and a running pipeline with its jobs and a clock that counts from the receiver's `generatedAt`. Polling keeps it current when the hub is down. Missing measurements display an em dash, and the interface marks stale readings. The Engineering page links to documented practices and reports the absence of verified operational outcomes.

Every page load reports itself once to `/api/v1/visits`. The header and a "Recent visitors" panel read `/api/v1/visitors.json` after that and then every minute. The panel is to the right of the page at 1360 px and wider, and below it on a narrower screen. Opening the page with `?me` marks the browser as the owner's, and `?me=off` removes the mark. The mark is kept in `localStorage` under `pulse.owner`, and the parameter is removed from the address before the app starts.

Deploy under the same origin as the public REST and SignalR routes. The private ingest route stays on WireGuard.
