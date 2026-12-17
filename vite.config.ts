import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
// GitHub Pages sirve bajo /<repositorio>/; el workflow define VITE_BASE=/cd-poker/. En local queda '/'.
export default defineConfig({ base: process.env.VITE_BASE || '/', plugins: [react()] });
