// How commands for the POS are shown.

const types = { SUCCEEDED: 'success', REJECTED: 'danger', PLANNED: 'warning', WAITING: 'warning', UNKNOWN: 'warning', QUEUED: 'primary', SENT: 'primary' }

export const posStatusType = (status) => types[status] || 'info'

// Who asked, and with which AI agent.
export const askedBy = (c, t) => [c.requested_by, c.agent && t('commandCenter.via', { agent: c.agent })].filter(Boolean).join(' ')

// Characters that can't be seen, or that turn the text around, as \u{…}: whoever
// approves a plan must see all of it.
export const visible = (text) => text.replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{DI}\u2800]/gu, (c) => `\\u{${c.codePointAt(0).toString(16).toUpperCase()}}`)

export const when = (time) => (time ? new Date(time).toLocaleString() : '-')
