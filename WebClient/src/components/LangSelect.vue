<template>
  <select class="lang-select" :value="locale" :aria-label="$t('nav.language')" @change="change">
    <option value="en-US">English</option>
    <option value="zh-CN">中文</option>
  </select>
</template>

<script setup>
import { useI18n } from 'vue-i18n'

const { locale } = useI18n()

function change(e) {
  locale.value = e.target.value
  localStorage.setItem('quickdesk_lang', e.target.value)
  document.documentElement.lang = e.target.value
}
</script>
