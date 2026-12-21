<template>
  <div>
    <h2 class="page-title">{{ $t('connect.title') }}</h2>
    <div class="connect-grid">
      <!-- Connect Form -->
      <div class="card">
        <p class="card-subtitle">{{ $t('connect.hint') }}</p>
        <div class="form-group">
          <label for="device-id">{{ $t('connect.deviceId') }}</label>
          <input id="device-id" v-model="deviceId" class="form-input" type="text" inputmode="numeric" :placeholder="$t('connect.deviceIdPlaceholder')" autocomplete="off" @keyup.enter="accessCodeInput?.focus()" />
        </div>
        <div class="form-group">
          <label for="access-code">{{ $t('connect.accessCode') }}</label>
          <input id="access-code" ref="accessCodeInput" v-model="accessCode" class="form-input" type="password" autocomplete="off" @keyup.enter="connect" />
        </div>
        <button class="btn btn-primary btn-full" @click="connect">{{ $t('connect.button') }}</button>
      </div>

      <!-- Connection History -->
      <div class="card">
        <div class="card-title">{{ $t('history.title') }}</div>
        <div v-if="history.length === 0" class="empty-state">
          <div class="empty-icon">📋</div>
          <p>{{ $t('history.empty') }}</p>
        </div>
        <div v-else class="history-list">
          <div v-for="item in history" :key="item.deviceId" class="history-item" @click="fillFromHistory(item)">
            <div class="history-icon">🖥️</div>
            <div class="history-info">
              <div class="history-device">{{ item.deviceId }}</div>
              <div class="history-meta">{{ formatTime(item.lastConnected) }} · {{ $t('history.connectCount', { count: item.connectCount || 1 }) }}</div>
            </div>
            <div class="history-actions">
              <button class="fav-star" :title="isFavorite(item.deviceId) ? $t('devices.removeFavorite') : $t('devices.addFavorite')" @click.stop="toggleFavorite(item.deviceId)">
                {{ isFavorite(item.deviceId) ? '⭐' : '☆' }}
              </button>
              <button class="icon-btn" :title="$t('history.fill')" @click.stop="fillFromHistory(item)">↗</button>
              <button class="icon-btn danger" :title="$t('history.delete')" @click.stop="deleteHistory(item.deviceId)">✕</button>
            </div>
          </div>
        </div>
      </div>
    </div>
  </div>
</template>

<script setup>
import { ref, inject, onMounted, onUnmounted } from 'vue'
import { useI18n } from 'vue-i18n'
import { ConnectionHistory } from '../../js/storage/connection-history.js'
import { userApi } from '../../js/api/user-api.js'
import { clientRows, deviceTitle } from '../utils/deviceNames'
import { userSync } from '../api/userSync'
import { openRemoteSession } from '../utils/remoteLauncher'

const { t } = useI18n()
const showToast = inject('showToast')

const deviceId = ref('')
const accessCode = ref('')
const accessCodeInput = ref(null)
const history = ref(ConnectionHistory.getAll())
const favorites = ref([])

function connect() {
  const id = deviceId.value.replace(/\s/g, '')
  const code = accessCode.value.trim()
  if (!id || !code) {
    showToast(t('connect.inputRequired'), 'error')
    return
  }
  const known = clientRows(userSync.getDevices(), favorites.value).find(d => d.device_id === id)
  openRemoteSession({ deviceId: id, accessCode: code, name: known && deviceTitle(known), remoteOs: known?.os })
}

function fillFromHistory(item) {
  deviceId.value = item.deviceId
  accessCode.value = ''
  accessCodeInput.value?.focus()
}

function deleteHistory(id) {
  ConnectionHistory.remove(id)
  history.value = ConnectionHistory.getAll()
  showToast(t('history.deleted'), 'info')
}

function isFavorite(id) { return favorites.value.some(f => f.device_id === id) }

async function toggleFavorite(id) {
  if (isFavorite(id)) {
    await userApi.removeFavorite(id)
  } else {
    await userApi.addFavorite(id, '', id === deviceId.value ? accessCode.value : '')
  }
  await loadFavorites()
  history.value = ConnectionHistory.getAll()
}

async function loadFavorites() {
  // Prefer realtime cache; fall back to HTTP if empty.
  const cached = userSync.getFavorites()
  if (cached.length) { favorites.value = cached; return }
  const r = await userApi.fetchFavorites()
  if (r.ok && r.data) favorites.value = Array.isArray(r.data.items) ? r.data.items : []
}

function formatTime(ts) {
  if (!ts) return ''
  const diff = Date.now() - new Date(ts).getTime()
  const min = Math.floor(diff / 60000)
  if (min < 1) return t('time.justNow')
  if (min < 60) return t('time.minutesAgo', { n: min })
  const hr = Math.floor(min / 60)
  if (hr < 24) return t('time.hoursAgo', { n: hr })
  return t('time.daysAgo', { n: Math.floor(hr / 24) })
}

function onMessage(e) {
  if (e.origin !== window.location.origin || e.data?.type !== 'quickdesk-connected') return
  const { deviceId: id } = e.data
  if (id) { ConnectionHistory.save(id); history.value = ConnectionHistory.getAll() }
}

function onFavoritesChanged(e) {
  favorites.value = e.detail.favorites.slice()
}

onMounted(() => {
  window.addEventListener('message', onMessage)
  loadFavorites()
  userSync.addEventListener('favorites-changed', onFavoritesChanged)
})
onUnmounted(() => {
  window.removeEventListener('message', onMessage)
  userSync.removeEventListener('favorites-changed', onFavoritesChanged)
})
</script>

<style scoped>
.connect-grid {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 20px;
}

@media (max-width: 900px) { .connect-grid { grid-template-columns: 1fr; } }

.history-list { max-height: 400px; overflow-y: auto; }

.history-item {
  display: flex; align-items: center; gap: 12px;
  padding: 10px 12px; border-radius: var(--radius);
  cursor: pointer; transition: background 0.15s;
}
.history-item:hover { background: var(--hover); }
.history-icon { width: 36px; height: 36px; border-radius: 8px; background: var(--accent-soft); display: flex; align-items: center; justify-content: center; font-size: 16px; flex-shrink: 0; }
.history-info { flex: 1; min-width: 0; }
.history-device { font-size: 15px; font-weight: 600; font-family: 'Consolas', monospace; }
.history-meta { font-size: 12px; color: var(--text-secondary); margin-top: 2px; }
.history-actions { display: flex; gap: 4px; }

.fav-star { background: none; border: none; font-size: 16px; cursor: pointer; padding: 4px; transition: transform 0.15s; }
.fav-star:hover { transform: scale(1.2); }

.icon-btn { width: 28px; height: 28px; border: none; border-radius: 6px; background: transparent; color: var(--text-secondary); cursor: pointer; display: flex; align-items: center; justify-content: center; font-size: 14px; transition: all 0.15s; }
.icon-btn:hover { background: var(--hover); color: var(--text-primary); }
.icon-btn.danger:hover { background: rgba(179,38,30,0.1); color: var(--error); }
</style>
