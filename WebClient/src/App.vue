<template>
  <SignIn v-if="!authState.isLoggedIn" :notice="endedNotice" @success="onLoginSuccess" />
  <div v-else class="app-layout">
    <!-- Sidebar -->
    <nav class="nav-sidebar">
      <button type="button" class="nav-header" @click="onUserAreaClick" :aria-expanded="showUserMenu">
        <img class="nav-logo" src="/images/logo.png" alt="" width="36" height="36" />
        <div class="user-info">
          <div class="user-name">DialPOS Support</div>
          <div class="user-sub">{{ authState.userInfo?.username }}</div>
        </div>
      </button>

      <div class="nav-items">
        <router-link v-for="item in navItems" :key="item.path" :to="item.path" class="nav-item" active-class="active">
          <span class="nav-icon">{{ item.icon }}</span>
          <span>{{ $t(item.label) }}</span>
        </router-link>
      </div>

      <div class="nav-footer">
        <LangSelect />
      </div>
    </nav>

    <!-- Content -->
    <main class="content-area">
      <router-view />
    </main>

    <!-- User Menu -->
    <div v-if="showUserMenu" class="user-menu-overlay" @click="showUserMenu = false">
      <div class="user-menu" :style="userMenuStyle" @click.stop>
        <router-link to="/account" class="menu-item" @click="showUserMenu = false">
          <span>⚙️</span> {{ $t('account.title') }}
        </router-link>
        <button type="button" class="menu-item danger" @click="onLogout">
          <span>🚪</span> {{ $t('user.logout') }}
        </button>
      </div>
    </div>

    <!-- Toast -->
    <div v-if="toast.visible" :class="['toast', toast.type]" role="status">{{ toast.message }}</div>
  </div>
</template>

<script setup>
import { ref, provide, onMounted } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'
import SignIn from './components/SignIn.vue'
import LangSelect from './components/LangSelect.vue'
import { userApi } from '../js/api/user-api.js'
import { userSync } from './api/userSync'
import { authState, updateAuthState } from './store/auth'

const { t, te } = useI18n()
const router = useRouter()

const endedNotice = ref('') // why the last session ended
const showUserMenu = ref(false)
const userMenuStyle = ref({})
const toast = ref({ visible: false, message: '', type: 'info' })
let toastTimer = null

const navItems = [
  { path: '/devices', icon: '🖥️', label: 'nav.devices' },
  { path: '/remote', icon: '🔗', label: 'nav.remote' },
  { path: '/recordings', icon: '🎬', label: 'nav.recordings' },
  { path: '/account', icon: '👤', label: 'nav.account' },
  { path: '/settings', icon: '⚙️', label: 'nav.settings' },
  { path: '/about', icon: 'ℹ️', label: 'nav.about' },
]

function onUserAreaClick(e) {
  const rect = e.currentTarget.getBoundingClientRect()
  userMenuStyle.value = { '--user-menu-left': rect.right + 4 + 'px', '--user-menu-top': rect.top + 'px' }
  showUserMenu.value = true
}

function onLoginSuccess() {
  endedNotice.value = ''
  updateAuthState()
  // Start real-time device/favorite sync
  userSync.start()
}

async function onLogout() {
  showUserMenu.value = false
  // Stop sync first so we don't race the WebSocket against token clearing
  userSync.stop()
  await userApi.logout()
  sessionStorage.clear() // access codes of the devices opened here
  updateAuthState()
  router.push('/')
}

async function restoreSession() {
  // Session-ended callback (§2.15 T10): second 401 after refresh, refresh
  // token rejected, or web sign-in turned off → back to the sign-in page.
  userApi.onSessionEnded((code) => {
    userSync.stop()
    showUserMenu.value = false
    endedNotice.value = te(`errors.${code}`) ? t(`errors.${code}`) : t('user.sessionExpired')
    updateAuthState()
  })

  if (!userApi.isLoggedIn()) return
  userApi.scheduleProactiveRefresh()
  const r = await userApi.fetchMe()
  if (r.ok && r.data) {
    localStorage.setItem('quickdesk_user_info', JSON.stringify({
      id: r.data.id, username: r.data.username, phone: r.data.phone, email: r.data.email,
    }))
    updateAuthState()
    userSync.start()
  } else {
    // fetchMe already called _sessionEnded() on terminal 401.
    updateAuthState()
  }
}

