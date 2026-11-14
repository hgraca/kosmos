# Built and served by the cluster: node compiles the site, nginx serves it.
FROM node:22-alpine AS build
WORKDIR /site
COPY site/package.json site/package-lock.json ./
RUN npm ci
COPY site/ ./
RUN npm run build

FROM nginx:1.27-alpine
COPY --from=build /site/dist /usr/share/nginx/html
# The admin UI calls the API on another host, so a permissive CORS-free static
# server is enough; no runtime configuration is needed.
EXPOSE 8080
RUN sed -i 's/listen\s*80;/listen 8080;/' /etc/nginx/conf.d/default.conf
