<template>
  <div>
    <h2 class="page-title">{{ $t('about.title') }}</h2>

    <div class="card">
      <div class="about-logo">
        <div class="about-logo-icon"><img src="/images/logo.png" alt="" /></div>
        <div>
          <div class="about-app-name">DialPOS Support</div>
        </div>
      </div>
      <div class="separator"></div>
      <p class="about-desc">{{ $t('about.desc') }}</p>
    </div>

    <div class="card">
      <div class="card-title">{{ $t('about.links') }}</div>
      <a class="link-item" href="https://github.com/KDNY/QuickDesk" target="_blank" rel="noopener">
        <div class="link-icon">🌐</div>
        <div class="link-info">
          <div class="link-title">{{ $t('about.sourceCode') }}</div>
          <div class="link-url">github.com/KDNY/QuickDesk</div>
        </div>
        <span class="link-arrow">→</span>
      </a>
      <a class="link-item" href="THIRD_PARTY_NOTICES.md" target="_blank">
        <div class="link-icon">📄</div>
        <div class="link-info">
          <div class="link-title">THIRD_PARTY_NOTICES.md</div>
        </div>
        <span class="link-arrow">→</span>
      </a>
    </div>

    <div class="card">
      <div class="card-title">{{ $t('about.license') }}</div>
      <p class="about-desc" style="margin-bottom:0">{{ $t('about.licenseDesc') }}</p>
    </div>
  </div>
</template>

<style scoped>
.about-logo { display: flex; align-items: center; gap: 16px; margin-bottom: 20px; }
.about-logo-icon { width: 56px; height: 56px; border-radius: 12px; overflow: hidden; }
.about-logo-icon img { width: 100%; height: 100%; object-fit: cover; }
.about-app-name { font-size: 22px; font-weight: 700; }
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