function showToast(message, type = 'info') {
  toast.value = { visible: true, message, type }
  clearTimeout(toastTimer)
  toastTimer = setTimeout(() => { toast.value.visible = false }, 3000)
}

provide('showToast', showToast)
provide('authState', authState)

onMounted(restoreSession)
</script>

<style>
* { margin: 0; padding: 0; box-sizing: border-box; }
button, input, select { font-family: inherit; }

/* The colors of the download page: navy ink and teal. */
:root {
  color-scheme: light;
  --bg-primary: #f5f9fa;
  --bg-card: #fff;
  --bg-input: #fff;
  --accent: #007d77;
  --accent-soft: rgba(0,125,119,0.1);
  --hover: rgba(7,30,50,0.06);
  --text-primary: #071e32;
  --text-secondary: #4a6072;
  --text-disabled: #7b8e9c;
  --success: #1e7d32;
  --warning: #8a5800;
  --error: #b3261e;
  --border: #d3e0e4;
  --radius: 8px;
  --nav-width: 220px;
  --nav-bg: #fff;
}

:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }

body {
  font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif;
  background: var(--bg-primary);
  color: var(--text-primary);
  height: 100dvh;
  overflow: hidden;
}

a { text-decoration: none; color: inherit; }

.app-layout {
  display: flex;
  height: 100dvh;
  overflow: hidden;
}

/* Sidebar */
.nav-sidebar {
  width: var(--nav-width);
  background: var(--nav-bg);
  border-right: 1px solid var(--border);
  display: flex;
  flex-direction: column;
  flex-shrink: 0;
}

.nav-header {
  width: 100%; background: transparent; color: inherit; font: inherit;
  text-align: start; border: 0; cursor: pointer;
  padding: 20px 16px;
  border-bottom: 1px solid var(--border);
  display: flex;
  align-items: center;
  gap: 10px;
}

.nav-logo { flex-shrink: 0; border-radius: 8px; }

.nav-header:focus-visible { outline: 2px solid var(--accent); outline-offset: -2px; }

