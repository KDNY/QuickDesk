"""The About page: its texts, its links and the list of third-party licenses."""
import os
import sys
from pathlib import Path

from PySide6.QtCore import QObject, QUrl, Slot
from PySide6.QtGui import QDesktopServices, QGuiApplication
from PySide6.QtQuick import QQuickView
from PySide6.QtTest import QTest

ROOT = Path(__file__).resolve().parents[2]


def check(condition, message):
    if not condition:
        sys.exit(f"FAIL: {message}")


class Links(QObject):
    opened = []

    @Slot(QUrl)
    def open(self, url):
        self.opened.append(url.toString())


def items(item):
    for child in item.childItems():
        if child.isVisible():
            yield child
            yield from items(child)


def texts(view):
    return [str(item.property("text")) for item in items(view.rootObject()) if item.property("text")]


if __name__ == "__main__":
    app = QGuiApplication([])
    links = Links()
    QDesktopServices.setUrlHandler("https", links, "open")
    view = QQuickView()
    view.setResizeMode(QQuickView.SizeRootObjectToView)
    view.rootContext().setContextProperty("APP_VERSION", (ROOT / "version").read_text().strip())
    view.rootContext().setContextProperty("THIRD_PARTY_LICENSES", (ROOT / "THIRD_PARTY_LICENSES").read_text("utf-8"))
    view.setSource(QUrl.fromLocalFile(str(ROOT / "QuickDesk/qml/pages/AboutPage.qml")))
    check(not view.errors(), str(view.errors()))
    view.resize(900, 1000)
    view.show()
    QTest.qWait(300)

    def picture(name):
        if os.environ.get("PICTURES"):
            view.grabWindow().save(str(Path(os.environ["PICTURES"]) / f"{name}.png"))

    def press(predicate):
        next(item for item in items(view.rootObject()) if predicate(item)).clicked.emit()
        QTest.qWait(200)

    shown = texts(view)
    for text in ("DialPOS Support", f"Version {(ROOT / 'version').read_text().strip()}", "Published by KDNY"):
        check(text in shown, f"the page says {text}")
    check("quick" not in " ".join(shown).lower(), "the page does not name QuickDesk")
    picture("about")

    for name in ("Official Website", "DialPOS", "Company Website", "Contact Support"):
        press(lambda item: item.property("text") == name and item.property("showChevron"))
    check(links.opened == ["https://desk.dialpos.com", "https://dialpos.com", "https://www.kdny.net",
                           "https://dialpos.com/contact"], f"the links open: {links.opened}")

    press(lambda item: item.objectName() == "aboutLicenses")
    names = [entry["name"] for entry in view.rootObject().property("licenses").toVariant()]
    check(len(names) > 80 and names[0] == "QuickDesk", f"every license is listed: {len(names)}")
    picture("licenses")
    press(lambda item: item.property("text") == "QuickDesk" and item.property("trailing") == "+")
    check(any("Copyright (c) 2026 Barry" in text for text in texts(view)), "a license opens")
    picture("license")
    press(lambda item: item.objectName() == "aboutLicensesBack")
    check("Published by KDNY" in texts(view), "back to the About page")
    print("PASS: About page, links and licenses")
