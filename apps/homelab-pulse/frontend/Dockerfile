FROM node:24.22.3-slim AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
RUN npm run build

FROM nginx:1.30.8-alpine@sha256:8eb04fe3b385090e9aa02961f77398ad09b6bf33ab07f6669a5bb7acce22c0d3
# Readable by uid 101 whatever umask the checkout used.
COPY --chmod=0644 nginx.conf /etc/nginx/nginx.conf
COPY --chmod=0644 security-headers.conf /etc/nginx/security-headers.conf
COPY --from=build /app/dist/pulse-dashboard/browser /usr/share/nginx/html
USER 101
EXPOSE 8080
