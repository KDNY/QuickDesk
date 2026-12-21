import { displayName } from './deviceSort.js'

const clean = (v) => (typeof v === 'string' ? v.trim() : '')

// The names shown for a device: business and station, like in the apps.
export function deviceNames(row) {
  const business = clean(row.restaurant_name)
  const station = clean(row.station_name) || (business ? clean(row.device_name) : displayName(row, false))
  return { business, station: station === row.device_id ? '' : station }
}

export function deviceTitle(row) {
  const { business, station } = deviceNames(row)
  return [business, station].filter(Boolean).join(' · ') || row.device_id
}

// Registered devices plus the ones that are only saved, online first.
export function clientRows(devices, favorites) {
  const known = new Set(devices.map((d) => d.device_id))
  const saved = favorites.filter((f) => !known.has(f.device_id))
    .map((f) => ({ ...f, access_code: f.access_password, savedOnly: true }))
  const compare = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' }).compare
  return [...devices, ...saved].sort((a, b) =>
    Number(b.online === true) - Number(a.online === true) || compare(deviceTitle(a), deviceTitle(b)))
}
