"""Exercise the dashboard (RemoteControlPage) and its client list with fake devices.

No server, account or real device is used. Set CLIENT_LIST_SHOTS=<dir> to save
pictures at several window sizes.
"""
import os
import sys
from pathlib import Path

from PySide6.QtCore import QObject, QPointF, Property, Qt, QUrl, Signal, Slot
from PySide6.QtGui import QFont, QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine
from PySide6.QtTest import QTest

from screen_wall_smoke import check

if sys.platform == "win32":  # the offscreen platform has no fonts of its own
    os.environ.setdefault("QT_QPA_FONTDIR", "C:/Windows/Fonts")

PAGES = (Path(__file__).resolve().parents[2] / "QuickDesk/qml/pages").as_uri()


def device(id_, restaurant="", station="", online=False, **extra):
    return {"device_id": id_, "restaurant_name": restaurant, "station_name": station, "online": online,
            "last_seen_at": "2026-12-18T16:58:00Z", **extra}


class Cloud(QObject):
    myDevicesChanged = Signal()
    myFavoritesChanged = Signal()
    syncedChanged = Signal()
    connectionLogsChanged = Signal()
    addDeviceFinished = Signal(str, str)
    clientSaved = Signal(str, str)
    clientDeleted = Signal(str, str)
    stationNamesChanged = Signal()

    def __init__(self):
        super().__init__()
        self.devices, self.favorites, self.logs, self.is_synced = [], [], [], True
        self.adds, self.codes, self.renames, self.deletes, self.unfavorites = [], {}, [], [], []

    myDevices = Property("QVariantList", lambda s: s.devices, notify=myDevicesChanged)
    myFavorites = Property("QVariantList", lambda s: s.favorites, notify=myFavoritesChanged)
    connectionLogs = Property("QVariantList", lambda s: s.logs, notify=connectionLogsChanged)
    synced = Property(bool, lambda s: s.is_synced, notify=syncedChanged)
    names, saves = ("", ""), 0
    restaurantName = Property(str, lambda s: s.names[0], notify=stationNamesChanged)
    stationName = Property(str, lambda s: s.names[1], notify=stationNamesChanged)

    @Slot(str, str)
    def saveStationNames(self, restaurant, station):
        self.names = (restaurant.strip(), station.strip())
        self.saves += 1
        self.stationNamesChanged.emit()

    def show(self, devices):
        self.devices = devices
        self.myDevicesChanged.emit()

    @Slot(str, str)
    def addDevice(self, id_, code):
        self.adds.append((id_, code))

    @Slot(str, "QVariantMap")
    def renameClient(self, id_, names):
        self.renames.append((id_, names))

    @Slot(str)
    def deleteClient(self, id_):
        self.deletes.append(id_)

    @Slot(str)
    def removeFavorite(self, id_):
        self.unfavorites.append(id_)

    @Slot(str, result=str)
    def getDeviceAccessCode(self, id_):
        return self.codes.get(id_, "")

    @Slot(str, result=str)
    def getDeviceDisplayName(self, id_):
        return id_


class Account(QObject):
    loginStateChanged = Signal()
    loginSuccess = Signal()
    logged_in = False
    isLoggedIn = Property(bool, lambda s: s.logged_in, notify=loginStateChanged)
    smsEnabled = Property(bool, lambda s: False, constant=True)


class Host(QObject):
    clientListChanged = Signal()
    refreshAccessCodeResult = Signal(bool, str, str)
    viewers, kicked = [], []
    clientIds = Property("QStringList", lambda s: s.viewers, notify=clientListChanged)

    @Slot(str, result=str)
    def getClientDeviceId(self, id_):
        return ""

    @Slot(str)
    def kickClient(self, id_):
        self.kicked.append(id_)


class Client(QObject):
    connectionStateChanged = Signal(str, str, "QVariantMap")
    errorOccurred = Signal(str, str, str)


