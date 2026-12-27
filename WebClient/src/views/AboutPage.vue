<script setup>
const links = [
  { icon: '🌐', name: 'about.website', url: 'https://desk.dialpos.com' },
  { icon: '🔗', name: 'about.dialpos', url: 'https://dialpos.com' },
  { icon: '🏢', name: 'about.company', url: 'https://www.kdny.net' },
  { icon: '✉️', name: 'about.contact', url: 'https://dialpos.com/contact' },
]
</script>

<template>
  <div>
    <h2 class="page-title">{{ $t('about.title') }}</h2>

    <div class="card">
      <div class="about-logo">
        <div class="about-logo-icon"><img src="/images/logo.png" alt="" /></div>
        <div>
          <div class="about-app-name">DialPOS Support</div>
          <div class="about-publisher">{{ $t('about.publisher') }}</div>
        </div>
      </div>
      <div class="separator"></div>
      <p class="about-desc">{{ $t('about.tagline') }}</p>
      <p class="about-desc">{{ $t('about.desc') }}</p>
    </div>

    <div class="card">
      <div class="card-title">{{ $t('about.links') }}</div>
      <a v-for="link in links" :key="link.url" class="link-item" :href="link.url" target="_blank" rel="noopener">
        <div class="link-icon">{{ link.icon }}</div>
        <div class="link-info">
          <div class="link-title">{{ $t(link.name) }}</div>
          <div class="link-url">{{ link.url }}</div>
        </div>
        <span class="link-arrow">→</span>
      </a>
      <a class="link-item" href="THIRD_PARTY_LICENSES.txt" target="_blank">
        <div class="link-icon">📄</div>
        <div class="link-info">
          <div class="link-title">{{ $t('about.licenses') }}</div>
        </div>
        <span class="link-arrow">→</span>
      </a>
    </div>
  </div>
</template>

<style scoped>
.about-logo { display: flex; align-items: center; gap: 16px; margin-bottom: 20px; }
.about-logo-icon { width: 56px; height: 56px; border-radius: 12px; overflow: hidden; }
.about-logo-icon img { width: 100%; height: 100%; object-fit: cover; }
.about-app-name { font-size: 22px; font-weight: 700; }
.about-publisher { font-size: 14px; color: var(--text-secondary); margin-top: 2px; }
.about-desc { font-size: 14px; line-height: 1.6; color: var(--text-secondary); margin-bottom: 16px; }
.separator { height: 1px; background: var(--border); margin: 16px 0; }

.link-item { display: flex; align-items: center; gap: 12px; padding: 12px; border-radius: var(--radius); cursor: pointer; transition: background 0.15s; text-decoration: none; color: var(--text-primary); }
.link-item:hover { background: var(--hover); }
.link-icon { width: 32px; height: 32px; border-radius: 8px; background: var(--accent-soft); display: flex; align-items: center; justify-content: center; font-size: 16px; flex-shrink: 0; }
.link-info { flex: 1; }
.link-title { font-size: 14px; font-weight: 500; }
.link-url { font-size: 12px; color: var(--text-secondary); margin-top: 2px; }
.link-arrow { color: var(--text-secondary); font-size: 14px; }
</style>
