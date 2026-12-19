"""Connect, Edit and Delete on Remote Control and Device List, with fake devices.

Both pages show the same account records, like in the app. No server, account or
real device is used. Set CLIENT_LIST_SHOTS=<dir> to save pictures.
"""
import os
import sys
from pathlib import Path

from PySide6.QtCore import QObject, QPointF, Qt, QUrl
from PySide6.QtGui import QFont, QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine
from PySide6.QtTest import QTest

from client_list_smoke import PAGES, Controller, account, cloud, device, items
from screen_wall_smoke import check

THIS_PC = "100000099"
DEVICES = [
    device("100000001", "PURE Thai Cookhouse", "Main POS", True, logged_in=True),
    device("100000002", "PURE Thai Cookhouse", "Bar POS", True, logged_in=False),
    device("100000003", "PURE Thai Cookhouse", "Station 2", False, logged_in=False),
    device("100000004", "Golden Wok", "Main POS", True, logged_in=True),
    device("100000005", "", "", False, remark="Old tablet", device_name="SM-X200"),
    device(THIS_PC, "Support desk", "Office", True, logged_in=True),
]
FAVORITES = [
    {"device_id": "100000001", "device_name": "old label", "access_password": "fav-1"},
    {"device_id": "100000002", "device_name": "", "access_password": ""},
    {"device_id": "900000009", "device_name": "Friend", "access_password": "fav-9",
     "restaurant_name": "Friends Cafe", "station_name": ""},
]


def walk(root):
    yield root
    for child in root.childItems():
        yield from walk(child)


