import tailwind from '@tailwindcss/postcss'
import { defineConfig } from 'vite'

export default defineConfig({
  css: { postcss: { plugins: [tailwind()] } },
  define: { 'process.env.NODE_ENV': '"production"' },
  build: {
    target: 'safari18',
    rolldownOptions: {
      onwarn(warning, warn) {
        // All modules in this bundle run in the client, including React's client-only entries.
        if (warning.code !== 'MODULE_LEVEL_DIRECTIVE') warn(warning)
      },
    },
    license: { fileName: 'licenses.md' },
    lib: {
      entry: 'thread.tsx',
      name: 'PicoChat',
      formats: ['iife'],
      fileName: () => 'chat.js',
      cssFileName: 'chat',
    },
  },
})
