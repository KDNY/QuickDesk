import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import "../util/ClientRows.js" as ClientRows
import "../component"
import "../quickdeskcomponent"

Item {
    id: root

    required property var mainController

    signal openScreenWall()
    signal connectToDevice(string deviceId, string accessCode)   // accessCode "": ask for it
    signal showToast(string message, int toastType)

    property bool isLoggedIn: mainController && mainController.authManager ? mainController.authManager.isLoggedIn : false

    // The same account records as Connected Clients on the Remote Control page.
    readonly property var cloud: mainController ? mainController.cloudDeviceManager : null
    readonly property string ownDeviceId: mainController && mainController.deviceId || ""
    readonly property var deviceRows: cloud ? ClientRows.deviceRows(cloud.myDevices, ownDeviceId) : []
    readonly property var favoriteRows: cloud ? ClientRows.favoriteRows(cloud.myFavorites, cloud.myDevices, ownDeviceId) : []

    RowLayout {
        id: wallToolbar
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Theme.spacingLarge
        Item { Layout.fillWidth: true }
        QDButton {
            text: qsTr("Devices")
            visible: !root.mainController || !root.mainController.authManager
                || root.mainController.authManager.devicesView !== false
            onClicked: root.openScreenWall()
        }
    }

    // Not logged in prompt
    Item {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: wallToolbar.bottom
        anchors.bottom: parent.bottom
        visible: !root.isLoggedIn

        ColumnLayout {
            anchors.centerIn: parent
            spacing: Theme.spacingLarge

            Text {
                text: FluentIconGlyph.contactInfoGlyph
                font.family: "Segoe Fluent Icons"
                font.pixelSize: 48
                color: Theme.textDisabled
                Layout.alignment: Qt.AlignHCenter
            }

            Text {
                text: qsTr("Please login to view device list")
                font.pixelSize: Theme.fontSizeMedium
                color: Theme.textSecondary
                Layout.alignment: Qt.AlignHCenter
            }

            QDButton {
                text: qsTr("Login")
                highlighted: true
                Layout.alignment: Qt.AlignHCenter
                onClicked: loginDialog.open()
            }
        }
    }

    // Logged in content
    ColumnLayout {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: wallToolbar.bottom
        anchors.bottom: parent.bottom
        anchors.margins: Theme.spacingLarge
        visible: root.isLoggedIn
        spacing: Theme.spacingSmall

        // ---- My Devices Section ----
        QDAccordion {
            Layout.fillWidth: true
            title: qsTr("My Devices") + (root.deviceRows.length > 0 ? " (" + root.deviceRows.length + ")" : "")
            iconSource: FluentIconGlyph.contactInfoGlyph
            expanded: true

            Item {
                width: parent.width
                height: root.deviceRows.length === 0 ? emptyDevicesText.height
                                                     : devicesTable.heightFor(Math.min(root.deviceRows.length, 4))

                Text {
                    id: emptyDevicesText
                    visible: root.deviceRows.length === 0
                    text: qsTr("No devices bound yet")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.textSecondary
                }

                ClientTable {
                    id: devicesTable
                    anchors.fill: parent
                    visible: root.deviceRows.length > 0
                    listName: "quickdeskMyDevicesList"
                    scrollBarName: "quickdeskMyDevicesScrollBar"
                    rows: root.deviceRows
                    onConnectRequested: function(row) { clientActions.connectTo(row) }
                    onEditRequested: function(row) { clientActions.edit(row) }
                    onDeleteRequested: function(row) { clientActions.remove(row) }
                }
            }
        }

        // ---- My Favorites Section ----
        QDAccordion {
            Layout.fillWidth: true
            title: qsTr("My Favorites") + (root.favoriteRows.length > 0 ? " (" + root.favoriteRows.length + ")" : "")
            iconSource: FluentIconGlyph.favoriteStarGlyph
            expanded: true

            Item {
                width: parent.width
                height: root.favoriteRows.length === 0 ? emptyFavText.height
                                                       : favoritesTable.heightFor(Math.min(root.favoriteRows.length, 4))

                Text {
                    id: emptyFavText
                    visible: root.favoriteRows.length === 0
                    text: qsTr("No favorites yet")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.textSecondary
                }

                ClientTable {
                    id: favoritesTable
                    anchors.fill: parent
                    visible: root.favoriteRows.length > 0
                    listName: "quickdeskMyFavoritesList"
                    rows: root.favoriteRows
                    onConnectRequested: function(row) { clientActions.connectTo(row) }
                    onEditRequested: function(row) { clientActions.edit(row) }
                    onDeleteRequested: function(row) { clientActions.remove(row) }
                    onMenuRequested: function(row, x, y) {
                        var pos = favoritesTable.mapToItem(root, x, y)
                        favContextMenu.deviceId = row.deviceId
                        favContextMenu.x = pos.x
                        favContextMenu.y = pos.y
                        favContextMenu.open()
                    }
                }
            }
        }

        // ---- Connection Logs Section ----
        QDAccordion {
            Layout.fillWidth: true
            Layout.fillHeight: true
            title: qsTr("Connection Logs") + (logsRepeater.count > 0 ? " (" + logsRepeater.count + ")" : "")
            iconSource: FluentIconGlyph.historyGlyph
            expanded: false

            Item {
                width: parent.width
                height: logsRepeater.count === 0 ? emptyLogsText.height : Math.min(logsRepeater.count, 6) * 42

                Text {
                    id: emptyLogsText
                    visible: logsRepeater.count === 0
                    text: qsTr("No connection logs")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.textSecondary
                }

                ListView {
                    id: logsRepeater
                    anchors.fill: parent
                    visible: count > 0
                    clip: true
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: QDScrollBar {}

                    model: {
                        var logs = root.mainController && root.mainController.cloudDeviceManager
                                  ? root.mainController.cloudDeviceManager.connectionLogs : []
                        return logs.length > 20 ? logs.slice(0, 20) : logs
                    }

                    delegate: Rectangle {
                        required property var modelData
                        required property int index

                        width: logsRepeater.width
                        height: 40
                        radius: Theme.radiusSmall
                        color: "transparent"

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spacingSmall
                            anchors.rightMargin: Theme.spacingSmall
                            spacing: Theme.spacingSmall

                            Rectangle {
                                width: 8; height: 8; radius: 4
                                color: modelData.status === "success" ? Theme.success : Theme.error
                            }

                            Text {
                                Layout.fillWidth: true
                                text: {
                                    var parts = [modelData.device_id || ""]
                                    if (modelData.created_at) parts.push(new Date(modelData.created_at).toLocaleString())
                                    if (modelData.duration > 0) {
                                        var m = Math.floor(modelData.duration / 60)
                                        var s = modelData.duration % 60
                                        parts.push(m + "m" + s + "s")
                                    }
                                    if (modelData.error_msg) parts.push(modelData.error_msg)
                                    return parts.join(" · ")
                                }
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.textSecondary
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
            }
        }
    }

    // Right-click on a favorite: takes away the star only, the client stays in My Devices.
    QDMenu {
        id: favContextMenu
        property string deviceId: ""

        QDMenuItem {
            text: qsTr("Remove Favorite")
            iconText: FluentIconGlyph.favoriteStarGlyph
            isDestructive: true
            onTriggered: root.mainController.cloudDeviceManager.removeFavorite(favContextMenu.deviceId)
        }
    }

    ClientActions {
        id: clientActions
        mainController: root.mainController
        onConnectRequested: function(deviceId, password) { root.connectToDevice(deviceId, password) }
        onPasswordNeeded: function(deviceId) { root.connectToDevice(deviceId, "") }
        onShowToast: function(message, toastType) { root.showToast(message, toastType) }
    }

    // Login dialog
    LoginDialog {
        id: loginDialog
        mainController: root.mainController
    }
}
