<template>
  <div class="command-center">
    <div class="top">
      <el-select
        :model-value="deviceId" filterable remote :remote-method="loadDevices" class="restaurant"
        :placeholder="t('commandCenter.pickRestaurant')" :aria-label="t('commandCenter.restaurant')"
        :no-data-text="t('commandCenter.noRestaurants')" @update:model-value="pickDevice"
      >
        <el-option v-for="d in devices" :key="d.device_id" :value="d.device_id" :label="deviceLabel(d)">
          {{ deviceLabel(d) }} <span v-if="!d.online" class="muted">({{ t('commandCenter.offline') }})</span>
        </el-option>
      </el-select>
      <el-button type="danger" plain :disabled="!device" :loading="stopping" @click="stop">{{ t('commandCenter.stop') }}</el-button>
    </div>
    <el-alert v-if="deviceProblem" :title="deviceProblem" type="warning" :closable="false" show-icon />

    <el-tabs v-model="tab" @tab-change="refresh">
      <el-tab-pane name="ask" :label="t('commandCenter.tabAsk')">
        <el-alert v-if="ai === ''" :title="t('commandCenter.noAI')" type="info" :closable="false" show-icon />
        <el-empty v-if="!deviceId" :description="t('commandCenter.pickFirst')" />
        <div v-else class="bar">
          <el-select v-model="chatId" clearable :placeholder="t('commandCenter.earlier')" :aria-label="t('commandCenter.earlier')" class="earlier" @change="openChat">
            <el-option v-for="c in chats" :key="c.id" :value="c.id" :label="`${when(c.created_at)} · ${c.admin} · ${c.first_question}`" />
          </el-select>
          <el-button :disabled="!chatId" @click="openChat('')">{{ t('commandCenter.newChat') }}</el-button>
        </div>

        <div ref="talk" class="talk" aria-live="polite">
          <template v-for="q in chat?.questions || []" :key="q.id">
            <div class="said mine">
              <div class="muted">{{ chat.admin }} · {{ when(q.created_at) }}</div>
              <bdi>{{ q.question }}</bdi>
            </div>
            <div class="said">
              <div class="muted">{{ q.ai }}</div>
              <div v-for="(s, i) in q.steps || []" :key="i" class="step">
                <template v-if="s.command_id && commands[s.command_id]">
                  <PosCommandCard v-if="showsCard(commands[s.command_id])" :command="commands[s.command_id]" :restaurant="deviceName" @changed="refresh" />
                  <span v-else class="muted">{{ commands[s.command_id].title || s.tool }}: {{ statusOf(commands[s.command_id]) }}</span>
                </template>
                <span v-else class="muted">{{ s.tool }}: {{ s.problem }}</span>
              </div>
              <div v-if="q.status === 'RUNNING'" v-loading="true" class="working">{{ t('commandCenter.working') }}</div>
              <div v-else-if="q.problem" class="problem">{{ q.problem }}</div>
              <bdi v-if="q.answer">{{ q.answer }}</bdi>
            </div>
          </template>
        </div>
        <p v-if="hasPlan" class="muted">{{ t('commandCenter.checkPlan') }}</p>

        <template v-if="deviceId && ai">
          <el-alert v-if="chatClosed" :title="chatClosed" type="info" :closable="false" show-icon />
          <form v-else @submit.prevent="send">
            <el-input
              v-model="question" type="textarea" :autosize="{ minRows: 2, maxRows: 8 }" maxlength="4000"
              :placeholder="t('commandCenter.placeholder')" :aria-label="t('commandCenter.you')" @keydown.ctrl.enter.prevent="send"
            />
            <div class="bar">
              <span class="muted privacy">{{ t('commandCenter.privacy', { ai }) }} {{ t('commandCenter.sendHint') }}</span>
              <el-button type="primary" native-type="submit" :loading="sending || running" :disabled="!question.trim()">{{ t('commandCenter.send') }}</el-button>
            </div>
          </form>
        </template>
      </el-tab-pane>

      <el-tab-pane name="approvals">
        <template #label>
          <el-badge :value="plans.length" :offset="[10, 6]" :hidden="!plans.length">{{ t('commandCenter.tabApprovals') }}</el-badge>
        </template>
        <p class="muted">{{ t('commandCenter.approvalsHint') }}</p>
        <el-empty v-if="!plans.length" :description="t('commandCenter.noApprovals')" />
        <PosCommandCard v-for="c in plans" :key="c.command_id" :command="c" :restaurant="nameOf(c.device_id)" @changed="loadPlans" />
      </el-tab-pane>

      <el-tab-pane name="history" :label="t('commandCenter.tabHistory')">
        <div class="bar">
          <el-checkbox v-model="everywhere" @change="firstPage">{{ t('commandCenter.allRestaurants') }}</el-checkbox>
          <el-select v-model="status" class="status" :placeholder="t('commandCenter.allStatuses')" :aria-label="t('common.status')" @change="firstPage">
            <el-option value="" :label="t('commandCenter.allStatuses')" />
            <el-option v-for="s in statuses" :key="s" :value="s" :label="t('commandCenter.statuses.' + s)" />
          </el-select>
        </div>
        <el-table v-loading="loadingHistory" :data="history" stripe size="small">
          <el-table-column :label="t('commandCenter.time')" width="170"><template #default="{ row }">{{ when(row.created_at) }}</template></el-table-column>
          <el-table-column v-if="everywhere || !deviceId" :label="t('commandCenter.restaurant')" min-width="150"><template #default="{ row }">{{ nameOf(row.device_id) }}</template></el-table-column>
          <el-table-column :label="t('commandCenter.command')" min-width="180">
            <template #default="{ row }">{{ row.title || row.action }} <el-tag v-if="row.dry_run" size="small" type="info">{{ t('commandCenter.testOnly') }}</el-tag></template>
          </el-table-column>
          <el-table-column :label="t('common.status')" width="150">
            <template #default="{ row }"><el-tag :type="posStatusType(row.status)" size="small">{{ statusOf(row) }}</el-tag></template>
          </el-table-column>
          <el-table-column :label="t('commandCenter.askedBy')" min-width="150">
            <template #default="{ row }">{{ askedBy(row, t) }}</template>
          </el-table-column>
          <el-table-column prop="approved_by" :label="t('commandCenter.approvedBy')" min-width="110" />
          <el-table-column :label="t('common.operation')" width="190">
            <template #default="{ row }">
              <el-button link type="primary" size="small" @click="showDetails(row)">{{ t('commandCenter.details') }}</el-button>
              <el-button v-if="row.agent === 'Command Center' && row.agent_key_id" link type="primary" size="small" @click="showChatOf(row)">{{ t('commandCenter.conversation') }}</el-button>
            </template>
          </el-table-column>
        </el-table>
        <CursorPagination
          :cursor-stack="cursors" :next-cursor="nextCursor" :total="total" :limit="limit" :loading="loadingHistory"
          @prev="cursors.pop(); loadHistory()" @next="cursors.push(nextCursor); loadHistory()" @update:limit="(n) => { limit = n; firstPage() }"
        />
      </el-tab-pane>
    </el-tabs>

    <el-dialog v-model="detailsOpen" :title="t('commandCenter.details')" width="min(720px, 95vw)">
      <PosCommandCard v-if="details" :command="details" :restaurant="nameOf(details.device_id)" @changed="reloadDetails" />
    </el-dialog>
  </div>
