// Connected Clients: every device registered to the signed-in support account,
// online and offline, kept current by CloudDeviceManager's event stream.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"
import "../util/ClientRows.js" as ClientRows

ColumnLayout {
    id: root

    property var mainController
    readonly property var cloud: mainController ? mainController.cloudDeviceManager : null
    readonly property bool isLoggedIn: !!(mainController && mainController.authManager
                                          && mainController.authManager.isLoggedIn)
    readonly property var clients: ClientRows.clientRows(
        isLoggedIn && cloud ? cloud.myDevices : [],
        mainController ? mainController.deviceId : "", searchBox.text)

    signal connectRequested(var row)
    signal editRequested(var row)
    signal deleteRequested(var row)
    signal loginRequested()
    signal addClientRequested()

    spacing: Theme.spacingSmall

    // ============ Title + totals (outside the card, like the other panels) ============

    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacingMedium

        Text {
            Layout.fillWidth: true
            text: qsTr("Connected Clients")
            font.pixelSize: Theme.fontSizeLarge
            font.weight: Font.DemiBold
            color: Theme.text
            elide: Text.ElideRight
        }

        Repeater {
            model: root.isLoggedIn ? [
                { name: "clientOnlineTotal", label: qsTr("Online: %1").arg(root.clients.online), online: true },
                { name: "clientOfflineTotal", label: qsTr("Offline: %1").arg(root.clients.offline), online: false }
            ] : []

            Row {
                required property var modelData
                spacing: 6

                Rectangle {
                    width: 8
                    height: 8
                    radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: modelData.online ? Theme.success : Theme.textDisabled
                }
                Text {
                    objectName: modelData.name
                    text: modelData.label
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.textSecondary
                }
            }
        }
    }

    QDCard {
        Layout.fillWidth: true
        Layout.fillHeight: true

        // ---- Signed out ----
        ColumnLayout {
            anchors.centerIn: parent
            width: Math.min(parent.width - Theme.spacingLarge * 2, 360)
            visible: !root.isLoggedIn
            spacing: Theme.spacingLarge

            Text {
                Layout.alignment: Qt.AlignHCenter
                text: FluentIconGlyph.contactInfoGlyph
                font.family: "Segoe Fluent Icons"
                font.pixelSize: 48
                color: Theme.textDisabled
            }
            Text {
                Layout.fillWidth: true
                text: qsTr("Sign in with the support account to see its client devices")
                font.pixelSize: Theme.fontSizeMedium
                color: Theme.textSecondary
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
            QDButton {
                objectName: "clientSignIn"
                Layout.alignment: Qt.AlignHCenter
                text: qsTr("Sign in")
                onClicked: root.loginRequested()
            }
        }

        // ---- Signed in ----
        ColumnLayout {
            anchors.fill: parent
            anchors.margins: Theme.spacingMedium
            visible: root.isLoggedIn
            spacing: Theme.spacingSmall

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacingSmall

                QDSearchBox {
                    id: searchBox
                    objectName: "clientSearch"
                    Layout.fillWidth: true
                    Layout.minimumWidth: 120
                    placeholderText: qsTr("Search restaurant, station or device ID")
                }
                QDButton {
                    objectName: "clientAdd"
                    text: qsTr("Add client")
                    buttonType: QDButton.Type.Secondary
                    iconText: FluentIconGlyph.addGlyph
                    onClicked: root.addClientRequested()
                }
            }

            Text {
                objectName: "clientSyncNotice"
                Layout.fillWidth: true
                visible: !!root.cloud && root.cloud.synced === false
                text: qsTr("Reconnecting to the server. Statuses may be out of date.")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.warning
                elide: Text.ElideRight
            }

            ClientTable {
                id: table
                Layout.fillWidth: true
                Layout.fillHeight: true
                listName: "clientList"
                scrollBarName: "clientScrollBar"
                rows: root.clients.rows
                onConnectRequested: function(row) { root.connectRequested(row) }
                onEditRequested: function(row) { root.editRequested(row) }
                onDeleteRequested: function(row) { root.deleteRequested(row) }

                Text {
                    objectName: "clientEmpty"
                    anchors.centerIn: parent
                    width: Math.min(parent.width - Theme.spacingLarge * 2, 360)
                    visible: root.clients.rows.length === 0
                    text: root.clients.total > 0
                          ? qsTr("No device matches your search")
                          : qsTr("No client devices yet. Add one with its Device ID and access code.")
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.textSecondary
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }
            }
        }
    }
}
