// Opens the session page, which checks the access code itself.
//
// The window has to open during the click: Safari blocks it after an await.
// The access code must not appear in the URL, so it goes into sessionStorage,
// which a window opened from this one gets a copy of. The window needs a new
// name each time: one that is already open keeps its old copy.

import { sessionKey } from '../../js/storage/session-key.js'

export function openRemoteSession({ deviceId, accessCode, name = '', remoteOs = '', save = false }) {
  sessionStorage.setItem(sessionKey(deviceId), JSON.stringify({
    device_id: deviceId,
    access_code: accessCode,
    name,
    remote_os: remoteOs,
    save, // { business, station }: save it to the account once connected
  }))
  const url = `remote.html?${new URLSearchParams({ device: deviceId })}`
  const isMobile = /Android|iPhone|iPad|iPod/i.test(navigator.userAgent)
  if (isMobile || !window.open(url, '_blank')) window.location.href = url
}