def texts(root):
    """All texts below an item, also on the page that is not in front."""
    out = [root.property("text")] if root.metaObject().className().startswith("QQuickText") else []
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
        ApplicationWindow {{
            width: 1180; height: 700
            property var asked: []
            property var toasts: []
            property bool deviceList: false
            Pages.RemoteControlPage {{
                id: remote
                objectName: "remotePage"
                anchors.fill: parent
                visible: !deviceList
                mainController: fakeController
                onConnectRequested: function(id, password) {{ asked.push(id + "/" + password) }}
                onShowToast: function(message, type) {{ toasts.push(message) }}
            }}
            Pages.DeviceListPage {{
                objectName: "listPage"
                anchors.fill: parent
                visible: deviceList
                mainController: fakeController
                // as MainWindow does
                onConnectToDevice: function(id, code) {{
                    deviceList = false
                    if (code) remote.connectWithCredentials(id, code)
                    else remote.askForPassword(id)
                }}
                onShowToast: function(message, type) {{ toasts.push(message) }}
            }}
        }}
    """.encode(), QUrl("file:///quickdesk-client-actions-smoke.qml"))
    window = component.create()
    check(window is not None, component.errorString())
    window.show()
    root = window.contentItem()
    shots = os.environ.get("CLIENT_LIST_SHOTS")

    def find(name):
        return next(o for o in window.findChildren(QObject) if o.objectName() == name)

    def visible(name):  # each page has its own dialogs
        return next(o for o in window.findChildren(QObject) if o.objectName() == name and o.property("visible"))

    def rows(list_name):
        return sorted((r for r in items(find(list_name), "clientRow") if r.property("row").toVariant()["deviceId"]),
                      key=lambda r: r.y())

    def shown(list_name):
        return [texts(r)[:4] for r in rows(list_name)]

    def row(list_name, id_):
        """The row of a device, scrolled into view."""
        view, found = find(list_name), next(r for r in rows(list_name) if id_ in texts(r))
        top, bottom = found.y(), found.y() + found.height()
        if top < view.property("contentY"):
            view.setProperty("contentY", top)
        elif bottom > view.property("contentY") + view.height():
            view.setProperty("contentY", bottom - view.height())
        QTest.qWait(30)
        return found

    def click(item, double=False, button=Qt.LeftButton):
        at = item.mapToScene(QPointF(min(item.width() / 2, 100), item.height() / 2)).toPoint()
        QTest.mouseMove(window, at)
        QTest.mouseClick(window, button, Qt.NoModifier, at)
        if double:
            QTest.mouseDClick(window, Qt.LeftButton, Qt.NoModifier, at)
        QTest.qWait(60)

    def press(list_name, id_, action):
        click(items(row(list_name, id_), action)[0])
        QTest.qWait(250)

    def shoot(name):
        QTest.qWait(300)
        if shots:
            window.grabWindow().save(str(Path(shots) / f"{name}.png"))

    read = {"asked": 0, "toasts": 0}

    def fresh(name):  # what was added since the last look
        out = list(window.property(name).toVariant())[read[name]:]
        read[name] += len(out)
        return out

    def asked():
        return fresh("asked")

    def toasts():
        return fresh("toasts")

    def device_list(on):
        window.setProperty("deviceList", on)
        QTest.qWait(60)

    CLIENTS, MINE, FAVS = "clientList", "quickdeskMyDevicesList", "quickdeskMyFavoritesList"
    account.logged_in = True
    account.loginStateChanged.emit()
    cloud.codes = {"100000001": "code-1", "100000002": "code-2", "100000004": "code-4", THIS_PC: "code-pc"}
    cloud.devices, cloud.favorites = [dict(d) for d in DEVICES], FAVORITES
    cloud.logs = [{"device_id": "100000001", "status": "success", "duration": 65, "created_at": "2026-12-18T16:58:00Z"}]
    for changed in (cloud.myDevicesChanged, cloud.myFavoritesChanged, cloud.connectionLogsChanged):
        changed.emit()
    device_list(True)
    QTest.qWait(100)

    # --- the same records everywhere, the Device ID once per row
    check(shown(MINE) == [["Golden Wok", "Main POS", "100000004", "Online"],
                          ["PURE Thai Cookhouse", "Bar POS", "100000002", "Online"],
                          ["PURE Thai Cookhouse", "Main POS", "100000001", "Online"],
                          ["Support desk", "Office", THIS_PC, "This PC"],
                          ["PURE Thai Cookhouse", "Station 2", "100000003", "Offline"],
                          ["\u2014", "Old tablet", "100000005", "Offline"]], f"My Devices: {shown(MINE)}")
    check(shown(FAVS) == [["PURE Thai Cookhouse", "Bar POS", "100000002", "Online"],
                          ["PURE Thai Cookhouse", "Main POS", "100000001", "Online"],
                          ["Friends Cafe", "Friend", "900000009", "Unknown"]], f"My Favorites: {shown(FAVS)}")
    check(shown(CLIENTS) == [r for r in shown(MINE) if r[2] != THIS_PC], "Connected Clients: the same without this PC")
    check(all(sum(r[2] in t for t in texts(row(MINE, r[2]))) == 1 for r in shown(MINE)), "the ID is not repeated")
    page_text = texts(find("listPage"))
    check("My Devices (6)" in page_text and "My Favorites (3)" in page_text and "Connection Logs (1)" in page_text
          and "Devices" in page_text, "sections, Connection Logs and the Devices button are still there")
    shoot("devices")

    # --- buttons fit at every size
    for width, height in ((852, 560), (680, 560), (1180, 700), (1920, 1000)):
        window.resize(width, height)
        QTest.qWait(200)
        for on, names in ((True, (MINE, FAVS)), (False, (CLIENTS,))):
            device_list(on)
            for name in names:
                for r in rows(name):
                    for action in ("rowConnect", "rowEdit", "rowDelete"):
                        b = items(r, action)[0]
                        right = b.mapToItem(root, QPointF(b.width(), 0)).x()
                        check(b.isVisible() and b.width() == 28 and right <= width, f"{action} visible at {width} px ({name})")
        if width == 852:
            device_list(True)
            shoot("devices-minimum")
    window.resize(1180, 700)

    # --- connect: only where it can work
    device_list(True)
    usable = {r[2]: items(row(MINE, r[2]), "rowConnect")[0].property("enabled") for r in shown(MINE)}
    check(usable == {"100000004": True, "100000002": True, "100000001": True, THIS_PC: False,
                     "100000003": False, "100000005": False}, f"Connect is off for offline devices and this PC: {usable}")
    press(MINE, "100000001", "rowConnect")
    check(asked() == ["100000001/code-1"] and not window.property("deviceList"), "Connect uses the existing connection")
    selector = next(f for f in find("remotePage").findChildren(QObject)
                    if f.property("placeholderText") == "Enter 9-digit device ID" and f.property("deviceId") is not None)
    password = next(f for f in find("remotePage").findChildren(QObject) if f.property("placeholderText") == "Enter access password")
    check(selector.property("deviceId") == "100000001", "the Device ID is filled in")
    press(CLIENTS, "100000004", "rowConnect")
    check(asked() == ["100000004/code-4"], "Connect on Connected Clients")
    toasts()
    press(CLIENTS, "100000002", "rowConnect")
    check(asked() == [] and selector.property("deviceId") == "100000002" and password.property("text") == ""
          and password.property("activeFocus") and "Enter the access password" in toasts()[0],
          "a device that signed out asks for its password")
    device_list(True)
    press(FAVS, "900000009", "rowConnect")
    check(asked() == ["900000009/fav-9"], "an unregistered favorite uses its saved password")
    device_list(True)
    for id_, message in ((THIS_PC, "This is the PC you are using"), ("100000003", "This device is offline")):
        click(row(MINE, id_), double=True)
        check(asked() == [] and toasts() == [message], f"double-click: {message}")
    device_list(False)
    remote = find("remotePage")
    selector.setProperty("deviceId", THIS_PC)
    password.setProperty("text", "x")
    connect = next(b for b in remote.findChildren(QObject) if b.property("connectingState") is not None)
    connect.setProperty("connectingState", False)
    QTest.qWait(50)
    click(connect)
    check(asked() == [] and toasts() == ["This is the PC you are using"], "typing this PC's own ID does not connect either")

    # --- edit: ID is read-only, only changed names are sent, all lists change
    device_list(True)
    press(MINE, "100000001", "rowEdit")
    restaurant, station = visible("editClientRestaurant"), visible("editClientStation")
    check([restaurant.property("text"), station.property("text"), visible("editClientId").property("text")]
          == ["PURE Thai Cookhouse", "Main POS", "100000001"], "the dialog starts with the current names")
    check("Text" in visible("editClientId").metaObject().className() and not visible("editClientId").inherits("QQuickTextInput"),
          "the Device ID cannot be edited")
    shoot("edit")
    station.setProperty("text", "  Front Counter ")
    click(visible("editClientSave"))
    check(cloud.renames == [("100000001", {"station_name": "Front Counter"})], f"only the changed name: {cloud.renames}")
    check(not visible("editClientSave").property("enabled"), "no double save")
    cloud.clientSaved.emit("100000001", "NETWORK")
    QTest.qWait(60)  # the dialog grows for the message
    check("could not be saved" in visible("editClientError").property("text") and station.isVisible(), "a failed save is explained")
    click(visible("editClientSave"))
    check(len(cloud.renames) == 2, "Save works again after a failure")
    cloud.devices[0]["station_name"] = "Front Counter"
    cloud.myDevicesChanged.emit()
    cloud.clientSaved.emit("100000001", "")
    QTest.qWait(300)
    check(not station.isVisible() and toasts() == ["Client saved"], "saved and closed")
    check(all(["PURE Thai Cookhouse", "Front Counter", "100000001", "Online"] in shown(name) for name in (CLIENTS, MINE, FAVS)),
          "all three lists show the new name")
    press(FAVS, "900000009", "rowEdit")
    click(visible("editClientSave"))
    QTest.qWait(250)
    check(len(cloud.renames) == 2 and not station.isVisible(), "nothing changed: nothing is sent")
    device_list(False)
    press(CLIENTS, "100000004", "rowEdit")
    visible("editClientRestaurant").setProperty("text", "Other")
    click(visible("editClientCancel"))
    QTest.qWait(250)
    check(len(cloud.renames) == 2, "Cancel sends nothing")

    # --- delete: asks first, shows what is deleted
    press(CLIENTS, "100000003", "rowDelete")
    details = [t.property("text") for t in items(root, "deleteClientValue")]
    check(details == ["PURE Thai Cookhouse", "Station 2", "100000003"], f"the question names the client: {details}")
    shoot("delete")
    QTest.keyClick(window, Qt.Key_Escape)
    QTest.qWait(250)
    check(cloud.deletes == [] and len(shown(CLIENTS)) == 5, "Escape deletes nothing")
    press(CLIENTS, "100000003", "rowDelete")
    click(visible("deleteClientCancel"))
    QTest.qWait(250)
    check(cloud.deletes == [], "Cancel deletes nothing")
    device_list(True)
    press(FAVS, "100000001", "rowDelete")
    click(visible("deleteClientConfirm"))
    check(cloud.deletes == ["100000001"], "confirmed")
    cloud.clientDeleted.emit("100000001", "NETWORK")
    check("could not be deleted" in visible("deleteClientError").property("text"), "a failed delete is explained")
    cloud.devices = [d for d in cloud.devices if d["device_id"] != "100000001"]
    cloud.favorites = [f for f in cloud.favorites if f["device_id"] != "100000001"]
    cloud.myDevicesChanged.emit()
    cloud.myFavoritesChanged.emit()
    cloud.clientDeleted.emit("100000001", "")
    QTest.qWait(300)
    check(all("100000001" not in [r[2] for r in shown(name)] for name in (CLIENTS, MINE, FAVS)), "gone from all three lists")
    check("Client deleted" in toasts() and "Connection Logs (1)" in texts(find("listPage")), "the connection log stays")

    # --- right-click on a favorite only takes the star away
    click(row(FAVS, "100000002"), button=Qt.RightButton)
    QTest.qWait(250)
    shoot("favorite-menu")
    entry = next(o for o in walk(root) if o.property("text") == "Remove Favorite" and o.isVisible())
    click(entry)
    check(cloud.unfavorites == ["100000002"] and cloud.deletes == ["100000001"], "Remove Favorite keeps the client")

    # --- live status reaches all lists
    cloud.devices[0]["online"] = False
    cloud.myDevicesChanged.emit()
    QTest.qWait(60)
    check(all(next(r for r in shown(name) if r[2] == "100000002")[3] == "Offline" for name in (CLIENTS, MINE, FAVS)),
          "a device that disconnects is offline in all three lists")
    window.close()
    print("PASS: client actions on both pages")
