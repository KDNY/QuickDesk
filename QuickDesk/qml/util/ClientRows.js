.pragma library
.import "DeviceSort.js" as DeviceSort

// Rows for the dashboard's client list: one per registered device, without
// this PC itself. Online first, then restaurant (unnamed last), then station.
// `query`: every word must occur in the restaurant, station or device ID.
function clientRows(devices, ownDeviceId, query) {
    var byId = {};
    Array.prototype.forEach.call(devices || [], function(d) {
        var id = DeviceSort.clean(d.device_id);
        if (!id || id === ownDeviceId) return;
        byId[id] = {
            deviceId: id,
            restaurant: DeviceSort.clean(d.restaurant_name),
            station: DeviceSort.clean(d.station_name) || DeviceSort.clean(d.remark) || DeviceSort.clean(d.device_name),
            online: d.online === true,
            lastSeen: DeviceSort.clean(d.last_seen_at)
        };
    });
    var all = Object.keys(byId).map(function(id) { return byId[id]; });
    var words = DeviceSort.clean(query).toLowerCase().split(/\s+/).filter(Boolean);
    var rows = all.filter(function(r) {
        var text = (r.restaurant + '\n' + r.station + '\n' + r.deviceId).toLowerCase();
        return words.every(function(w) { return text.indexOf(w) >= 0; });
    }).sort(function(a, b) {
        return Number(b.online) - Number(a.online)
            || Number(!a.restaurant) - Number(!b.restaurant)
            || DeviceSort.natural(a.restaurant, b.restaurant)
            || DeviceSort.natural(a.station, b.station)
            || DeviceSort.lexical(a.deviceId, b.deviceId);
    });
    var online = all.filter(function(r) { return r.online; }).length;
    return { rows: rows, total: all.length, online: online, offline: all.length - online };
}
