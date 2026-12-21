<template>
  <div>
    <h2 class="page-title">{{ $t('settings.title') }}</h2>

    <div class="card">
      <div class="card-title">{{ $t('settings.video') }}</div>
      <div class="form-group">
        <label>{{ $t('settings.videoCodec') }}</label>
        <p class="card-subtitle">{{ $t('settings.videoCodecDesc') }}</p>
        <select v-model="videoCodec" class="form-input" @change="saveCodec">
          <option value="AV1">AV1</option>
          <option value="VP9">VP9</option>
          <option value="VP8">VP8</option>
          <option value="H264">H264</option>
        </select>
      </div>
    </div>
  </div>
</template>

<script setup>
import { ref, inject } from 'vue'
import { useI18n } from 'vue-i18n'

const { t } = useI18n()
const showToast = inject('showToast')

const videoCodec = ref(localStorage.getItem('quickdesk_video_codec') || 'AV1')

function saveCodec() {
  localStorage.setItem('quickdesk_video_codec', videoCodec.value)
  showToast(t('settings.codecChanged', { codec: videoCodec.value }), 'info')
}
</script>
