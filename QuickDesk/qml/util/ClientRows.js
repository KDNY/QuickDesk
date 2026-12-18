.pragma library
.import "DeviceSort.js" as DeviceSort

// The rows every client list shows, all built from the same account records
// (CloudDeviceManager.myDevices) and keyed by Device ID.

function toRow(d, ownDeviceId) {
    var id = DeviceSort.clean(d.device_id);
    return {
        deviceId: id,
        restaurant: DeviceSort.clean(d.restaurant_name),
        station: DeviceSort.clean(d.station_name) || DeviceSort.clean(d.remark) || DeviceSort.clean(d.device_name),
        online: d.online === true,
        lastSeen: DeviceSort.clean(d.last_seen_at),
        own: id === ownDeviceId,           // this PC: never connect to it
        registered: true,                  // false: a favorite the account has not added
        signedIn: d.logged_in !== false,   // false: signed out on the device, so ask for its password
        password: ''                       // saved with the favorite
    };
}

// Online first, then restaurant (unnamed last), then station.
function compare(a, b) {
    return Number(b.online) - Number(a.online)
        || Number(!a.restaurant) - Number(!b.restaurant)
        || DeviceSort.natural(a.restaurant, b.restaurant)
        || DeviceSort.natural(a.station, b.station)
        || DeviceSort.lexical(a.deviceId, b.deviceId);
}

function indexById(devices, ownDeviceId) {
    var byId = {};
    Array.prototype.forEach.call(devices || [], function(d) {
        var row = toRow(d, ownDeviceId);
        if (row.deviceId) byId[row.deviceId] = row;
    });
    return byId;
}

function values(byId) {
    return Object.keys(byId).map(function(id) { return byId[id]; }).sort(compare);
}

// My Devices: every registered device, this PC included.
function deviceRows(devices, ownDeviceId) {
    return values(indexById(devices, ownDeviceId));
}

// Connected Clients: the same devices without this PC, filtered by `query`:
// every word must occur in the restaurant, station or device ID.
function clientRows(devices, ownDeviceId, query) {
    var all = deviceRows(devices, ownDeviceId).filter(function(r) { return !r.own; });
    var words = DeviceSort.clean(query).toLowerCase().split(/\s+/).filter(Boolean);
    var rows = all.filter(function(r) {
        var text = (r.restaurant + '\n' + r.station + '\n' + r.deviceId).toLowerCase();
        return words.every(function(w) { return text.indexOf(w) >= 0; });
    });
    var online = all.filter(function(r) { return r.online; }).length;
    return { rows: rows, total: all.length, online: online, offline: all.length - online };
}

// My Favorites: names and status come from the registered device; a favorite
// that is not registered only has its own names and no status.
function favoriteRows(favorites, devices, ownDeviceId) {
    var registered = indexById(devices, ownDeviceId);
    var byId = {};
    Array.prototype.forEach.call(favorites || [], function(f) {
        var own = toRow(f, ownDeviceId);
        if (!own.deviceId) return;
        var row = registered[own.deviceId];
        if (!row) {
            row = own;
            row.registered = row.online = false;
        }
        row.station = row.station || own.station;
        row.password = f.access_password || '';
        byId[own.deviceId] = row;
    });
    return values(byId);
}