.user-info { flex: 1; min-width: 0; }
.user-name { font-size: 14px; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.user-sub { font-size: 12px; color: var(--text-secondary); }

.nav-items { flex: 1; padding: 8px 0; }

.nav-item {
  display: flex; align-items: center; gap: 12px;
  padding: 12px 20px;
  font-size: 14px; color: var(--text-secondary);
  transition: all 0.15s;
  border-left: 3px solid transparent;
  cursor: pointer;
}

.nav-item:hover { background: var(--hover); color: var(--text-primary); }
.nav-item.active { background: var(--accent-soft); color: var(--accent); border-left-color: var(--accent); }
.nav-icon { font-size: 18px; width: 24px; text-align: center; flex-shrink: 0; }

.nav-footer { padding: 12px 16px; border-top: 1px solid var(--border); }

.lang-select {
  width: 100%; padding: 4px 8px; font-size: 13px;
  background: var(--bg-card); color: var(--text-secondary);
  border: 1px solid var(--border); border-radius: 6px;
  outline: none; cursor: pointer;
}

/* Content */
.content-area { flex: 1; overflow-y: auto; padding: 32px 40px; }

/* User menu */
.user-menu-overlay { position: fixed; inset: 0; z-index: 200; }
.user-menu {
  position: fixed; z-index: 201;
  left: var(--user-menu-left); top: var(--user-menu-top);
  background: var(--bg-card); border: 1px solid var(--border);
  border-radius: 8px; padding: 4px; min-width: 160px;
  box-shadow: 0 4px 12px rgba(7,30,50,0.18);
}
.menu-item {
  display: flex; align-items: center; gap: 8px;
  padding: 10px 16px; font-size: 13px; cursor: pointer;
  border-radius: 6px; transition: background 0.15s;
  color: var(--text-primary);
  width: 100%; border: 0; background: none; font-family: inherit; text-align: start;
}
.menu-item:hover { background: var(--hover); }
.menu-item.danger { color: var(--error); }
.menu-item.danger:hover { background: rgba(179,38,30,0.1); }

/* Toast */
.toast {
  position: fixed; bottom: 24px; left: 50%;
  transform: translateX(-50%);
  padding: 10px 24px; border-radius: var(--radius);
  font-size: 14px; z-index: 10000; pointer-events: none;
  animation: slideUp 0.3s ease;
}
.toast.success { background: var(--success); color: white; }
.toast.error { background: var(--error); color: white; }
.toast.info { background: var(--bg-card); color: var(--text-primary); border: 1px solid var(--border); }

@keyframes slideUp {
  from { transform: translateX(-50%) translateY(20px); opacity: 0; }
  to { transform: translateX(-50%) translateY(0); opacity: 1; }
}

/* Shared card styles */
.card {
  background: var(--bg-card); border: 1px solid var(--border);
  border-radius: 12px; padding: 24px; margin-bottom: 20px;
}
.card-title { font-size: 16px; font-weight: 600; margin-bottom: 16px; }
.card-subtitle { font-size: 13px; color: var(--text-secondary); margin-bottom: 16px; }
.page-title { font-size: 24px; font-weight: 700; margin-bottom: 24px; }

/* Form */
.form-group { margin-bottom: 16px; }
.form-group label { display: block; font-size: 13px; color: var(--text-secondary); margin-bottom: 6px; }
.form-input {
  width: 100%; padding: 10px 14px;
  background: var(--bg-input); border: 1px solid var(--border);
  border-radius: var(--radius); color: var(--text-primary);
  font-size: 16px; outline: none; transition: border-color 0.2s;
}
.form-input:focus { border-color: var(--accent); }
.form-input::placeholder { color: var(--text-disabled); }

/* Buttons */
.btn {
  padding: 10px 20px; border: none; border-radius: var(--radius);
  font-size: 14px; font-weight: 600; cursor: pointer;
  transition: all 0.2s; display: inline-flex;
  align-items: center; justify-content: center; gap: 8px;
}
.btn:hover { opacity: 0.9; }
.btn:active { transform: scale(0.98); }
.btn:disabled { opacity: 0.4; cursor: not-allowed; transform: none; }
.btn-primary { background: var(--accent); color: white; }
.btn-secondary { background: var(--hover); color: var(--text-primary); }
.btn-sm { padding: 6px 14px; font-size: 13px; }
.btn-full { width: 100%; }

/* Empty state */
.empty-state { text-align: center; padding: 32px 16px; color: var(--text-secondary); }
.empty-icon { font-size: 32px; margin-bottom: 8px; opacity: 0.5; }
.empty-state p { font-size: 13px; }

/* Hint text */
.hint { font-size: 12px; color: var(--text-secondary); margin-top: 4px; }
.hint.error { color: var(--error); }
.hint.success { color: var(--success); }

@media (max-width: 600px) {
  .app-layout { flex-direction: column; }
  .nav-sidebar { width: 100%; border-right: 0; border-bottom: 1px solid var(--border); }
  .nav-header { padding: 8px 16px; }
  .nav-items { display: flex; overflow-x: auto; padding: 0; flex: none; }
  .nav-item { flex-shrink: 0; padding: 10px 12px; gap: 6px; border-left: 0; border-bottom: 3px solid transparent; }
  .nav-item.active { border-bottom-color: var(--accent); }
  .nav-footer { display: none; }
  .user-menu { left: 8px; top: 60px; max-width: calc(100vw - 16px); }
  .content-area { min-height: 0; padding: 16px; }
}
</style>
