import { defineConfig } from 'astro/config';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { findDesignSystem } from './scripts/design-system.mjs';

// The site is served behind Traefik; nothing here depends on the origin, so a
// plain static build is enough. The one specifier for the shared design system
// lets its token stylesheet be imported in place rather than copied in.
const designSystem = findDesignSystem(dirname(fileURLToPath(import.meta.url)));

export default defineConfig({
  output: 'static',
  site: 'https://talos-cloud.local',
  vite: {
    resolve: {
      alias: designSystem ? { '@design-system': designSystem } : {},
    },
  },
});
