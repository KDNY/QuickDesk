<template>
  <div>
    <h2 class="page-title">{{ $t('account.title') }}</h2>

      <!-- Change Username -->
      <div class="card">
        <div class="card-title">{{ $t('account.changeUsername') }}</div>
        <div class="form-group">
          <label>{{ $t('account.newUsername') }}</label>
          <input v-model="newUsername" class="form-input" type="text" :placeholder="authState.userInfo?.username" />
        </div>
        <div v-if="msgs.username" :class="['hint', msgs.username.type]">{{ msgs.username.text }}</div>
        <button class="btn btn-primary" :disabled="loading.username || !newUsername" @click="changeUsername">{{ $t('account.save') }}</button>
      </div>

      <!-- Change Password -->
      <div class="card">
        <div class="card-title">{{ $t('account.changePassword') }}</div>
        <div class="form-group">
          <label>{{ $t('account.oldPassword') }}</label>
          <input v-model="oldPassword" class="form-input" type="password" />
        </div>
        <div class="form-group">
          <label>{{ $t('account.newPassword') }}</label>
          <input v-model="newPassword" class="form-input" type="password" />
          <div class="hint">{{ $t('user.passwordHint') }}</div>
        </div>
        <div class="form-group">
          <label>{{ $t('account.confirmPassword') }}</label>
          <input v-model="confirmPassword" class="form-input" type="password" />
        </div>
        <div v-if="msgs.password" :class="['hint', msgs.password.type]">{{ msgs.password.text }}</div>
        <button class="btn btn-primary" :disabled="loading.password" @click="changePassword">{{ $t('account.save') }}</button>
      </div>

      <!-- Change Email -->
      <div class="card">
        <div class="card-title">{{ $t('account.changeEmail') }}</div>
        <div class="form-group">
          <label>{{ $t('account.newEmail') }}</label>
          <input v-model="newEmail" class="form-input" type="email" :placeholder="authState.userInfo?.email || ''" />
        </div>
        <div v-if="msgs.email" :class="['hint', msgs.email.type]">{{ msgs.email.text }}</div>
        <button class="btn btn-primary" :disabled="loading.email || !newEmail" @click="changeEmail">{{ $t('account.save') }}</button>
      </div>
  </div>
</template>

<script setup>
import { ref, inject } from 'vue'
import { useI18n } from 'vue-i18n'
import { userApi } from '../../js/api/user-api.js'
import { updateAuthState } from '../store/auth'
import { apiError } from '../utils/apiError'

const { t } = useI18n()
const showToast = inject('showToast')
const authState = inject('authState')

const newUsername = ref('')
const oldPassword = ref('')
const newPassword = ref('')
const confirmPassword = ref('')
const newEmail = ref('')

const loading = ref({ username: false, password: false, email: false })
const msgs = ref({ username: null, password: null, email: null })

function setMsg(field, text, type = 'error') { msgs.value[field] = { text, type } }
function clearMsg(field) { msgs.value[field] = null }

async function changeUsername() {
  clearMsg('username')
  loading.value.username = true
  try {
    const r = await userApi.changeUsername(newUsername.value)
    if (r.ok) {
      setMsg('username', t('account.success'), 'success')
      // Update stored user info
      const info = authState.userInfo || {}
      info.username = newUsername.value
      newUsername.value = ''
      localStorage.setItem('quickdesk_user_info', JSON.stringify(info))
      updateAuthState()
      showToast(t('account.success'), 'success')
    } else {
      setMsg('username', apiError(t, r))
    }
  } finally { loading.value.username = false }
}

async function changePassword() {
  clearMsg('password')
  if (newPassword.value !== confirmPassword.value) {
    setMsg('password', t('account.passwordMismatch')); return
  }
  loading.value.password = true
  try {
    const r = await userApi.changePassword(oldPassword.value, newPassword.value)
    if (r.ok) {
      setMsg('password', t('account.success'), 'success')
      oldPassword.value = ''; newPassword.value = ''; confirmPassword.value = ''
      showToast(t('account.success'), 'success')
    } else {
      setMsg('password', apiError(t, r))
    }
  } finally { loading.value.password = false }
}

async function changeEmail() {
  clearMsg('email')
  loading.value.email = true
  try {
    const r = await userApi.changeEmail(newEmail.value)
    if (r.ok) {
      setMsg('email', t('account.success'), 'success')
      newEmail.value = ''
      showToast(t('account.success'), 'success')
    } else {
      setMsg('email', apiError(t, r))
    }
  } finally { loading.value.email = false }
}
</script>
