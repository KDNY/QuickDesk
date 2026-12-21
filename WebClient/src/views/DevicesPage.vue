<template>
  <div>
    <h2 class="page-title">{{ $t('devices.title') }}</h2>

    <div class="card">
      <div v-if="loaded && rows.length === 0" class="empty-state">
        <div class="empty-icon">🖥️</div>
        <p><b>{{ $t('devices.noDevices') }}</b></p>
        <p>{{ $t('devices.noDevicesHint') }}</p>
      </div>
      <table v-if="rows.length" class="devices">
        <thead>
          <tr>
            <th>{{ $t('devices.business') }}</th>
            <th>{{ $t('devices.station') }}</th>
            <th>{{ $t('connect.deviceId') }}</th>
            <th>{{ $t('devices.status') }}</th>
            <th><span class="sr-only">{{ $t('devices.actions') }}</span></th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="d in rows" :key="d.device_id" class="device-row">
            <td class="name" :data-label="$t('devices.business')">{{ deviceNames(d).business || '—' }}</td>
            <td class="name" :data-label="$t('devices.station')">{{ deviceNames(d).station || '—' }}</td>
            <td :data-label="$t('connect.deviceId')">{{ d.device_id }}</td>
            <td :data-label="$t('devices.status')">
              <span v-if="d.savedOnly">—</span>
              <span v-else-if="!d.online" class="badge">{{ $t('devices.offline') }}</span>
              <span v-else-if="!d.logged_in" class="badge idle">{{ $t('devices.notLoggedIn') }}</span>
              <span v-else class="badge online">{{ $t('devices.online') }}</span>
            </td>
            <td class="device-actions">
              <button v-if="d.savedOnly || d.online" class="btn btn-primary btn-sm" @click="connect(d)">{{ $t('devices.connect') }}</button>
              <button class="icon-btn" :title="$t('devices.edit')" :aria-label="$t('devices.edit')" @click="edit(d)">✏️</button>
              <button class="icon-btn danger" :title="$t('devices.unbind')" :aria-label="$t('devices.unbind')" @click="remove(d)">🗑</button>
            </td>
          </tr>
        </tbody>
      </table>
    </div>

    <div class="card">
      <div class="card-title">{{ $t('devices.connectionLogs') }}</div>
      <div v-if="logs.length === 0" class="empty-state">
        <p>{{ $t('devices.noLogs') }}</p>
      </div>
      <div v-for="log in logs.slice(0, 20)" :key="log.id" class="device-item">
        <div :class="['device-status', log.status === 'success' ? 'online' : 'offline']"></div>
        <div class="device-info">
          <div class="device-name">{{ titleOf(log.device_id) }}</div>
          <div class="device-id">{{ formatTime(log.created_at) }}{{ log.duration ? ` · ${Math.floor(log.duration/60)}m${log.duration%60}s` : '' }}</div>
        </div>
      </div>
    </div>

    <!-- Names dialog -->
    <div v-if="editing" class="dialog-overlay" @click.self="editing = null" @keyup.esc="editing = null">
      <form class="dialog" role="dialog" :aria-label="$t('devices.edit')" @submit.prevent="saveNames">
        <div class="card-title">{{ $t('devices.edit') }}</div>
        <div class="form-group">
          <label for="business">{{ $t('devices.business') }}</label>
          <input id="business" v-model="editing.business" class="form-input" type="text" maxlength="64" autofocus />
        </div>
        <div class="form-group">
          <label for="station">{{ $t('devices.station') }}</label>
          <input id="station" v-model="editing.station" class="form-input" type="text" maxlength="64" />
        </div>
        <div style="display:flex;gap:8px;">
          <button class="btn btn-primary" style="flex:1;">{{ $t('account.save') }}</button>
          <button type="button" class="btn btn-secondary" style="flex:1;" @click="editing = null">{{ $t('user.cancel') }}</button>
        </div>
      </form>
    </div>
  </div>
</template>

<script setup>
import { computed, ref, inject, onMounted, onBeforeUnmount } from 'vue'
import { useI18n } from 'vue-i18n'
import { clientRows, deviceNames, deviceTitle } from '../utils/deviceNames'
import { userApi } from '../../js/api/user-api.js'
import { userSync } from '../api/userSync'
import { openRemoteSession } from '../utils/remoteLauncher'
import { apiError } from '../utils/apiError'

const { t } = useI18n()
const showToast = inject('showToast')

const devices = ref(userSync.getDevices())
const favorites = ref(userSync.getFavorites())
const rows = computed(() => clientRows(devices.value, favorites.value))
const loaded = ref(false)
const logs = ref([])
const editing = ref(null)

