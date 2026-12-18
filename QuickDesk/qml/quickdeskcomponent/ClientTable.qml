// The client list itself, shared by Connected Clients, My Devices and My
// Favorites: names, Device ID, status and the Connect / Edit / Delete buttons.
// Rows come from util/ClientRows.js.
import QtQuick
import QtQuick.Controls
import "../component"

Item {
    id: root

    property var rows: []
    property string selectedDeviceId: ""
    property string listName: ""
    property string scrollBarName: ""

    signal connectRequested(var row)
    signal editRequested(var row)
    signal deleteRequested(var row)
    signal menuRequested(var row, real x, real y)   // right-click, position in this item

    // Device ID, status and the buttons never shrink; the names get the rest.
    // Too narrow for two name columns: the station goes below the restaurant.
    readonly property int pad: Theme.spacingSmall
    readonly property int gap: Theme.spacingMedium
    readonly property int idWidth: 76
    readonly property int statusWidth: 72
    readonly property int actionsWidth: 28 * 3 + 4
    readonly property int rowWidth: width - 12   // room for the scroll bar
    readonly property int namesWidth: Math.max(0, rowWidth - pad * 2 - gap * 3 - idWidth - statusWidth - actionsWidth)
    readonly property bool stacked: namesWidth < 260
    readonly property int restaurantWidth: stacked ? namesWidth : Math.floor((namesWidth - gap) * 0.55)
    readonly property int stationWidth: stacked ? namesWidth : namesWidth - gap - restaurantWidth
    readonly property int rowHeight: stacked ? 44 : 34

    // Height that shows `count` rows without scrolling.
    function heightFor(count) { return headerLine.y + headerLine.height + count * rowHeight }

    function canConnect(row) { return !row.own && (row.online || !row.registered) }

    function lastSeenText(row) {
        var seen = row.lastSeen ? new Date(row.lastSeen) : null
        return seen && !isNaN(seen) ? qsTr("Last seen: %1").arg(seen.toLocaleString(Qt.locale(), Locale.ShortFormat))
                                    : qsTr("Not seen yet")
    }

    function hint(row) {
        if (row.own) return qsTr("This is the PC you are using")
        if (!row.registered) return qsTr("Not in My Devices, so its status is not known")
        return row.online ? qsTr("Double-click to connect") : lastSeenText(row)
    }

    component HeaderText: Text {
        height: header.height
        font.pixelSize: Theme.fontSizeSmall
        font.weight: Font.DemiBold
        color: Theme.textSecondary
        elide: Text.ElideRight
        verticalAlignment: Text.AlignVCenter
    }

    component RowAction: Item {
        id: action
        property string icon
        property color color
        property string label
        property string tip: label
        property alias buttonName: button.objectName
        property alias usable: button.enabled
        signal activated()
        width: 28
        height: 28
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined

        // On the wrapper: a disabled button gets no hover, but must say why.
        HoverHandler { id: actionHover }

        QDIconButton {
            id: button
            anchors.fill: parent
            iconSource: action.icon
            iconColor: action.color
            iconHoverColor: action.color
            iconPressedColor: action.color
            buttonSize: QDIconButton.Size.Small
            buttonStyle: QDIconButton.Style.Transparent
            Accessible.name: action.label
            onClicked: action.activated()
        }
        QDToolTip {
            visible: actionHover.hovered
            text: action.tip
        }
    }

    Row {
        id: header
        x: root.pad
        height: 28
        spacing: root.gap

        HeaderText {
            width: root.restaurantWidth
            text: root.stacked ? qsTr("Restaurant Name") + " / " + qsTr("Station Name") : qsTr("Restaurant Name")
        }
        HeaderText {
            width: root.stationWidth
            visible: !root.stacked
            text: qsTr("Station Name")
        }
        HeaderText { width: root.idWidth; text: qsTr("Device ID") }
        HeaderText { width: root.statusWidth; text: qsTr("Status") }
        HeaderText { width: root.actionsWidth; text: qsTr("Actions") }
    }

    Rectangle {
        id: headerLine
        anchors.top: header.bottom
        width: root.rowWidth
        height: 1
        color: Theme.border
    }

    ListView {
        id: list
        objectName: root.listName
        anchors.top: headerLine.bottom
        anchors.bottom: parent.bottom
        width: parent.width
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        activeFocusOnTab: true
        ScrollBar.vertical: QDScrollBar {
            objectName: root.scrollBarName
            autoHide: false
        }

        // The model is the row count, so a status change updates rows in
        // place: the scroll position and a double-click in progress survive.
        readonly property var rows: root.rows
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
            if (row) root.connectRequested(row)
        }

        delegate: Rectangle {
            id: line
            required property int index
            readonly property var row: list.rows[index]
                || ({ deviceId: "", restaurant: "", station: "", online: false, lastSeen: "", own: false, registered: true })
            readonly property color textColor: row.online ? Theme.text : Theme.textSecondary
            objectName: "clientRow"
            width: root.rowWidth
            height: root.rowHeight
            radius: Theme.radiusSmall
            color: row.deviceId === root.selectedDeviceId
                   ? Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.18)
                   : rowHover.hovered ? Theme.surfaceHover : "transparent"

            Accessible.role: Accessible.ListItem
            Accessible.name: [row.restaurant, row.station, row.deviceId, statusText.text].join(", ")

            HoverHandler { id: rowHover }

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: function(mouse) {
                    list.forceActiveFocus()
                    root.selectedDeviceId = line.row.deviceId
                    if (mouse.button !== Qt.RightButton) return
                    var at = mapToItem(root, mouse.x, mouse.y)
                    root.menuRequested(line.row, at.x, at.y)
                }
                onDoubleClicked: function(mouse) {
                    if (mouse.button === Qt.LeftButton) root.connectRequested(line.row)
                }
            }

            Row {
                x: root.pad
                height: parent.height
                spacing: root.gap

                Item {
                    width: root.namesWidth
                    height: parent.height

                    Text {
                        width: root.restaurantWidth
                        y: root.stacked ? 4 : 0
                        height: root.stacked ? 19 : parent.height
                        text: line.row.restaurant || "\u2014"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.DemiBold
                        color: line.textColor
                        elide: Text.ElideRight
                        verticalAlignment: Text.AlignVCenter
                    }
                    Text {
                        x: root.stacked ? 0 : root.restaurantWidth + root.gap
                        y: root.stacked ? 23 : 0
                        width: root.stationWidth
                        height: root.stacked ? 17 : parent.height
                        text: line.row.station || "\u2014"
                        font.pixelSize: root.stacked ? Theme.fontSizeSmall : Theme.fontSizeMedium
                        color: root.stacked ? Theme.textSecondary : line.textColor
                        elide: Text.ElideRight
                        verticalAlignment: Text.AlignVCenter
                    }
                }
                Text {
                    width: root.idWidth
                    height: parent.height
                    text: line.row.deviceId
                    font.family: Theme.fontFamilyMono
                    font.pixelSize: Theme.fontSizeMedium
                    color: line.textColor
                    verticalAlignment: Text.AlignVCenter
                }
                Row {
                    width: root.statusWidth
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
                        text: line.row.own ? qsTr("This PC") : !line.row.registered ? qsTr("Unknown")
                            : line.row.online ? qsTr("Online") : qsTr("Offline")
                        font.pixelSize: Theme.fontSizeMedium
                        color: line.row.online ? Theme.success : Theme.textSecondary
                        verticalAlignment: Text.AlignVCenter
                    }
                }
                Row {
                    width: root.actionsWidth
                    height: parent.height
                    spacing: 2

                    HoverHandler { id: actionsHover }

                    RowAction {
                        buttonName: "rowConnect"
                        icon: FluentIconGlyph.tVMonitorGlyph
                        color: Theme.success
                        label: qsTr("Connect")
                        usable: root.canConnect(line.row)
                        tip: usable ? label : line.row.own ? root.hint(line.row) : qsTr("This device is offline")
                        onActivated: root.connectRequested(line.row)
                    }
                    RowAction {
                        buttonName: "rowEdit"
                        icon: FluentIconGlyph.editGlyph
                        color: Theme.accent
                        label: qsTr("Edit")
                        onActivated: root.editRequested(line.row)
                    }
                    RowAction {
                        buttonName: "rowDelete"
                        icon: FluentIconGlyph.deleteGlyph
                        color: Theme.error
                        label: qsTr("Delete")
                        onActivated: root.deleteRequested(line.row)
                    }
                }
            }

            QDToolTip {
                visible: rowHover.hovered && !actionsHover.hovered && line.row.deviceId !== ""
                text: [line.row.restaurant, line.row.station, root.hint(line.row)].filter(Boolean).join("\n")
            }
        }
    }
}
