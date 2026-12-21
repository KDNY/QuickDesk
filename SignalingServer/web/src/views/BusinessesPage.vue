<template>
  <div class="businesses-page">
    <div class="page-header">
      <h2>{{ t('businesses.title') }}</h2>
      <div class="header-actions">
        <el-button :icon="Refresh" size="small" @click="load">{{ t('common.refresh') }}</el-button>
        <el-button v-if="$canEdit()" type="primary" :icon="Plus" size="small" @click="openForm()">{{ t('businesses.add') }}</el-button>
      </div>
    </div>

    <el-card shadow="never">
      <el-table :data="businesses" stripe style="width: 100%" size="small" v-loading="loading">
        <el-table-column prop="name" :label="t('businesses.name')" min-width="160" show-overflow-tooltip>
          <template #default="{ row }">
            {{ row.name }}
            <el-tag v-if="isHome(row)" size="small" style="margin-left: 6px">{{ t('businesses.yours') }}</el-tag>
            <el-tag v-if="row.web_access" type="success" size="small" style="margin-left: 6px">{{ t('businesses.web') }}</el-tag>
          </template>
        </el-table-column>
        <el-table-column :label="t('common.status')" width="70">
          <template #default="{ row }">
            <el-tag :type="row.status ? 'success' : 'info'" size="small">{{ row.status ? t('common.on') : t('common.off') }}</el-tag>
          </template>
        </el-table-column>
        <el-table-column :label="t('businesses.devices')" width="90">
          <template #default="{ row }">
            {{ row.device_limit == null ? row.devices : t('businesses.usedOf', { used: row.devices, limit: row.device_limit }) }}
          </template>
        </el-table-column>
        <el-table-column prop="accounts" :label="t('businesses.accounts')" width="85" />
        <el-table-column :label="t('businesses.switchedOff')" min-width="150">
          <template #default="{ row }">{{ switchedOff(row) || '-' }}</template>
        </el-table-column>
        <el-table-column :label="t('businesses.lastActivity')" width="170">
          <template #default="{ row }">{{ formatDate(row.last_activity) }}</template>
        </el-table-column>
        <el-table-column :label="t('common.operation')" width="230" fixed="right">
          <template #default="{ row }">
            <el-button v-if="$canEdit()" link type="primary" size="small" @click="openForm(row)">{{ t('common.edit') }}</el-button>
            <el-button link type="primary" size="small" @click="openKeys(row)">{{ t('businesses.keys') }}</el-button>
            <template v-if="$canEdit() && !isHome(row)">
              <el-button v-if="row.status" link type="warning" size="small" @click="turnOff(row)">{{ t('businesses.turnOff') }}</el-button>
              <template v-else>
                <el-button link type="success" size="small" @click="turnOn(row)">{{ t('businesses.turnOn') }}</el-button>
                <el-button link type="danger" size="small" @click="remove(row)">{{ t('common.delete') }}</el-button>
              </template>
            </template>
          </template>
        </el-table-column>
      </el-table>
    </el-card>

    <!-- Create / edit -->
    <el-dialog v-model="formVisible" :title="form.id ? t('businesses.edit') : t('businesses.add')" width="560px" destroy-on-close>
      <el-form label-position="top" @submit.prevent>
        <el-form-item :label="t('businesses.name')" required>
          <el-input v-model="form.name" maxlength="100" />
        </el-form-item>
        <el-form-item :label="t('businesses.deviceLimit')">
          <el-input-number v-model="form.device_limit" :min="1" :precision="0" :value-on-clear="null" :placeholder="t('businesses.noLimit')" style="width: 180px" />
          <div class="form-tip">{{ t('businesses.deviceLimitTip') }}</div>
        </el-form-item>
        <el-form-item :label="t('businesses.features')">
          <div class="form-tip">{{ t('businesses.featuresTip') }}</div>
          <div class="switches">
            <div v-for="f in FEATURES" :key="f" class="switch-row">
              <el-switch v-model="form[f]" :aria-label="t('businesses.feature.' + f)" />
              <div>
                <div>{{ t('businesses.feature.' + f) }}</div>
                <div class="form-tip">{{ t('businesses.featureTip.' + f) }}</div>
              </div>
            </div>
          </div>
        </el-form-item>
        <el-form-item :label="t('businesses.web')">
          <div class="switch-row">
            <el-switch v-model="form.web_access" :aria-label="t('businesses.webAccess')" />
            <div>
              <div>{{ t('businesses.webAccess') }}</div>
              <div class="form-tip">{{ t('businesses.webAccessTip') }}</div>
            </div>
          </div>
        </el-form-item>
        <el-form-item v-if="!isHome(form)" :label="t('businesses.support')">
          <div class="switch-row">
            <el-switch v-model="form.allow_support" :aria-label="t('businesses.allowSupport')" />
            <div>
              <div>{{ t('businesses.allowSupport') }}</div>
              <div class="form-tip">{{ t('businesses.allowSupportTip') }}</div>
            </div>
          </div>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="formVisible = false">{{ t('common.cancel') }}</el-button>
        <el-button type="primary" :loading="saving" :disabled="!form.name.trim()" @click="save">
          {{ form.id ? t('common.save') : t('common.create') }}
        </el-button>
      </template>
    </el-dialog>

    <!-- Keys -->
    <el-dialog v-model="keysVisible" :title="t('businesses.keysOf', { name: keysOf.name })" width="720px" style="max-width: calc(100vw - 24px)" destroy-on-close>
      <p class="form-tip">{{ t('businesses.keysTip') }}</p>
      <el-table :data="keys" size="small" v-loading="keysLoading">
        <el-table-column prop="label" :label="t('businesses.keyLabel')" min-width="140" show-overflow-tooltip>
          <template #default="{ row }">{{ row.label || '-' }}</template>
        </el-table-column>
        <el-table-column :label="t('businesses.keyEnds')" width="90">
          <template #default="{ row }">…{{ row.last4 }}</template>
        </el-table-column>
        <el-table-column :label="t('businesses.lastUsed')" width="170">
          <template #default="{ row }">{{ row.last_used_at ? formatDate(row.last_used_at) : t('businesses.neverUsed') }}</template>
        </el-table-column>
        <el-table-column v-if="$canEdit()" :label="t('common.operation')" width="140">
          <template #default="{ row }">
            <el-button v-if="row.status && row.can_show" link type="primary" size="small" @click="showKey(row)">{{ t('businesses.showQr') }}</el-button>
            <span v-else-if="row.status" class="form-tip">{{ t('businesses.notKept') }}</span>
            <el-button v-else-if="keys.length > 1" link type="danger" size="small" @click="removeKey(row)">{{ t('common.delete') }}</el-button>
            <span v-else class="form-tip">{{ t('common.off') }}</span>
          </template>
        </el-table-column>
        <el-table-column :label="t('common.status')" width="90">
          <template #default="{ row }">
            <el-switch v-if="$canEdit()" :model-value="row.status" size="small" :aria-label="t('common.status')" :before-change="() => toggleKey(row)" />
            <el-tag v-else :type="row.status ? 'success' : 'info'" size="small">{{ row.status ? t('common.on') : t('common.off') }}</el-tag>
          </template>
        </el-table-column>
      </el-table>
      <div v-if="$canEdit()" class="new-key">
        <el-input v-model="newLabel" maxlength="100" :placeholder="t('businesses.keyLabelPlaceholder')" @keyup.enter="addKey" />
        <el-button type="primary" :loading="saving" @click="addKey">{{ t('businesses.newKey') }}</el-button>
      </div>
    </el-dialog>

    <!-- One key: QR code, copy, email -->
    <el-dialog v-model="secretVisible" :title="t('businesses.keyFor', { name: secretFor.name })" width="560px" style="max-width: calc(100vw - 24px)" append-to-body
               :close-on-click-modal="false" :close-on-press-escape="false" :show-close="false" @closed="secret = secretQr = ''">
      <img v-if="secretQr" :src="secretQr" :alt="t('businesses.qrAlt')" class="qr" width="200" height="200" />
      <el-input ref="secretInput" :model-value="secret" readonly class="secret" @focus="(e) => e.target.select()">
        <template #append><el-button @click="copySecret">{{ t('businesses.copy') }}</el-button></template>
      </el-input>
      <p class="form-tip">{{ t('businesses.keyHowTo') }}</p>
      <div v-if="canEmail" class="new-key">
        <el-input v-model="emailTo" type="email" maxlength="254" :placeholder="t('businesses.emailPlaceholder')" :aria-label="t('businesses.emailPlaceholder')" @keyup.enter="emailSecret" />
        <el-button type="primary" plain :loading="emailing" :disabled="!emailTo.trim()" @click="emailSecret">{{ t('businesses.emailSend') }}</el-button>
      </div>
      <p v-if="emailError" class="form-tip email-error" role="alert">{{ emailError }}</p>
      <p v-else-if="emailedTo" class="form-tip emailed" role="status">{{ t('businesses.emailSent', { email: emailedTo }) }}</p>
      <p v-else class="form-tip">{{ t(canEmail ? 'businesses.emailTip' : 'businesses.emailOff') }}</p>
      <template #footer>
        <el-button type="primary" @click="secretVisible = false">{{ t('businesses.done') }}</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<script setup>
