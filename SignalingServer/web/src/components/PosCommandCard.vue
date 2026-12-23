<template>
  <!-- A command as the server has it. Whoever approves must see the real values
       and the words of the POS, never the AI's description of them. -->
  <el-card shadow="never" class="pos-command">
    <div class="head">
      <strong>{{ command.title || command.action }}</strong>
      <el-tag :type="tagType" size="small">{{ statusText }}</el-tag>
      <span v-if="restaurant" class="muted">{{ restaurant }}</span>
    </div>
    <dl>
      <dt>{{ t('commandCenter.values') }}</dt>
      <dd>
        <span v-if="!values.length" class="muted">{{ t('commandCenter.noValues') }}</span>
        <div v-for="[name, value] in values" :key="name" class="value">
          <span class="muted">{{ name }}</span> <bdi>{{ value }}</bdi>
        </div>
      </dd>
      <template v-if="message">
        <dt>{{ messageLabel }}</dt>
        <dd><bdi>{{ message }}</bdi></dd>
      </template>
      <template v-if="warnings.length">
        <dt>{{ t('commandCenter.warnings') }}</dt>
        <dd class="warning"><div v-for="(w, i) in warnings" :key="i"><bdi>{{ w }}</bdi></div></dd>
      </template>
      <dt>{{ t('commandCenter.askedBy') }}</dt>
      <dd>{{ askedBy(command, t) }}</dd>
      <template v-if="command.approved_by">
        <dt>{{ t('commandCenter.approvedBy') }}</dt>
        <dd>{{ command.approved_by }}, {{ when(command.approved_at) }}</dd>
      </template>
      <template v-if="command.cancel_requested_by">
        <dt>{{ t('commandCenter.cancelledBy') }}</dt>
        <dd>{{ command.cancel_requested_by }}</dd>
      </template>
      <template v-if="command.answer && command.answer.result !== undefined">
        <dt>{{ t('commandCenter.result') }}</dt>
        <dd><pre>{{ JSON.stringify(command.answer.result, null, 2) }}</pre></dd>
      </template>
    </dl>
    <div v-if="!command.final" class="foot">
      <span class="muted">
        {{ t('commandCenter.waitsUntil', { time: when(command.expires_at) }) }}
        <template v-if="command.store_approval && command.status === 'PLANNED'"> · {{ t('commandCenter.storeApproval') }}</template>
      </span>
      <template v-if="command.status === 'PLANNED'">
        <el-button size="small" :disabled="busy" @click="cancel">{{ t('commandCenter.reject') }}</el-button>
        <el-button type="primary" size="small" :loading="busy" @click="approve">{{ t('commandCenter.approve') }}</el-button>
      </template>
      <el-button v-else-if="!command.dry_run" size="small" :loading="busy" @click="cancel">{{ t('commandCenter.cancelCommand') }}</el-button>
    </div>
  </el-card>
</template>

<script setup>
import { computed, h, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { ElMessage, ElMessageBox } from 'element-plus'
import { approvePosCommand, cancelPosCommand } from '../api/pos.js'
import { askedBy, posStatusType, visible, when } from '../utils/pos.js'

const props = defineProps({
  command: { type: Object, required: true },
  restaurant: { type: String, default: '' },
})
const emit = defineEmits(['changed'])
const { t } = useI18n()
const busy = ref(false)

const text = (v) => visible(typeof v === 'string' ? v : JSON.stringify(v))
const values = computed(() => Object.entries(props.command.parameters || {}).map(([k, v]) => [visible(k), text(v)]))
const message = computed(() => (props.command.message || '').split('\n').map(visible).join('\n'))
// A plan carries the words of its test run, and those read as if it had happened.
const messageLabel = computed(() => t(props.command.status === 'PLANNED' ? 'commandCenter.afterApproval' : 'commandCenter.posSays'))
const warnings = computed(() => {
  const w = props.command.warnings
  return w == null ? [] : (Array.isArray(w) ? w : [w]).map(text)
})
const tagType = computed(() => posStatusType(props.command.status))
const statusText = computed(() => (props.command.dry_run && props.command.status === 'SUCCEEDED'
  ? t('commandCenter.testWorks')
  : t('commandCenter.statuses.' + props.command.status)))

async function act(call, done, id = props.command.command_id) {
  busy.value = true
  try {
    done(await call(id))
  } catch (e) {
    ElMessage.error(e.message)
  } finally {
    busy.value = false
    emit('changed')
  }
}
// Asks again, with everything that counts: the list can move while somebody is
// about to press a button.
async function approve() {
  const { command_id: id, title, action } = props.command
  const lines = [
    [t('commandCenter.restaurant'), props.restaurant],
    [t('commandCenter.command'), title || action],
    ...values.value,
    [t('commandCenter.afterApproval'), message.value],
    ...warnings.value.map((w) => [t('commandCenter.warnings'), w]),
  ].filter(([, value]) => value)
  try {
    await ElMessageBox.confirm(
      h('div', lines.map(([name, value], i) => h('div', { key: i, style: 'overflow-wrap: anywhere; white-space: pre-wrap' }, [`${name}: `, h('bdi', { style: 'font-weight: 600' }, value)]))),
      t('commandCenter.approveTitle'),
      { confirmButtonText: t('commandCenter.approve'), cancelButtonText: t('common.back') },
    )
  } catch { return }
  act(approvePosCommand, () => ElMessage.success(t('commandCenter.approved')), id)
}
const cancel = () => act(cancelPosCommand, (c) => (c.final
  ? ElMessage.success(t('commandCenter.cancelled'))
  : ElMessage.warning(t('commandCenter.cancelling'))))
</script>

<style scoped>
.pos-command { margin: 8px 0; }
.head { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
.muted { color: #606266; font-size: 13px; }
dl { display: grid; grid-template-columns: max-content 1fr; gap: 6px 16px; margin: 12px 0; font-size: 14px; }
dt { color: #606266; }
dd { margin: 0; min-width: 0; overflow-wrap: anywhere; white-space: pre-wrap; }
.warning { color: #b25e00; }
.foot { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
.foot .muted { flex: 1 1 200px; }
.foot .el-button { margin: 0; }
pre { max-height: 320px; overflow: auto; margin: 0; font-size: 12px; }
@media (max-width: 767px) { dl { grid-template-columns: 1fr; gap: 2px; } dd { margin-bottom: 8px; } }
</style>