class History(QObject):
    changed = Signal()
    deviceList = Property("QVariantList", lambda s: [], notify=changed)

    @Slot(str, result=str)
    def getDevicePassword(self, id_):
        return "saved-password"


cloud, account, host, client, history = Cloud(), Account(), Host(), Client(), History()


class Controller(QObject):
    changed = Signal()
    deviceId = Property(str, lambda s: "100000099", notify=changed)
    accessCode = Property(str, lambda s: "000000", notify=changed)
    nextAccessCodeRefreshTime = Property(str, lambda s: "", notify=changed)
    signalingState = Property(str, lambda s: "connected", notify=changed)
    cloudDeviceManager = Property(QObject, lambda s: cloud, constant=True)
    authManager = Property(QObject, lambda s: account, constant=True)
    hostManager = Property(QObject, lambda s: host, constant=True)
    clientManager = Property(QObject, lambda s: client, constant=True)
    remoteDeviceManager = Property(QObject, lambda s: history, constant=True)


RESTAURANTS = [
    device("100000003", "Golden Wok", "Main POS", True),
    device("100000001", "PURE Thai Cookhouse", "Main POS", True),
    device("100000002", "PURE Thai Cookhouse", "Customer Display", True),
    device("100000005", "Bella Napoli", "Bar POS", False),
    device("100000004", "PURE Thai Cookhouse", "Station 10", False),
    device("100000006", "PURE Thai Cookhouse", "Station 2", False),
    device("100000007", "", "", False, device_name="Old tablet"),
    device("100000099", "Support desk", "This PC", True),
]


def items(root, name):
    found = [root] if root.objectName() == name else []
    for child in root.childItems():
        found += items(child, name)
    return found


def texts(root):
    out = [root.property("text")] if root.metaObject().className().startswith("QQuickText") and root.isVisible() else []
    for child in root.childItems():
        out += texts(child)
    return out