</template>

<script setup>
import { computed, nextTick, onMounted, onUnmounted, reactive, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { ElMessage, ElMessageBox } from 'element-plus'
import CursorPagination from '../components/CursorPagination.vue'
import PosCommandCard from '../components/PosCommandCard.vue'
import { getAdminInfo } from '../api/auth.js'
import { askPosChat, getPosChat, getPosChats, getPosCommand, getPosCommands, getPosDevice, getPosDevices, startPosChat, stopPos } from '../api/pos.js'
import { askedBy, posStatusType, when } from '../utils/pos.js'

const { t } = useI18n()
const statuses = ['PLANNED', 'QUEUED', 'SENT', 'WAITING', 'SUCCEEDED', 'REJECTED', 'CANCELLED', 'EXPIRED', 'UNKNOWN']
const tab = ref('ask')

const failed = (e) => ElMessage.error(e.message)
const statusOf = (c) => (c.dry_run && c.status === 'SUCCEEDED' ? t('commandCenter.testWorks') : t('commandCenter.statuses.' + c.status))

// --- restaurants ---------------------------------------------------------
const devices = ref([])
const deviceId = ref('')
const names = reactive({}) // every device seen so far, also ones a search leaves out
const device = ref(null)
const stopping = ref(false)
const deviceLabel = (d) => [d.restaurant_name || d.device_name || d.device_id, d.station_name, d.device_id].filter((x, i, all) => x && all.indexOf(x) === i).join(' · ')
const nameOf = (id) => names[id] || id
const deviceName = computed(() => (deviceId.value ? nameOf(deviceId.value) : ''))
const deviceProblem = computed(() => {
  if (!device.value) return ''
  if (device.value.pos?.stopping) return t('commandCenter.stopping')
  if (device.value.pos && !device.value.pos.remote_commands) return t('commandCenter.commandsOff')
  return device.value.online ? '' : t('commandCenter.isOffline')
})

async function loadDevices(search = '') {
  try {
    devices.value = (await getPosDevices(search)).items
    for (const d of devices.value) names[d.device_id] = deviceLabel(d)
  } catch (e) { failed(e) }
}
async function loadDevice() {
  const id = deviceId.value
  if (!id) return
  const d = await getPosDevice(id)
  if (id === deviceId.value) device.value = d
}
async function pickDevice(id) {
  deviceId.value = id
  device.value = devices.value.find((d) => d.device_id === id) || null
  await openChat('')
  loadChats()
  if (tab.value === 'history') firstPage()
}
async function stop() {
  const id = deviceId.value
  try {
    await ElMessageBox.confirm(t('commandCenter.stopConfirm', { name: nameOf(id) }), t('commandCenter.stop'), { type: 'warning', confirmButtonText: t('commandCenter.stop'), cancelButtonText: t('common.back') })
  } catch { return }
  stopping.value = true
  try {
    await stopPos(id)
    ElMessage.success(t('commandCenter.stopped'))
  } catch (e) { failed(e) } finally {
    stopping.value = false
    refresh()
  }
}

// --- conversation --------------------------------------------------------
const ai = ref(null) // '' = none, null = not known yet
const chats = ref([])
const chatId = ref('')
const chat = ref(null)
const question = ref('')
const sending = ref(false)
const talk = ref(null)
const commands = computed(() => Object.fromEntries((chat.value?.commands || []).map((c) => [c.command_id, c])))
const running = computed(() => (chat.value?.questions || []).some((q) => q.status === 'RUNNING'))
const hasPlan = computed(() => (chat.value?.commands || []).some((c) => c.status === 'PLANNED'))
const chatClosed = computed(() => {
  if (!chat.value) return ''
  if (chat.value.admin_id !== getAdminInfo()?.id) return t('commandCenter.others', { name: chat.value.admin })
  return new Date(chat.value.closes_at) < new Date() ? t('commandCenter.closed') : ''
})
const showsCard = (c) => c.changes_data && !c.dry_run

async function loadChats() {
  const id = deviceId.value
  try {
    const page = await getPosChats({ device_id: id, limit: 50 })
    ai.value = page.ai
    if (id === deviceId.value) chats.value = id ? page.items : []
  } catch (e) { failed(e) }
}
async function loadChat() {
  const id = chatId.value
  if (!id) return
  const now = await getPosChat(id)
  if (id !== chatId.value) return // another one was opened meanwhile
  const grew = JSON.stringify(now.questions) !== JSON.stringify(chat.value?.questions)
  chat.value = now
  if (grew) {
    loadPlans().catch(() => {}) // the number on the tab
    await nextTick()
    talk.value?.lastElementChild?.scrollIntoView({ block: 'nearest' })
  }
}
async function openChat(id) {
  chatId.value = id || ''
  chat.value = null
  try { await loadChat() } catch (e) { failed(e) }
}
async function send() {
  const text = question.value.trim()
  if (!text || sending.value || running.value) return
  const id = deviceId.value
  sending.value = true
  try {
    if (chatId.value) {
      await askPosChat(chatId.value, text)
    } else {
      const made = await startPosChat(id, text)
      if (id !== deviceId.value) return
      chatId.value = made.id
      loadChats()
    }
    question.value = ''
    await loadChat()
  } catch (e) { failed(e) } finally { sending.value = false }
}

// --- approvals and history -----------------------------------------------
const plans = ref([])
const history = ref([])
const everywhere = ref(false)
const status = ref('')
const cursors = ref([''])
const nextCursor = ref('')
const total = ref(null)
const limit = ref(20)
const loadingHistory = ref(false)
const details = ref(null)
const detailsOpen = ref(false)

async function loadPlans() {
  // Oldest first: a new one comes at the end and never moves the button that
  // somebody is about to press.
  plans.value = (await getPosCommands({ status: 'PLANNED', limit: 100 })).items.reverse()
}
let historyRound = 0
async function loadHistory() {
  const now = ++historyRound
  loadingHistory.value = true
  try {
    const page = await getPosCommands({ device_id: everywhere.value ? '' : deviceId.value, status: status.value, limit: limit.value, cursor: cursors.value.at(-1) })
    if (now !== historyRound) return // another list was asked for meanwhile
    history.value = page.items
    nextCursor.value = page.next_cursor || ''
    total.value = page.total ?? null
  } catch (e) { failed(e) } finally { if (now === historyRound) loadingHistory.value = false }
}
function firstPage() {
  cursors.value = ['']
  loadHistory()
}
async function showDetails(row) {
  try {
    details.value = await getPosCommand(row.command_id)
    detailsOpen.value = true
  } catch (e) { failed(e) }
}
async function reloadDetails() {
  const id = details.value.command_id
  try {
    const now = await getPosCommand(id)
    if (details.value.command_id === id) details.value = now // else another one was opened meanwhile
  } catch (e) { failed(e) }
  loadHistory()
}
async function showChatOf(row) {
  if (row.device_id !== deviceId.value) {
    if (!devices.value.some((d) => d.device_id === row.device_id)) await loadDevices()
    await pickDevice(row.device_id)
  }
  tab.value = 'ask'
  openChat(row.agent_key_id)
}

// --- keeping it current --------------------------------------------------
// Quietly: the next round tries again, and a message each time would only be
// in the way.
let timer = null
let round = 0
async function tick() {
  if (!document.hidden) {
    const openCommand = (chat.value?.commands || []).some((c) => !c.final)
    const jobs = []
    if (tab.value === 'ask' && (running.value || (openCommand && round % 2 === 0))) jobs.push(loadChat())
    if (round % (tab.value === 'approvals' ? 3 : 8) === 0) jobs.push(loadPlans(), loadDevice())
    round++
    await Promise.allSettled(jobs)
  }
  if (timer !== null) timer = setTimeout(tick, 1500)
}
function refresh() {
  Promise.allSettled([loadPlans(), loadDevice(), loadChat()])
  if (tab.value === 'history') loadHistory()
}

onMounted(async () => {
  timer = 0
  tick()
  await Promise.all([loadDevices(), loadChats()])
  if (devices.value.length === 1 && !deviceId.value) pickDevice(devices.value[0].device_id)
})
onUnmounted(() => {
  clearTimeout(timer)
  timer = null
})
</script>

<style scoped>
.command-center { padding: 20px; max-width: 1100px; box-sizing: border-box; }
.top, .bar { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; margin-bottom: 12px; }
.bar { margin: 12px 0; }
.restaurant { flex: 1 1 260px; max-width: 480px; }
.earlier { flex: 1 1 260px; max-width: 480px; }
.status { width: 180px; }
.muted { color: #606266; font-size: 13px; }
.privacy { flex: 1 1 260px; }
.said { margin: 12px 0; padding: 12px; border: 1px solid #e4e7ed; border-radius: 6px; background: #fff; overflow-wrap: anywhere; }
.said bdi { white-space: pre-wrap; }
.mine { background: #ecf5ff; }
.working { min-height: 48px; color: #606266; }
.problem { color: #c03639; }
.el-alert { margin-bottom: 12px; }
</style>