import { ref, onMounted } from 'vue'
import { useI18n } from 'vue-i18n'
import { ElMessage, ElMessageBox } from 'element-plus'
import { Plus, Refresh } from '@element-plus/icons-vue'
import QRCode from 'qrcode'
import {
  HOME_BUSINESS_ID, getBusinesses, createBusiness, updateBusiness, deleteBusiness,
  getBusinessKeys, createBusinessKey, updateBusinessKey, revealBusinessKey, deleteBusinessKey,
  emailBusinessKey,
} from '../api/businesses.js'

const FEATURES = ['remote_control', 'file_transfer', 'clipboard', 'ai_tools', 'session_recording', 'devices_view']

const { t, locale } = useI18n()
const businesses = ref([])
const canEmail = ref(false)
const loading = ref(false)
const saving = ref(false)

const isHome = (b) => b.id === HOME_BUSINESS_ID
const formatDate = (d) => (d ? new Date(d).toLocaleString(locale.value) : '-')

function switchedOff(b) {
  const names = FEATURES.filter((f) => !b[f]).map((f) => t('businesses.feature.' + f))
  if (!b.allow_support) names.push(t('businesses.support'))
  return names.join(', ')
}

async function load() {
  loading.value = true
  try {
    ({ items: businesses.value, can_email: canEmail.value } = await getBusinesses())
  } catch (e) {
    ElMessage.error(t('common.loadFailed') + ': ' + e.message)
  } finally {
    loading.value = false
  }
}