if __name__ == "__main__":
    app = QGuiApplication(sys.argv)
    app.setFont(QFont("Segoe UI"))
    engine = QQmlEngine()
    controller = Controller()
    engine.rootContext().setContextProperty("fakeController", controller)
    component = QQmlComponent(engine)
    component.setData(f"""
        import QtQuick
        import QtQuick.Controls
        import "{PAGES}" as Pages
        import "{PAGES}/../component"
        ApplicationWindow {{
            width: 1180; height: 700
            property var asked: []
            property var toasts: []
            property alias theme: themeProxy.value
            QtObject {{ id: themeProxy; property int value: Theme.currentTheme; onValueChanged: Theme.currentTheme = value }}
            Pages.RemoteControlPage {{
                objectName: "page"
                anchors.fill: parent
                mainController: fakeController
                onConnectRequested: function(id, password) {{ asked.push(id + "/" + password) }}
                onShowToast: function(message, type) {{ toasts.push(message) }}
            }}
        }}
    """.encode(), QUrl("file:///quickdesk-client-list-smoke.qml"))
    window = component.create()
    check(window is not None, component.errorString())
    window.show()
    QTest.qWait(100)
    root = window.contentItem()
    shots = os.environ.get("CLIENT_LIST_SHOTS")

    def one(name):
        found = items(root, name)
        check(len(found) == 1, f"expected one {name}, found {len(found)}")
        return found[0]

    def rows():
        shown = sorted((r for r in items(root, "clientRow") if r.isVisible()), key=lambda r: r.y())
        return [texts(r)[:4] for r in shown]

    def ids():
        return [r[2] for r in rows()]

    def click(item, double=False):
        at = item.mapToScene(QPointF(min(item.width() / 2, 200), item.height() / 2)).toPoint()
        QTest.mouseMove(window, at)
        QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, at)
        if double:
            QTest.mouseDClick(window, Qt.LeftButton, Qt.NoModifier, at)
        QTest.qWait(50)

    def row(id_):
        return next(r for r in items(root, "clientRow") if r.isVisible() and id_ in texts(r))

    def shoot(name, width, height):
        window.resize(width, height)
        QTest.qWait(250)
        if shots:
            window.grabWindow().save(str(Path(shots) / f"{name}.png"))

    # --- layout: nothing left of the old panel, list fills the right column
    page_text = texts(root)
    check("Connected Clients" in page_text and "Host Information" in page_text and "Connect to Remote" in page_text,
          "the three dashboard parts are there")
    check("My Remote Connections" not in page_text, "My Remote Connections is gone")
    panel = one("dashboardClients")

    # --- signed out: no devices, a way to sign in
    cloud.show(RESTAURANTS)
    QTest.qWait(50)
    check(rows() == [], "signed out shows no devices")
    check(one("clientSignIn").isVisible(), "signed out offers sign-in")
    shoot("signed-out", 1180, 700)
    account.logged_in = True
    account.loginStateChanged.emit()
    QTest.qWait(50)

    # --- order, columns, totals, this PC left out
    check(ids() == ["100000003", "100000002", "100000001", "100000005", "100000006", "100000004", "100000007"],
          f"online first, then restaurant, then station (natural numbers): {ids()}")
    check(rows()[0] == ["Golden Wok", "Main POS", "100000003", "Online"], f"four columns: {rows()[0]}")
    check(rows()[-1] == ["\u2014", "Old tablet", "100000007", "Offline"], f"fallback name: {rows()[-1]}")
    check(one("clientOnlineTotal").property("text") == "Online: 3", "online total")
    check(one("clientOfflineTotal").property("text") == "Offline: 4", "offline total")

    # --- sizes: minimum, normal, maximized; ID and status always readable
    # (the page is the window minus the side menu: 900 - 48 at the minimum size)
    for name, width, height in (("minimum", 852, 560), ("normal", 1180, 700), ("maximized", 1920, 1000)):
        shoot(name, width, height)
        check(abs(panel.x() + panel.width() - (window.width() - 16)) < 1 and abs(panel.height() - (window.height() - 32)) < 1,
              f"{name}: the list fills the right column")
        for r in items(root, "clientRow"):
            names, id_, status, actions = next(c for c in r.childItems() if len(c.childItems()) == 4).childItems()
            check(actions.x() + actions.width() <= r.width() and id_.width() >= id_.property("contentWidth"),
                  f"{name}: device ID, status and buttons fit")
            check(min(t.width() for t in names.childItems()) >= 110, f"{name}: name columns usable")
    shoot("normal", 1180, 700)

    window.setProperty("theme", 1)
    shoot("light", 1180, 700)
    window.setProperty("theme", 0)

    # --- duplicates
    cloud.show(RESTAURANTS + [device("100000003", "Golden Wok", "Main POS", True)])
    QTest.qWait(50)
    check(len(ids()) == 7 and len(set(ids())) == 7, "no duplicate rows")

    # --- search
    search = one("clientSearch")
    for query, expected in (("golden", ["100000003"]), ("pure display", ["100000002"]), ("00005", ["100000005"]),
                            ("station 2", ["100000006", "100000002"][:1]), ("zzz", [])):
        search.setProperty("text", query)
        QTest.qWait(50)
        check(ids() == expected, f"search {query!r}: {ids()}")
        check(one("clientOnlineTotal").property("text") == "Online: 3", "totals ignore the search")
    check(one("clientEmpty").isVisible(), "no match is explained")
    search.setProperty("text", "")
    QTest.qWait(50)

    # --- double-click: connects with the account's access code; without one it
    # fills in the ID and asks for the password; offline does nothing
    page = one("page")
    password = next(f for f in page.findChildren(QObject) if f.property("placeholderText") == "Enter access password")
    selector = next(f for f in page.findChildren(QObject) if f.property("placeholderText") == "Enter 9-digit device ID"
                    and f.property("deviceId") is not None)
    connect = next(b for b in page.findChildren(QObject) if b.property("connectingState") is not None)
    cloud.codes["100000003"] = "fake-code"
    click(row("100000003"), double=True)
    check(window.property("asked").toVariant() == ["100000003/fake-code"], "double-click connects a device of the account")
    check(selector.property("deviceId") == "100000003", "its Device ID is filled in")
    connect.setProperty("connectingState", False)
    password.setProperty("text", "old-device-password")
    click(row("100000001"), double=True)
    check(selector.property("deviceId") == "100000001", "double-click fills the Device ID")
    check(password.property("text") == "" and password.property("activeFocus"), "the password must still be typed")
    check(not connect.property("enabled") and len(window.property("asked").toVariant()) == 1, "nothing connects without it")
    click(row("100000005"), double=True)
    check(selector.property("deviceId") == "100000001", "an offline device is not filled in")
    check("This device is offline" in window.property("toasts").toVariant(), "offline is explained")

    # --- live changes keep scroll position and selection
    many = [device(str(200000000 + i), f"Restaurant {i // 3 + 1}", f"Station {i % 3 + 1}", i % 2 == 0) for i in range(60)]
    cloud.show(many)
    QTest.qWait(100)
    view, bar = one("clientList"), one("clientScrollBar")
    check(view.property("count") == 60 and bar.isVisible(), "60 devices scroll")
    view.setProperty("contentY", 400)
    before = items(root, "clientRow")[5]
    many[0]["online"] = False
    cloud.show(list(many))
    QTest.qWait(50)
    check(view.property("contentY") == 400, "a status change keeps the scroll position")
    check(before in items(root, "clientRow"), "rows are updated in place")
    check(one("clientOnlineTotal").property("text") == "Online: 29", "totals follow a disconnect")
    shoot("many", 1180, 700)
    cloud.show(many + [device("300000000", "New Place", "Main POS", True)])
    QTest.qWait(50)
    check(view.property("contentY") == 400, "a new device keeps the scroll position")
    cloud.show(many[:2])
    QTest.qWait(50)
    check(view.property("contentY") == 0 and not bar.isVisible(), "a short list does not stay scrolled away")

    # --- lost server connection: list stays, with a warning
    check(not one("clientSyncNotice").isVisible(), "no warning while in sync")
    cloud.is_synced = False
    cloud.syncedChanged.emit()
    QTest.qWait(50)
    check(one("clientSyncNotice").isVisible() and len(ids()) == 2, "devices stay listed while reconnecting")
    cloud.is_synced = True
    cloud.syncedChanged.emit()

    # --- add client: needs ID and code; server errors are explained; code is wiped
    click(one("clientAdd"))
    QTest.qWait(250)
    overlay = root.parentItem() or root

    def field(name):
        return next(o for o in window.findChildren(QObject) if o.objectName() == name)

    check(field("addClientId").property("text") == "100000001", "Add client starts from the typed Device ID")
    check(not field("addClientSubmit").property("enabled"), "cannot add without an access code")
    field("addClientCode").setProperty("text", "123456")
    if shots:
        window.grabWindow().save(str(Path(shots) / "add-client.png"))
    QTest.keyClick(window, Qt.Key_Return)
    QTest.qWait(50)
    check(cloud.adds == [("100000001", "123456")], f"sends ID and code once: {cloud.adds}")
    check(not field("addClientSubmit").property("enabled"), "no double submit")
    cloud.addDeviceFinished.emit("100000001", "INVALID_CODE")
    check("not correct" in field("addClientError").property("text"), "a wrong code is explained")
    cloud.addDeviceFinished.emit("100000001", "")
    QTest.qWait(300)
    check(field("addClientCode").property("text") == "", "the code is wiped after adding")
    check("Device 100000001 added" in window.property("toasts").toVariant(), "adding is confirmed")
    check(cloud.renames == [], "without typed names the device keeps its own")

    # --- add client with names: they are saved once the device is added
    click(one("clientAdd"))
    QTest.qWait(250)
    check(field("addClientRestaurant").property("text") == "", "names start empty")
    field("addClientCode").setProperty("text", "123456")
    field("addClientRestaurant").setProperty("text", " Golden Wok ")
    field("addClientStation").setProperty("text", "Server")
    QTest.qWait(50)
    if shots:
        window.grabWindow().save(str(Path(shots) / "add-client-names.png"))
    typed = {"restaurant_name": "Golden Wok", "station_name": "Server"}
    QTest.keyClick(window, Qt.Key_Return)
    check(cloud.renames == [], "names wait for the device")
    cloud.addDeviceFinished.emit("100000001", "")
    check(cloud.renames == [("100000001", typed)], f"both names are sent: {cloud.renames}")
    check(not field("addClientSubmit").property("enabled"), "still busy while the names are saved")
    cloud.clientSaved.emit("100000001", "NETWORK")
    check("was added, but" in field("addClientError").property("text"), "unsaved names are explained")
    field("addClientRestaurant").setProperty("text", "")
    QTest.keyClick(window, Qt.Key_Return)
    cloud.addDeviceFinished.emit("100000001", "")
    check(cloud.renames[-1] == ("100000001", {"station_name": "Server"}), "an empty name is not sent")
    cloud.clientSaved.emit("100000001", "")
    QTest.qWait(300)
    check(window.property("toasts").toVariant().count("Device 100000001 added") == 2, "adding with names is confirmed")

    # --- restaurant and station of this PC
    save = one("saveStationNames")
    check(not save.isVisible(), "nothing to save until a name is typed")
    click(one("restaurantName"))
    for key in "Golden Wok ":
        QTest.keyClick(window, key)
    click(one("stationName"))
    for key in "Till 1":
        QTest.keyClick(window, key)
    QTest.qWait(50)
    check(save.isVisible(), "typed names can be saved")
    shoot("names-typed", 1180, 700)
    shoot("names-typed-minimum", 852, 560)
    click(save)
    check(cloud.names == ("Golden Wok", "Till 1"), f"both names are saved: {cloud.names}")
    check(one("restaurantName").property("text") == "Golden Wok" and not save.isVisible(), "the saved names are shown")
    check("Names saved" in window.property("toasts").toVariant(), "saving is confirmed")
    click(one("stationName"))
    QTest.keyClick(window, Qt.Key_Return)
    check(cloud.saves == 1, "Enter without a change saves nothing")
    QTest.keyClick(window, Qt.Key_End)
    QTest.keyClick(window, "0")
    QTest.keyClick(window, Qt.Key_Return)
    QTest.qWait(50)
    check(cloud.names == ("Golden Wok", "Till 10"), f"Enter saves a change: {cloud.names}")
    cloud.saveStationNames("PURE Thai Cookhouse", "Front counter")
    QTest.qWait(50)
    shoot("names-saved", 1180, 700)
    halves = one("restaurantName"), one("stationName")
    check(abs(halves[0].width() - halves[1].width()) < 1, "both fields are equally wide")

    # --- someone viewing this PC can still be disconnected
    check(items(root, "viewerRow") == [], "no viewer row when nobody is connected")
    Host.viewers = ["viewer-1"]
    host.clientListChanged.emit()
    QTest.qWait(100)
    click(one("viewerDisconnect"))
    check(host.kicked == ["viewer-1"], "a viewer can be disconnected from Host Information")
    shoot("viewer-minimum", 852, 420)
    check(one("dashboardLeft").property("contentHeight") > 420 - 32, "left column scrolls when the window is low")

    # --- sign out empties the list
    account.logged_in = False
    account.loginStateChanged.emit()
    QTest.qWait(50)
    check(rows() == [], "signing out hides the devices")
    window.close()
    print("PASS: dashboard client list")
