// The text for a failed request: ours when we know the code, else the server's.
export function apiError(t, r) {
  if (r.code === 'TOO_MANY_ATTEMPTS' && r.retryAfter > 0) {
    return t('errors.TOO_MANY_ATTEMPTS_RETRY', { minutes: Math.ceil(r.retryAfter / 60) })
  }
  const key = `errors.${r.code}`
  const text = r.code ? t(key) : key
  return text !== key ? text : r.error || t('toast.networkError')
}
