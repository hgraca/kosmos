import { defineConfig } from 'astro/config';
import tailwindcss from '@tailwindcss/vite';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { findDesignSystem } from './scripts/design-system.mjs';

// One specifier for the shared design system, so its stylesheets are imported in
// place rather than copied into this app.
const designSystem = findDesignSystem(dirname(fileURLToPath(import.meta.url)));
const domain = process.env.PLATFORM_DOMAIN || 'talos-cloud.local';

export default defineConfig({
  output: 'static',
  site: `https://${domain}`,
  vite: {
    plugins: [tailwindcss()],
    resolve: {
      alias: designSystem ? { '@design-system': designSystem } : {},
    },
  },
});
