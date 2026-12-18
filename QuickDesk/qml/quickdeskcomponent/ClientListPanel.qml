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
    property string selectedDeviceId: ""

    // An online client was chosen: the page fills in its ID, nothing else.
    signal clientChosen(string deviceId)
    signal loginRequested()
    signal addClientRequested()
    signal showToast(string message, int toastType)

    function choose(row) {
        if (row.online) root.clientChosen(row.deviceId)
        else root.showToast(qsTr("This device is offline"), QDToast.Type.Info)
    }

    function lastSeenText(row) {
        var seen = row.lastSeen ? new Date(row.lastSeen) : null
        return seen && !isNaN(seen) ? qsTr("Last seen: %1").arg(seen.toLocaleString(Qt.locale(), Locale.ShortFormat))
                                    : qsTr("Not seen yet")
    }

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

            Item {
                id: table
                Layout.fillWidth: true
                Layout.fillHeight: true

                // Device ID and Status never shrink; the two names share the rest.
                readonly property int pad: Theme.spacingSmall
                readonly property int gap: Theme.spacingMedium
                readonly property int idWidth: 76
                readonly property int statusWidth: 72
                readonly property int rowWidth: width - 12   // room for the scroll bar
                readonly property real namesWidth: Math.max(0, rowWidth - pad * 2 - gap * 3 - idWidth - statusWidth)
                readonly property real restaurantWidth: Math.floor(namesWidth * 0.55)
                readonly property real stationWidth: Math.floor(namesWidth - restaurantWidth)

                Row {
                    id: header
                    x: table.pad
                    height: 28
                    spacing: table.gap

                    Repeater {
                        model: [
                            { label: qsTr("Restaurant Name"), w: table.restaurantWidth },
                            { label: qsTr("Station Name"), w: table.stationWidth },
                            { label: qsTr("Device ID"), w: table.idWidth },
                            { label: qsTr("Status"), w: table.statusWidth }
                        ]
                        Text {
                            required property var modelData
                            width: modelData.w
                            height: header.height
                            text: modelData.label
                            font.pixelSize: Theme.fontSizeSmall
                            font.weight: Font.DemiBold
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                            verticalAlignment: Text.AlignVCenter
                        }
                    }
                }

                Rectangle {
                    id: headerLine
                    anchors.top: header.bottom
                    width: table.rowWidth
                    height: 1
                    color: Theme.border
                }

                ListView {
                    id: list
                    objectName: "clientList"
                    anchors.top: headerLine.bottom
                    anchors.bottom: parent.bottom
                    width: parent.width
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    activeFocusOnTab: true
                    ScrollBar.vertical: QDScrollBar {
                        objectName: "clientScrollBar"
                        autoHide: false
                    }

                    // The model is the row count, so a status change updates rows in
                    // place: the scroll position and a double-click in progress survive.
                    readonly property var rows: root.clients.rows
                    onRowsChanged: {
                        var y = contentY
                        if (model !== rows.length) model = rows.length
                        contentY = Math.max(0, Math.min(y, contentHeight - height))
                    }
                    model: 0

                    function step(by) {
                        if (!rows.length) return
                        var at = rows.findIndex(function(r) { return r.deviceId === root.selectedDeviceId })
                        at = Math.max(0, Math.min(rows.length - 1, at + by))
                        root.selectedDeviceId = rows[at].deviceId
                        positionViewAtIndex(at, ListView.Contain)
                    }
                    Keys.onUpPressed: step(-1)
                    Keys.onDownPressed: step(1)
                    Keys.onReturnPressed: {
                        var row = rows.find(function(r) { return r.deviceId === root.selectedDeviceId })
                        if (row) root.choose(row)
                    }

                    delegate: Rectangle {
                        id: line
                        required property int index
                        readonly property var row: list.rows[index]
                            || ({ deviceId: "", restaurant: "", station: "", online: false, lastSeen: "" })
                        objectName: "clientRow"
                        width: table.rowWidth
                        height: 34
                        radius: Theme.radiusSmall
                        color: row.deviceId === root.selectedDeviceId
                               ? Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.18)
                               : mouse.containsMouse ? Theme.surfaceHover : "transparent"

                        Accessible.role: Accessible.ListItem
                        Accessible.name: [row.restaurant, row.station, row.deviceId, statusText.text].join(", ")

                        Row {
                            x: table.pad
                            height: parent.height
                            spacing: table.gap

                            Text {
                                width: table.restaurantWidth
                                height: parent.height
                                text: line.row.restaurant || "\u2014"
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.DemiBold
                                color: line.row.online ? Theme.text : Theme.textSecondary
                                elide: Text.ElideRight
                                verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                width: table.stationWidth
                                height: parent.height
                                text: line.row.station || "\u2014"
                                font.pixelSize: Theme.fontSizeMedium
                                color: line.row.online ? Theme.text : Theme.textSecondary
                                elide: Text.ElideRight
                                verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                width: table.idWidth
                                height: parent.height
                                text: line.row.deviceId
                                font.family: Theme.fontFamilyMono
                                font.pixelSize: Theme.fontSizeMedium
                                color: line.row.online ? Theme.text : Theme.textSecondary
                                verticalAlignment: Text.AlignVCenter
                            }
                            Row {
                                width: table.statusWidth
                                height: parent.height
                                spacing: 6
                                Rectangle {
                                    width: 8
                                    height: 8
                                    radius: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: line.row.online ? Theme.success : Theme.textDisabled
                                }
                                Text {
                                    id: statusText
                                    height: parent.height
                                    text: line.row.online ? qsTr("Online") : qsTr("Offline")
                                    font.pixelSize: Theme.fontSizeMedium
                                    color: line.row.online ? Theme.success : Theme.textSecondary
                                    verticalAlignment: Text.AlignVCenter
                                }
                            }
                        }

                        MouseArea {
                            id: mouse
                            anchors.fill: parent
                            hoverEnabled: true
                            onClicked: {
                                list.forceActiveFocus()
                                root.selectedDeviceId = line.row.deviceId
                            }
                            onDoubleClicked: root.choose(line.row)
                        }

                        QDToolTip {
                            visible: mouse.containsMouse
                            text: (line.row.restaurant ? line.row.restaurant + "\n" : "")
                                  + (line.row.station ? line.row.station + "\n" : "")
                                  + (line.row.online ? qsTr("Double-click to fill in its Device ID")
                                                     : root.lastSeenText(line.row))
                        }
                    }
                }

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
