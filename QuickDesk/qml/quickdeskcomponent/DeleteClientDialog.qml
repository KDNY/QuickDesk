// Asks before a client is removed from the support account.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"

Popup {
    id: root

    required property var mainController
    property var row: ({ deviceId: "", restaurant: "", station: "", registered: true })
    property bool busy: false
    property string errorMessage: ""

    signal deleted(string deviceId)

    modal: true
    parent: Overlay.overlay
    anchors.centerIn: parent
    width: 380
    padding: Theme.spacingXLarge

    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusLarge
        border.width: Theme.borderWidthThin
        border.color: Theme.border
    }

    function openFor(client) {
        row = client
        errorMessage = ""
        busy = false
        open()
        cancelButton.forceActiveFocus()   // Enter must not delete by accident
    }

    Connections {
        target: root.mainController ? root.mainController.cloudDeviceManager : null
        function onClientDeleted(deviceId, errorCode) {
            if (!root.visible || deviceId !== root.row.deviceId) return
            root.busy = false
            if (errorCode === "") {
                root.close()
                root.deleted(deviceId)
            } else {
                root.errorMessage = qsTr("The client could not be deleted. Check the connection and try again.")
            }
        }
    }

    contentItem: ColumnLayout {
        spacing: Theme.spacingMedium

        Text {
            text: qsTr("Delete this client?")
            font.pixelSize: Theme.fontSizeXLarge
            font.weight: Font.DemiBold
            color: Theme.text
        }
        GridLayout {
            Layout.fillWidth: true
            columns: 2
            columnSpacing: Theme.spacingMedium
            rowSpacing: 6

            Repeater {
                model: [
                    qsTr("Restaurant Name"), root.row.restaurant || "\u2014",
                    qsTr("Station Name"), root.row.station || "\u2014",
                    qsTr("Device ID"), root.row.deviceId
                ]
                Text {
                    required property int index
                    required property string modelData
                    objectName: index % 2 ? "deleteClientValue" : ""
                    Layout.fillWidth: index % 2 === 1
                    text: modelData
                    font.pixelSize: index % 2 ? Theme.fontSizeMedium : Theme.fontSizeSmall
                    font.weight: index % 2 ? Font.DemiBold : Font.Normal
                    color: index % 2 ? Theme.text : Theme.textSecondary
                    wrapMode: Text.Wrap
                }
            }
        }
        Text {
            Layout.fillWidth: true
            text: root.row.registered
                  ? qsTr("It is removed from Connected Clients, My Devices and My Favorites. Connection logs stay, and nothing is uninstalled on the device. To get it back, add it again with its access code.")
                  : qsTr("It is removed from My Favorites. Connection logs stay, and nothing is uninstalled on the device.")
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }
        Text {
            objectName: "deleteClientError"
            Layout.fillWidth: true
            visible: text !== ""
            text: root.errorMessage
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.error
            wrapMode: Text.WordWrap
        }
        RowLayout {
            Layout.alignment: Qt.AlignRight
            spacing: Theme.spacingSmall
            QDButton {
                id: cancelButton
                objectName: "deleteClientCancel"
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: root.close()
            }
            QDButton {
                objectName: "deleteClientConfirm"
                text: qsTr("Delete")
                buttonType: QDButton.Type.Danger
                enabled: !root.busy
                onClicked: {
                    root.errorMessage = ""
                    root.busy = true
                    root.mainController.cloudDeviceManager.deleteClient(root.row.deviceId)
                }
            }
        }
    }
}
