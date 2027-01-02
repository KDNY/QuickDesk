"""Exercise dual-pane selection and session binding with a fake backend."""
from pathlib import Path
import os

from PySide6.QtCore import QPointF, Qt, QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine
from PySide6.QtQuick import QQuickWindow  # Register the Window wrapper
from PySide6.QtTest import QTest

from screen_wall_smoke import (
    check, children_by_name, click_text, clickable_text_item, visible_text_item,
)


def listing(folder, entries, parent="", writable=True, **kwargs):
    return dict(ok=True, directory=folder, displayPath=folder,
                parentDirectory=parent, entries=entries, canReceive=writable, **kwargs)


def entry(name, token, folder=False):
    return dict(name=name, id=token, directory=folder)


if __name__ == "__main__":
    app = QGuiApplication([])
    engine = QQmlEngine()
    component = QQmlComponent(engine)
    path = Path(__file__).resolve().parents[2] / "QuickDesk/qml/views/FileBrowserWindow.qml"
    component.loadUrl(QUrl.fromLocalFile(str(path)))
    browser = component.createWithInitialProperties(dict(connectionToken="conn-1", deviceName="Test PC"))
    check(browser is not None, component.errorString())
    requests, batches = [], []
    browser.directoryRequested.connect(lambda *args: requests.append(args))
    def on_batch(session, upload, files, destination):
        batches.append((session, upload, files.toVariant() if hasattr(files, "toVariant") else files,
                        destination))
    browser.batchRequested.connect(on_batch)
    browser.resize(680, 440)
    browser.show()
    QTest.qWait(140)
    check(len(requests) == 2, "opening requests both roots and no transfer")
    local = next(req for req in requests if not req[1])
    remote = next(req for req in requests if req[1])
    browser.directoryResult(*local[:3], listing("local-1", [
        entry("Local Folder", "local-child", True), entry("Local α.txt", "file-1"),
        entry("Local β.txt", "file-2")
    ]))
    browser.directoryResult("old-connection", True, remote[2],
                            listing("stale", [entry("Stale data", "bad")]))
    QTest.qWait(80)
    check(visible_text_item(browser, "Stale data") is None, "ignore another connection's reply")
    browser.directoryResult(*remote[:3], listing("remote-1", [
        entry("Remote Folder", "remote-child", True), entry("Remote.txt", "file-3")
    ]))
    QTest.qWait(80)
    click_text(browser, "Remote Folder")
    child = requests[-1]
    check(child[:2] == ("conn-1", True) and child[3] == "remote-child",
          "navigation sends the directory ID, not display text")
    click_text(browser, "Local α.txt")
    check(not clickable_text_item(browser, "Send to Remote (1)").isEnabled(),
          "cannot send while the destination directory is changing")
    browser.directoryResult(*remote[:3], listing("remote-1", [entry("Old listing", "bad")]))
    browser.directoryResult(*child[:3], listing("remote-child", [entry("Nested.txt", "file-4")],
                                                canNavigateUp=True, truncated=True))
    QTest.qWait(80)
    check(visible_text_item(browser, "Old listing") is None, "ignore an out-of-order listing")
    check(visible_text_item(browser, "Only part of this folder is shown.") is not None,
          "a bounded result does not look like the complete folder")
    click_text(browser, "Local β.txt")
    click_text(browser, "Send to Remote (2)")
    check(batches[-1] == ("conn-1", True, ["file-1", "file-2"], "remote-child"),
          "multi-select upload retains the chosen destination")
    click_text(browser, "Nested.txt")
    click_text(browser, "Send to This Computer (1)")
    check(batches[-1] == ("conn-1", False, ["file-4"], "local-1"),
          "download uses the local destination and opposite direction")
    up = children_by_name(browser, "remoteFileBrowserUp")[0]
    check(up.isEnabled(), "a drive can return to the virtual roots list")
    center = up.mapToScene(QPointF(up.width() / 2, up.height() / 2)).toPoint()
    QTest.mouseClick(browser, Qt.LeftButton, Qt.NoModifier, center)
    QTest.qWait(80)
    roots = requests[-1]
    check(roots[:2] == ("conn-1", True) and roots[3] == "",
          "returning to drives requests the virtual root")
    browser.directoryResult(*roots[:3], listing("remote-roots", [
        entry("Drive", "drive-id", True)
    ], writable=False))
    QTest.qWait(80)
    check(not up.isEnabled(), "the roots list has no parent")
    check(visible_text_item(browser, "Only part of this folder is shown.") is None,
          "a fresh untruncated listing clears the notice")
    browser.setProperty("connectionToken", "conn-2")
    QTest.qWait(80)
    browser.directoryResult(*child[:3], listing("remote-child", [entry("Old session file", "bad")]))
    check(visible_text_item(browser, "Old session file") is None and len(batches) == 2,
          "switching connection clears selection and rejects late replies")
    drives = [entry("C:\\", "c-id", True), entry("G:/", "g-id", True)]
    c_folders = [entry("downloads.txt", "file-5"), entry("DOWNLOADS", "dl-id", True), entry("Users", "users-id", True)]

    def answer(request, *args, **kwargs):
        browser.directoryResult(*request[:3], listing(*args, **kwargs))
        QTest.qWait(40)
        return requests[-1]

    def reopen():
        browser.close()
        QTest.qWait(40)
        browser.show()
        QTest.qWait(80)
        return next(req for req in reversed(requests) if req[1])

    drive = answer(reopen(), "remote-roots", drives, writable=False)
    check(drive[1] and drive[3] == "c-id", "opening goes on to the C: drive")
    downloads = answer(drive, "C:", c_folders, canNavigateUp=True)
    check(downloads[1] and downloads[3] == "dl-id", "then to the Downloads folder, not a file named like it")
    count = len(requests)
    answer(downloads, "C:/Downloads", [entry("Downloads", "nested", True), entry("Menu.pdf", "file-6")],
           parent="c-id", canNavigateUp=True)
    check(len(requests) == count and visible_text_item(browser, "Menu.pdf") is not None,
          "stops in C:/Downloads")
    QTest.mouseClick(browser, Qt.LeftButton, Qt.NoModifier, center)
    QTest.qWait(80)
    check(requests[-1][3] == "c-id", "Up One Level leaves Downloads")
    count = len(requests)
    answer(requests[-1], "C:", c_folders, canNavigateUp=True)
    check(len(requests) == count, "and does not jump back in")

    drive = answer(reopen(), "remote-roots", drives, writable=False)
    count = len(requests)
    answer(drive, "C:", [entry("Users", "users-id", True)], canNavigateUp=True)
    check(len(requests) == count and visible_text_item(browser, "Users") is not None,
          "without the folder it stays at C:")

    downloads = answer(answer(reopen(), "remote-roots", drives, writable=False), "C:", c_folders)
    browser.directoryResult(*downloads[:3], dict(ok=False))
    QTest.qWait(40)
    check(requests[-1][3] == "", "a Downloads folder that can't be opened falls back to the drives")
    count = len(requests)
    answer(requests[-1], "remote-roots", drives, writable=False)
    check(len(requests) == count and visible_text_item(browser, "G:/") is not None, "and stays there")

    # Every row says what it is
    def types(remote):
        return sorted(item.property("text") for item in children_by_name(browser, "fileBrowserType")
                      if item.isVisible()
                      and (item.mapToScene(QPointF(0, 0)).x() >= browser.width() / 2) == remote)

    check(types(True) == ["Drive"] * len(drives), "drives")
    remote = reopen()
    local = next(req for req in reversed(requests) if not req[1])
    answer(local, "C:/Local", [entry("Driver", "1", True), entry("Setup 4.4.exe", "2"), entry("notes.TXT", "3")],
           canNavigateUp=True)
    answer(remote, "C:/Remote", [entry("Old.txt", "4", True), entry("menu.json", "5"), entry("README", "6"),
                                 entry(".DS_Store", "7"), entry("._POS2013", "8")], canNavigateUp=True)
    check(types(False) == ["EXE", "Folder", "TXT"], "file types and folders on this computer")
    check(types(True) == ["File", "File", "File", "Folder", "JSON"], "and on the other computer")

    # New folder, rename and whole folders
    created, renamed = [], []
    browser.createFolderRequested.connect(lambda *args: created.append(args))
    browser.renameRequested.connect(lambda *args: renamed.append(args))
    remote = reopen()
    local = next(req for req in reversed(requests) if not req[1])
    answer(local, "C:/Local", [entry("Driver", "l-dir", True), entry("Menu.pdf", "l-file")], canNavigateUp=True)
    answer(remote, "C:/Remote", [entry("Photos", "r-dir", True), entry("Old.txt", "r-file")], canNavigateUp=True)

    def button(name):
        return children_by_name(browser, name)[0]

    def click(item):
        QTest.mouseClick(browser, Qt.LeftButton, Qt.NoModifier,
                         item.mapToScene(QPointF(item.width() / 2, item.height() / 2)).toPoint())
        QTest.qWait(60)

    def folder_check(x_from, x_to):
        return next(box for box in children_by_name(browser, "fileBrowserFolderCheck")
                    if box.isVisible() and x_from <= box.mapToScene(QPointF(0, 0)).x() < x_to)

    half = browser.width() / 2
    check(button("localFileBrowserNewFolder").isEnabled() and not button("localFileBrowserRename").isEnabled(),
          "a folder can be made here; rename waits for a selection")
    check(not button("remoteFileBrowserNewFolder").isEnabled(), "not there before the other app says it can")
    check(visible_text_item(browser, browser.property("remoteUpdateHint")) is None, "no hint before the answer")
    count = len(batches)
    click(folder_check(0, half))
    click_text(browser, "Send to Remote (1)")
    check(len(batches) == count and visible_text_item(browser, browser.property("remoteUpdateHint")) is not None,
          "a folder is not sent to an app that can't take it; the window says why")
    browser.remoteSupport("old-connection", True)
    QTest.qWait(40)
    check(not button("remoteFileBrowserNewFolder").isEnabled(), "another connection's answer changes nothing")
    browser.remoteSupport("conn-2", True)
    QTest.qWait(40)
    check(button("remoteFileBrowserNewFolder").isEnabled(), "a new app over there turns the buttons on")
    click_text(browser, "Send to Remote (1)")
    check(batches[-1] == ("conn-2", True, ["l-dir"], "C:/Remote"), "a whole folder is sent")
    click(folder_check(half, browser.width()))
    click_text(browser, "Old.txt")
    check(not button("remoteFileBrowserRename").isEnabled(), "rename takes one at a time")
    click_text(browser, "Send to This Computer (2)")
    check(batches[-1] == ("conn-2", False, ["r-dir", "r-file"], "C:/Local"), "folders and files go together")

    def name_field():
        return children_by_name(browser, "fileBrowserName")[0]

    click(button("remoteFileBrowserNewFolder"))
    QTest.qWait(300)
    check(name_field().property("text") == "New Folder" and name_field().property("selectedText") == "New Folder",
          "a name to type over")
    picture = os.environ.get("FILE_BROWSER_PICTURE")
    if picture:
        browser.grabWindow().save(picture + "-new.png")
    name_field().setProperty("text", "  Receipts ")
    click(button("fileBrowserNameConfirm"))
    check(created == [("conn-2", True, "C:/Remote", "Receipts")], "new folder in the folder on the screen")
    click(button("fileBrowserNameConfirm"))
    check(len(created) == 1, "a second click doesn't make a second one")
    browser.changeFinished("conn-2", False, "")
    browser.changeFinished("conn-2", True, "Taken")
    QTest.qWait(60)
    check(visible_text_item(browser, "Taken") is not None, "the reason is shown and the name can be changed")
    click(button("fileBrowserNameConfirm"))
    count = len(requests)
    browser.changeFinished("conn-2", True, "")
    QTest.qWait(300)
    check(len(created) == 2 and len(requests) == count + 1 and requests[-1][1] and requests[-1][3] == "C:/Remote",
          "then the folder is listed again")
    answer(requests[-1], "C:/Remote", [entry("Receipts", "r-new", True)], canNavigateUp=True)
    click_text(browser, "Menu.pdf")
    click(button("localFileBrowserRename"))
    QTest.qWait(300)
    check(name_field().property("selectedText") == "Menu", "rename keeps the file type unless it is changed")
    name_field().setProperty("text", "Lunch.pdf")
    QTest.keyClick(browser, Qt.Key_Return)
    QTest.qWait(40)
    check(renamed == [("conn-2", False, "l-file", "Lunch.pdf")], "Enter renames")
    browser.changeFinished("conn-2", False, "")
    QTest.qWait(300)
    answer(requests[-1], "C:/Local", [entry("Driver", "l-dir", True), entry("Lunch.pdf", "l-file")], canNavigateUp=True)
    browser.remoteSupport("conn-2", False)
    click(folder_check(0, half))
    if picture:
        browser.grabWindow().save(picture + "-main.png")
    browser.close()
    print("PASS: start folder, dual-pane navigation, selected destinations, multi-selection, folders, new folder, rename and stale-session guards")
