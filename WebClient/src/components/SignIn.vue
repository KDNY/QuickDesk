<template>
  <main class="sign-in">
    <form class="card sign-in-card" @submit.prevent="submit">
      <img src="/images/logo.png" alt="" width="64" height="64" />
      <h1>DialPOS Support</h1>
      <p class="card-subtitle">{{ $t('user.intro') }}</p>
      <div class="form-group">
        <label for="username">{{ $t('user.username') }}</label>
        <input id="username" v-model="username" class="form-input" type="text" autocomplete="username"
               autocapitalize="none" spellcheck="false" required autofocus />
      </div>
      <div class="form-group">
        <label for="password">{{ $t('user.password') }}</label>
        <input id="password" v-model="password" class="form-input" type="password" autocomplete="current-password" required />
      </div>
      <p v-if="error || notice" class="hint error" role="alert">{{ error || notice }}</p>
      <button class="btn btn-primary btn-full" :disabled="loading">{{ loading ? '...' : $t('user.login') }}</button>
      <p class="hint">{{ $t('user.help') }}</p>
    </form>
    <LangSelect />
  </main>
</template>

<script setup>
import { ref } from 'vue'
import { useI18n } from 'vue-i18n'
import LangSelect from './LangSelect.vue'
import { userApi } from '../../js/api/user-api.js'
import { apiError } from '../utils/apiError'

defineProps({ notice: { type: String, default: '' } })
const emit = defineEmits(['success'])
const { t } = useI18n()

const username = ref('')
const password = ref('')
const loading = ref(false)
const error = ref('')

async function submit() {
  if (loading.value) return
  loading.value = true
  error.value = ''
  const r = await userApi.login(username.value.trim(), password.value)
  loading.value = false
  if (r.ok) emit('success')
  else error.value = apiError(t, r)
}
</script>

<style scoped>
.sign-in { height: 100dvh; overflow-y: auto; padding: 24px 16px; display: flex; flex-direction: column; align-items: center; }
.sign-in-card { width: 100%; max-width: 400px; padding: 32px; margin-top: auto; }
.sign-in-card img { display: block; margin: 0 auto 12px; }
h1 { font-size: 24px; text-align: center; margin-bottom: 6px; }
.card-subtitle { text-align: center; margin-bottom: 24px; }
.hint { margin: 0 0 12px; font-size: 13px; }
.hint:last-child { margin: 16px 0 0; text-align: center; }
.lang-select { width: auto; margin-bottom: auto; }
</style>
