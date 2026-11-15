# Built and served by the cluster: node compiles the site, nginx serves it.
FROM node:24-alpine AS build
WORKDIR /site
COPY site/package.json site/package-lock.json ./
RUN npm ci
COPY site/ ./
RUN npm run build

FROM nginx:1.28.3-alpine
COPY --from=build /site/dist /usr/share/nginx/html
# public/admin ships the CMS template that every user site is seeded from; the
# platform's own site has no repository behind it, so publishing it here would be
# a door to nothing.
RUN rm -rf /usr/share/nginx/html/admin
# The admin UI calls the API on another host, so a permissive CORS-free static
# server is enough; no runtime configuration is needed.
EXPOSE 8080
RUN sed -i 's/listen\s*80;/listen 8080;/' /etc/nginx/conf.d/default.conf
