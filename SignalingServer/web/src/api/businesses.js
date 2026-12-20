// /v1/admin/businesses/*: the businesses that use this server, their app keys
// and feature switches. Changes need a super admin.

import { authJson } from './auth.js'

const BASE = '/v1/admin/businesses'

// The owner's own business. It can be renamed, but not turned off or deleted.
export const HOME_BUSINESS_ID = 1

// Returns {items, can_email}.
export function getBusinesses() {
  return authJson(BASE)
}

// Returns {business, key}.
export function createBusiness(data) {
  return send(BASE, 'POST', data)
}

export function updateBusiness(id, data) {
  return send(`${BASE}/${id}`, 'PATCH', data)
}

// The server compares name with the stored one before it deletes anything.
export function deleteBusiness(id, name) {
  return send(`${BASE}/${id}`, 'DELETE', { name })
}

export async function getBusinessKeys(id) {
  return (await authJson(`${BASE}/${id}/keys`)).items || []
}

// Returns {item, key}.
export function createBusinessKey(id, label) {
  return send(`${BASE}/${id}/keys`, 'POST', { label })
}

export function updateBusinessKey(id, keyId, data) {
  return send(`${BASE}/${id}/keys/${keyId}`, 'PATCH', data)
}

// The key must be off, and not the only one of the business.
export function deleteBusinessKey(id, keyId) {
  return send(`${BASE}/${id}/keys/${keyId}`, 'DELETE', {})
}

// Returns {key}: the whole key, to show or email it again.
export function revealBusinessKey(id, keyId) {
  return send(`${BASE}/${id}/keys/${keyId}/reveal`, 'POST', {})
}

// Emails the key that is on screen.
export function emailBusinessKey(id, key, email) {
  return send(`${BASE}/${id}/key-emails`, 'POST', { key, email })
}

export function moveDevice(deviceId, businessId) {
  return send(`/v1/admin/devices/${encodeURIComponent(deviceId)}/business`, 'POST', { business_id: businessId })
}

function send(url, method, body) {
  return authJson(url, {
    method,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
}