// --- create / edit -------------------------------------------------------

const formVisible = ref(false)
const form = ref({ name: '' })

function openForm(b) {
  form.value = b
    ? { ...b }
    : { name: '', device_limit: null, allow_support: true, web_access: false, ...Object.fromEntries(FEATURES.map((f) => [f, true])) }
  formVisible.value = true
}

async function save() {
  const { id, name, device_limit, allow_support, web_access } = form.value
  const data = { name, device_limit, allow_support, web_access }
  for (const f of FEATURES) data[f] = form.value[f]
  await run(async () => {
    if (id) {
      await updateBusiness(id, data)
      ElMessage.success(t('businesses.saved'))
    } else {
      const { business, key } = await createBusiness(data)
      await showSecret(business, key)
    }
    formVisible.value = false
  })
}

// --- on, off, delete -----------------------------------------------------

async function turnOff(b) {
  const text = t('businesses.turnOffConfirm', { name: b.name, devices: b.devices, accounts: b.accounts })
  if (!await confirmed(text, t('businesses.turnOff'))) return
  await run(() => updateBusiness(b.id, { status: false }))
}

async function turnOn(b) {
  await run(() => updateBusiness(b.id, { status: true }))
}

async function remove(b) {
  let typed
  try {
    ({ value: typed } = await ElMessageBox.prompt(
      t('businesses.deleteConfirm', { name: b.name, devices: b.devices, accounts: b.accounts }),
      t('businesses.deleteTitle', { name: b.name }),
      {
        type: 'error',
        confirmButtonText: t('businesses.deleteForever'),
        cancelButtonText: t('common.cancel'),
        confirmButtonClass: 'el-button--danger',
        inputPlaceholder: b.name,
        inputValidator: (v) => v === b.name || t('businesses.nameMismatch'),
      },
    ))
  } catch { return }
  await run(async () => {
    await deleteBusiness(b.id, typed)
    ElMessage.success(t('businesses.deleted'))
  })
}

// --- keys ----------------------------------------------------------------

const keysVisible = ref(false)
const keysLoading = ref(false)
const keysOf = ref({})
const keys = ref([])
const newLabel = ref('')

async function openKeys(b) {
  keysOf.value = b
  keys.value = []
  newLabel.value = ''
  keysVisible.value = true
  await loadKeys()
}

