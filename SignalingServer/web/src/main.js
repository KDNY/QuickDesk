import { createApp } from 'vue'
import { createPinia } from 'pinia'
import ElementPlus from 'element-plus'
import 'element-plus/dist/index.css'
import * as ElementPlusIconsVue from '@element-plus/icons-vue'
import App from './App.vue'
import router from './router'
import i18n from './i18n'
import { isSuperAdmin } from './api/auth.js'

const app = createApp(App)
const pinia = createPinia()

for (const [key, component] of Object.entries(ElementPlusIconsVue)) {
  app.component(key, component)
}

// Plain admins look but don't change anything: v-if="$canEdit()" hides buttons.
app.config.globalProperties.$canEdit = isSuperAdmin

app.use(ElementPlus)
app.use(pinia)
app.use(router)
app.use(i18n)
app.mount('#app')
