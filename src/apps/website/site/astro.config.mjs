import { defineConfig } from 'astro/config';

// The site is served behind Traefik; nothing here depends on the origin, so a
// plain static build is enough.
export default defineConfig({
  output: 'static',
  site: 'https://kosmos.local',
});
