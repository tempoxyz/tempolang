import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import { zyzz } from 'zyzz/vite'

export default defineConfig({
  plugins: [react(), zyzz()],
  ssr: { noExternal: ['@tempoxyz/ds', 'zyzz'] },
  server: { proxy: { '/events': 'http://127.0.0.1:18793' } },
})