// §2.2 / T2: list envelope is { items, next_cursor }.
async function load() {
  const [d, f, l] = await Promise.all([
    userApi.fetchMyDevices(), userApi.fetchFavorites(), userApi.fetchConnectionLogs(),
  ])
  if (d.ok) devices.value = d.data?.items || []
  if (f.ok) favorites.value = f.data?.items || []
  if (l.ok) logs.value = l.data?.items || []
  if (!d.ok) showToast(apiError(t, d), 'error')
  loaded.value = true
}

function connect(d) {
  if (!d.access_code) { showToast(t('devices.noAccessCode'), 'error'); return }
  openRemoteSession({ deviceId: d.device_id, accessCode: d.access_code, name: deviceTitle(d), remoteOs: d.os })
}

function edit(d) {
  editing.value = { id: d.device_id, ...deviceNames(d) }
}

async function saveNames() {
  const { id, business, station } = editing.value
  const r = await userApi.setDeviceNames(id, business.trim(), station.trim())
  if (!r.ok) { showToast(apiError(t, r), 'error'); return }
  editing.value = null
  load()
}

async function remove(d) {
  if (!confirm(t('devices.confirmUnbind'))) return
  const r = d.savedOnly ? await userApi.removeFavorite(d.device_id) : await userApi.unbindDevice(d.device_id)
  if (!r.ok) { showToast(apiError(t, r), 'error'); return }
  showToast(t('devices.unbindSuccess'), 'success')
  load()
}

function titleOf(id) {
  const row = rows.value.find(d => d.device_id === id)
  return row ? deviceTitle(row) : id
}

function formatTime(ts) {
  return ts ? new Date(ts).toLocaleString() : ''
}

// userSync has already patched its lists (§T8: do NOT re-fetch on ordinary updates).
function onSync() {
  devices.value = userSync.getDevices()
  favorites.value = userSync.getFavorites()
}
const SYNC_EVENTS = ['snapshot', 'devices-changed', 'favorites-changed']

onMounted(() => {
  load()
  SYNC_EVENTS.forEach(name => userSync.addEventListener(name, onSync))
})
onBeforeUnmount(() => {
  SYNC_EVENTS.forEach(name => userSync.removeEventListener(name, onSync))
})
</script>

<style scoped>
.device-item { display: flex; align-items: center; gap: 12px; padding: 12px; border-radius: var(--radius); }
.device-item:hover { background: var(--hover); }
.device-status { width: 10px; height: 10px; border-radius: 50%; flex-shrink: 0; }
.device-status.online { background: var(--success); }
.device-status.offline { background: var(--text-disabled); }
.device-info { flex: 1; min-width: 0; }
.device-name { font-size: 15px; font-weight: 600; overflow-wrap: anywhere; }
.device-id { font-size: 12px; color: var(--text-secondary); margin-top: 2px; }
.badge { padding: 1px 6px; border-radius: 4px; font-size: 11px; background: var(--hover); }
.badge.online { background: rgba(30,125,50,0.12); color: var(--success); }
.badge.idle   { background: rgba(154,98,0,0.12); color: var(--warning); }
.device-actions { text-align: end; white-space: nowrap; }
.device-actions > * { vertical-align: middle; margin-inline-start: 4px; }

.devices { width: 100%; border-collapse: collapse; font-size: 14px; }
.devices th { padding: 0 12px 10px; text-align: start; font-size: 12px; font-weight: 600; color: var(--text-secondary); }
.devices td { padding: 12px; border-top: 1px solid var(--border); }
.device-row:hover { background: var(--hover); }
.name { font-weight: 600; overflow-wrap: anywhere; }
.sr-only { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
@media (max-width: 800px) {
  .devices, .devices tbody, .device-row { display: block; }
  .devices thead { display: none; }
  .device-row { padding: 12px 0; border-top: 1px solid var(--border); }
  .device-row:first-child { border-top: 0; }
  .devices td { display: flex; gap: 12px; padding: 4px 0; border: 0; }
  .devices td[data-label]::before { content: attr(data-label); flex: 0 0 110px; font-size: 12px; font-weight: 400; color: var(--text-secondary); align-self: center; }
  .device-actions { align-items: center; }
  .device-actions > *:first-child { margin-inline-start: 0; }
}
.icon-btn { width: 32px; height: 32px; border: none; border-radius: 6px; background: transparent; cursor: pointer; font-size: 14px; }
.icon-btn:hover { background: var(--hover); }
.icon-btn.danger:hover { background: rgba(179,38,30,0.12); }

.dialog-overlay { position: fixed; inset: 0; background: rgba(7,30,50,0.45); z-index: 1000; display: flex; align-items: center; justify-content: center; }
.dialog { background: var(--bg-card); border: 1px solid var(--border); border-radius: 12px; padding: 24px; width: 360px; max-width: 90vw; }
</style>
