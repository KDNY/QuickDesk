// Names of one client. They are stored with the support account, so every
// screen (and every PC signed in to the account) shows them.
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

    signal saved(string deviceId)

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
        restaurantField.text = client.restaurant
        stationField.text = client.station
        errorMessage = ""
        busy = false
        open()
        restaurantField.forceActiveFocus()
    }

    // Only what was changed is sent: a name left alone keeps following the device.
    function save() {
        if (busy) return
        var names = {}
        if (restaurantField.text.trim() !== row.restaurant) names.restaurant_name = restaurantField.text.trim()
        if (stationField.text.trim() !== row.station) names.station_name = stationField.text.trim()
        if (Object.keys(names).length === 0) {
            close()
            return
        }
        errorMessage = ""
        busy = true
        mainController.cloudDeviceManager.renameClient(row.deviceId, names)
    }

    Connections {
        target: root.mainController ? root.mainController.cloudDeviceManager : null
        function onClientSaved(deviceId, errorCode) {
            if (!root.visible || deviceId !== root.row.deviceId) return
            root.busy = false
            if (errorCode === "") {
                root.close()
                root.saved(deviceId)
            } else {
                root.errorMessage = qsTr("The names could not be saved. Check the connection and try again.")
            }
        }
    }

    component Label: Text {
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.textSecondary
    }

    contentItem: ColumnLayout {
        spacing: Theme.spacingMedium

        Text {
            text: qsTr("Edit client")
            font.pixelSize: Theme.fontSizeXLarge
            font.weight: Font.DemiBold
            color: Theme.text
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4
            Label { text: qsTr("Restaurant Name") }
            QDTextField {
                id: restaurantField
                objectName: "editClientRestaurant"
                Layout.fillWidth: true
                maximumLength: 128
                Accessible.name: qsTr("Restaurant Name")
                Keys.onReturnPressed: root.save()
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4
            Label { text: qsTr("Station Name") }
            QDTextField {
                id: stationField
                objectName: "editClientStation"
                Layout.fillWidth: true
                maximumLength: 128
                Accessible.name: qsTr("Station Name")
                Keys.onReturnPressed: root.save()
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4
            Label { text: qsTr("Device ID") }
            Text {
                objectName: "editClientId"
                text: root.row.deviceId
                font.family: Theme.fontFamilyMono
                font.pixelSize: Theme.fontSizeMedium
                color: Theme.text
            }
        }
        Label {
            Layout.fillWidth: true
            visible: root.row.registered
            text: qsTr("Leave a name empty to use the one the device reports.")
            wrapMode: Text.WordWrap
        }
        Text {
            objectName: "editClientError"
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
                objectName: "editClientCancel"
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: root.close()
            }
            QDButton {
                objectName: "editClientSave"
                text: qsTr("Save")
                enabled: !root.busy
                onClicked: root.save()
            }
        }
    }
}
