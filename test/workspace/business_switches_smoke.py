"""The feature switches of a business in the real windows, with fake sessions.

Blocking in ClientManager, SkillHostManager and ApiHandler is C++ and is not
covered here; this checks what the technician sees and can still reach.
"""
import workspace_routing_smoke as routing
from workspace_routing_smoke import (Account, Config, ConnectionModel, Frame, Keyboard, MainController, Manager,
                                     ProcessStatus, ScreenGeometry)
from screen_wall_smoke import RtcStatus, check, children_by_name, visible_text_item, visual_items
import screen_wall_smoke
import control_window_smoke

from PySide6.QtCore import QPointF, Property, QSettings, QTemporaryDir, QUrl, Qt, Signal, Slot
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine, qmlRegisterType
from PySide6.QtTest import QTest


class SwitchManager(Manager):
    featuresChanged = Signal(str)

    def __init__(self):
        super().__init__()
        self.off = {}

    @Slot(str, str, result=bool)
    def featureOn(self, device, name):
        return name not in self.off.get(device, set())

    def set_off(self, device, *names):
        self.off[device] = set(names)
        self.hostCapabilitiesChanged.emit(device, False, False, True, False, False)
        self.featuresChanged.emit(device)


class SwitchAccount(Account):
    businessChanged = Signal()
    view = True
    code = ""
    devicesView = Property(bool, lambda s: s.view, notify=businessChanged)
    refusal = Property(str, lambda s: s.code, notify=businessChanged)

    @Slot(str, result=str)
    def refusalText(self, code):
        return {"FEATURE_OFF": "feature off text", "BUSINESS_OFF": "business off text"}.get(code, "")


def wait_for(condition, message):
    for _ in range(40):
        if condition():
            return
        QTest.qWait(50)
    check(False, message)


if __name__ == "__main__":
    app = QGuiApplication([])
    app.setOrganizationName("QuickDeskWorkspaceTest")
    settings = QTemporaryDir()
    QSettings.setPath(QSettings.IniFormat, QSettings.UserScope, settings.path())
    QSettings.setDefaultFormat(QSettings.IniFormat)
    manager = SwitchManager()
    account = SwitchAccount()
    routing.fake_events = routing.account = None
    routing.fake_events, routing.account = manager, account
    MainController.clientManager = Property(Manager, lambda s: manager, constant=True)
    screen_wall_smoke.manager = manager
    engine = QQmlEngine()
    for cls, alias in [(Manager, "ClientManager"), (Config, "ConfigViewModel"),
                       (Frame, "VideoFrameProvider"), (ConnectionModel, "ConnectionListModel"),
                       (RtcStatus, "RtcStatus"), (MainController, "MainController"),
                       (ProcessStatus, "ProcessStatus"), (ProcessStatus, "ServerStatus"),
                       (ProcessStatus, "HostLaunchMode")]:
        qmlRegisterType(cls, "QuickDesk", 1, 0, alias)
    geometry, keyboard = ScreenGeometry(), Keyboard()
    engine.rootContext().setContextProperty("ScreenGeometryProvider", geometry)
    engine.rootContext().setContextProperty("APP_VERSION", "0.0.0")
    engine.rootContext().setContextProperty("KeyboardStateTracker", keyboard)
    component = QQmlComponent(engine, QUrl.fromLocalFile(str(control_window_smoke.ROOT / "MainWindow.qml")))
    main = component.create()
    check(main is not None, component.errorString())

    # --- A remote session ---
    check(main.showRemoteWindow("A", False), "open A")
    window = main.controlWindowFor("A")
    Frame.ready_devices.add("A")
    manager.frames.add("A")
    manager.state("A", "connected")
    manager.videoFrameReady.emit("A", 0)
    QTest.qWait(200)
    window.resize(640, 480)  # the first frame sizes the window to itself
    QTest.qWait(60)
    tools = children_by_name(window, "quickdeskSessionTools")[0]
    notice = children_by_name(window, "quickdeskViewOnly")[0]
    # Stretch the synthetic 16x16 frame, so a click lands on the picture.
    next(item for item in visual_items(window) if item.property("hasVideo")).setProperty("displayMode", 2)
    QTest.qWait(60)

    def click_remote():
        sent = len(manager.group_events)
        QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, QPointF(320, 300).toPoint())
        QTest.qWait(60)
        return [event[0] for event in manager.group_events[sent:]]

    check("press" in click_remote(), "with every switch on, a click reaches the device")
    check(not notice.property("visible"), "and nothing says view only")
    check(tools.property("recordingAvailable"), "and the session can be recorded")

    manager.set_off("A", "remote_control")
    QTest.qWait(60)
    check(click_remote() == [], "remote control off: no click reaches the device")
    check(notice.property("visible"), "remote control off: the window says view only")
    manager.set_off("A")
    QTest.qWait(60)
    check("press" in click_remote() and not notice.property("visible"), "remote control works again once it is on")

    manager.set_off("A", "session_recording")
    check(not tools.property("recordingAvailable"), "session recording off: no record button")
    manager.set_off("A")
    window.toggleSessionRecording()
    manager.set_off("A", "session_recording")
    check(tools.property("recordingAvailable"), "a recording that runs can still be stopped")
    window.toggleSessionRecording()
    check(not tools.property("recordingAvailable"), "and cannot be started again")
    manager.set_off("A")
    print("PASS: remote control and recording switches in a session")

    # --- The Devices view ---
    wall = main.openScreenWall()
    check(wall is not None, "the Devices view opens while it is on")
    wall.resize(900, 700)
    wall.addDevice("X", 0)
    manager.devices.pop("X", None)

    def connect_tile():
        main.startWallConnection("X", "code")
        manager.devices["X"] = "connecting"
        manager.state("X", "connected")
        QTest.qWait(80)

    manager.off["X"] = {"devices_view"}
    connect_tile()
    check("X" in manager.disconnects, "a device of a business without the Devices view is let go")
    wait_for(lambda: visible_text_item(wall, "feature off text"), "its tile says why")
    manager.off["X"] = set()
    manager.disconnects.clear()
    connect_tile()
    check("X" not in manager.disconnects and visible_text_item(wall, "feature off text") is None,
          "it stays connected once the switch is on")
    manager.set_off("X", "devices_view")
    QTest.qWait(80)
    check("X" in manager.disconnects, "and is let go when the switch goes off again")

    manager.off["X"] = set()
    main.startWallConnection("X", "code")
    manager.errorOccurred.emit("X", "BUSINESS_OFF", "business off text")
    wait_for(lambda: visible_text_item(wall, "business off text"), "a refusal of the server is shown in the tile")
    check(wall.property("groupStatus").toVariant()["failed"] == 1, "and counts as failed")

    account.view = False
    account.businessChanged.emit()
    QTest.qWait(80)
    check(not main.property("screenWall"), "the open Devices view closes with the technician's own switch")
    check(main.openScreenWall() is None, "and cannot be opened")
    account.view = True
    account.businessChanged.emit()
    check(main.openScreenWall() is not None, "until the switch is on again")
    print("PASS: Devices view switch and refusals")
