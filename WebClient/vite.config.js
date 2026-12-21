import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'
import { resolve } from 'path'

// Two pages: the Vue app and the plain-JS session page. Everything they load,
// @noble/* included, is bundled, so no other site can change their code.
export default defineConfig({
  plugins: [vue()],
  // Without this vue-i18n builds its texts with eval, which the site's
  // Content-Security-Policy refuses.
  define: { __INTLIFY_JIT_COMPILATION__: true },
  base: './',
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    rollupOptions: {
      input: ['index.html', 'remote.html'].map(page => resolve(__dirname, page)),
    },
  },
  resolve: {
    alias: {
      '@': resolve(__dirname, 'src'),
    },
  },
})
