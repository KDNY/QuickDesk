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
        <template v-if="!inList">
          <label class="save-row"><input v-model="saveDevice" type="checkbox" /> {{ $t('connect.save') }}</label>
          <template v-if="saveDevice">
            <div class="form-group">
              <label for="business">{{ $t('connect.business') }}</label>
              <input id="business" v-model="business" class="form-input" type="text" maxlength="64" autocomplete="off" @keyup.enter="connect" />
            </div>
            <div class="form-group">
              <label for="station">{{ $t('connect.station') }}</label>
              <input id="station" v-model="station" class="form-input" type="text" maxlength="64" autocomplete="off" @keyup.enter="connect" />
              <p class="hint">{{ $t('connect.namesHint') }}</p>
            </div>
          </template>
        </template>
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
              <div class="history-device">{{ titleOf(item.deviceId) }}</div>
              <div class="history-meta">{{ formatTime(item.lastConnected) }} · {{ $t('history.connectCount', { count: item.connectCount || 1 }) }}</div>
            </div>
            <div class="history-actions">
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
import { computed, ref, inject, onMounted, onUnmounted } from 'vue'
import { useI18n } from 'vue-i18n'
import { ConnectionHistory } from '../../js/storage/connection-history.js'
import { clientRows, deviceTitle } from '../utils/deviceNames'
import { userSync } from '../api/userSync'
import { openRemoteSession } from '../utils/remoteLauncher'

const { t } = useI18n()
const showToast = inject('showToast')

const deviceId = ref('')
const accessCode = ref('')
const accessCodeInput = ref(null)
const saveDevice = ref(true)
const business = ref('')
const station = ref('')
const history = ref(ConnectionHistory.getAll())
const devices = ref(userSync.getDevices())
const favorites = ref(userSync.getFavorites())
const rows = computed(() => clientRows(devices.value, favorites.value))
const known = id => rows.value.find(d => d.device_id === id)
const typedId = computed(() => deviceId.value.replace(/\s/g, ''))
const inList = computed(() => devices.value.some(d => d.device_id === typedId.value))

function connect() {
  const id = typedId.value
  const code = accessCode.value.trim()
  if (!id || !code) {
    showToast(t('connect.inputRequired'), 'error')
    return
  }
  const row = known(id)
  const save = saveDevice.value && !inList.value && { business: business.value.trim(), station: station.value.trim() }
  const typed = save && [save.business, save.station].filter(Boolean).join(' · ')
  openRemoteSession({ deviceId: id, accessCode: code, name: typed || (row && deviceTitle(row)), remoteOs: row?.os, save })
}

function fillFromHistory(item) {
  deviceId.value = item.deviceId
  accessCode.value = known(item.deviceId)?.access_code || ''
  if (!accessCode.value) accessCodeInput.value?.focus()
}

function titleOf(id) {
  const row = known(id)
  return row ? deviceTitle(row) : id
}

function deleteHistory(id) {
  ConnectionHistory.remove(id)
  history.value = ConnectionHistory.getAll()
  showToast(t('history.deleted'), 'info')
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

function onSync() {
  devices.value = userSync.getDevices()
  favorites.value = userSync.getFavorites()
}
const SYNC_EVENTS = ['snapshot', 'devices-changed', 'favorites-changed']

onMounted(() => {
  window.addEventListener('message', onMessage)
  SYNC_EVENTS.forEach(name => userSync.addEventListener(name, onSync))
})
onUnmounted(() => {
  window.removeEventListener('message', onMessage)
  SYNC_EVENTS.forEach(name => userSync.removeEventListener(name, onSync))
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

.save-row { display: flex; align-items: center; gap: 8px; margin-bottom: 16px; font-size: 14px; cursor: pointer; }
.save-row input { width: 16px; height: 16px; accent-color: var(--accent); }

.icon-btn { width: 28px; height: 28px; border: none; border-radius: 6px; background: transparent; color: var(--text-secondary); cursor: pointer; display: flex; align-items: center; justify-content: center; font-size: 14px; transition: all 0.15s; }
.icon-btn:hover { background: var(--hover); color: var(--text-primary); }
.icon-btn.danger:hover { background: rgba(179,38,30,0.1); color: var(--error); }
</style>