async function loadKeys() {
  keysLoading.value = true
  try {
    keys.value = await getBusinessKeys(keysOf.value.id)
  } catch (e) {
    ElMessage.error(t('common.loadFailed') + ': ' + e.message)
  } finally {
    keysLoading.value = false
  }
}

async function addKey() {
  if (saving.value) return
  await run(async () => {
    const { key } = await createBusinessKey(keysOf.value.id, newLabel.value)
    newLabel.value = ''
    await showSecret(keysOf.value, key)
    await loadKeys()
  })
}

async function showKey(k) {
  await run(async () => {
    const { key } = await revealBusinessKey(keysOf.value.id, k.id)
    await showSecret(keysOf.value, key)
  })
}

async function removeKey(k) {
  const text = t('businesses.keyDeleteConfirm', { label: k.label, last4: k.last4 })
  if (!await confirmed(text, t('businesses.deleteForever'))) return
  await run(async () => {
    await deleteBusinessKey(keysOf.value.id, k.id)
    ElMessage.success(t('businesses.keyDeleted'))
    await loadKeys()
  })
}

// Always false: the switch follows the reloaded row, not the click.
async function toggleKey(k) {
  if (k.status) {
    const last = keys.value.filter((x) => x.status).length === 1
    const text = t(last ? 'businesses.lastKeyOffConfirm' : 'businesses.keyOffConfirm', { last4: k.last4, name: keysOf.value.name })
    if (!await confirmed(text, t('businesses.turnOff'))) return false
  }
  await run(async () => {
    await updateBusinessKey(keysOf.value.id, k.id, { status: !k.status })
    await loadKeys()
  })
  return false
}

const secretVisible = ref(false)
const secretFor = ref({})
const secret = ref('')
const secretQr = ref('')
const secretInput = ref()

async function showSecret(business, key) {
  secretFor.value = business
  secret.value = key
  emailTo.value = emailedTo.value = emailError.value = ''
  secretVisible.value = true
  secretQr.value = await QRCode.toDataURL(key, { width: 400, margin: 2 })
}

const emailTo = ref('')
const emailedTo = ref('')
const emailError = ref('')
const emailing = ref(false)

async function emailSecret() {
  const to = emailTo.value.trim()
  if (emailing.value || !to) return
  emailing.value = true
  emailError.value = ''
  try {
    await emailBusinessKey(secretFor.value.id, secret.value, to)
    emailedTo.value = to
    emailTo.value = ''
  } catch (e) {
    emailError.value = e.message
  } finally {
    emailing.value = false
  }
}

async function copySecret() {
  let copied = true
  try {
    await navigator.clipboard.writeText(secret.value)
  } catch {
    // Some browsers refuse the clipboard API. Copying the selected text still works there.
    secretInput.value.select()
    copied = document.execCommand('copy')
  }
  if (copied) ElMessage.success(t('businesses.copied'))
  else ElMessage.warning(t('businesses.copyFailed'))
}

// -------------------------------------------------------------------------

async function confirmed(text, button) {
  try {
    await ElMessageBox.confirm(text, button, {
      type: 'warning', confirmButtonText: button, cancelButtonText: t('common.cancel'),
    })
    return true
  } catch { return false }
}

async function run(action) {
  saving.value = true
  try {
    await action()
  } catch (e) {
    ElMessage.error(e.message)
  } finally {
    saving.value = false
  }
  await load()
}

onMounted(load)
</script>

<style scoped>
.businesses-page { width: 100%; padding: 20px; box-sizing: border-box; }
.page-header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 16px; }
.page-header h2 { margin: 0; font-size: 24px; font-weight: 600; color: #303133; }
.header-actions { display: flex; gap: 8px; }
.form-tip { font-size: 12px; line-height: 1.5; color: #909399; width: 100%; }
.switches { display: grid; grid-template-columns: 1fr 1fr; gap: 12px 20px; width: 100%; }
.switch-row { display: flex; gap: 10px; align-items: flex-start; line-height: 1.5; padding-top: 4px; }
.new-key { display: flex; gap: 8px; margin-top: 16px; }
.secret { margin: 16px 0 8px; font-family: monospace; }
.qr { display: block; margin: 16px auto 0; }
.emailed { color: #67c23a; }
.email-error { color: #f56c6c; }
.email-error::first-letter { text-transform: uppercase; }
@media (max-width: 767px) {
  .switches { grid-template-columns: 1fr; }
}
</style>
