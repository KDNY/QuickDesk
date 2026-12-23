// Commands for the DialPOS POS and the conversations of the Command Center.
import { authJson } from './auth.js'

const get = (path, params = {}) => {
  const q = new URLSearchParams(Object.entries(params).filter(([, v]) => v !== '' && v != null))
  return authJson(`/v1/admin/${path}${q.size ? '?' + q : ''}`)
}
const post = (path, body) => authJson(`/v1/admin/${path}`, {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(body || {}),
})
const id = encodeURIComponent

export const getPosDevices = (search) => get('devices', { has_pos: 'true', limit: 100, search })
export const getPosDevice = (deviceId) => get(`devices/${id(deviceId)}`)
export const stopPos = (deviceId) => post(`devices/${id(deviceId)}/pos-stop`)

export const getPosCommands = (params) => get('pos-commands', params)
export const getPosCommand = (commandId) => get(`pos-commands/${id(commandId)}`)
export const approvePosCommand = (commandId) => post(`pos-commands/${id(commandId)}/approve`)
export const cancelPosCommand = (commandId) => post(`pos-commands/${id(commandId)}/cancel`)

export const getPosChats = (params) => get('pos-chats', params)
export const getPosChat = (chatId) => get(`pos-chats/${id(chatId)}`)
export const startPosChat = (deviceId, question) => post('pos-chats', { device_id: deviceId, question })
export const askPosChat = (chatId, question) => post(`pos-chats/${id(chatId)}/questions`, { question })
