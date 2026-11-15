import { defineConfig } from 'astro/config';
import tailwindcss from '@tailwindcss/vite';

// Static build: nothing here depends on the origin.
export default defineConfig({
  output: 'static',
  site: 'https://kosmos.local',
  vite: { plugins: [tailwindcss()] },
});
