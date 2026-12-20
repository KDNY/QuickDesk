// Registers a client device to the signed-in support account. The server checks
// the device's current access code; without it nobody can claim a device.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"

Popup {
    id: root

    required property var mainController
    property bool busy: false
    property string errorMessage: ""

    signal added(string deviceId)

    modal: true
    anchors.centerIn: parent
    width: 380
    padding: Theme.spacingXLarge

    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusLarge
        border.width: Theme.borderWidthThin
        border.color: Theme.border
    }

    function openFor(deviceId) {
        idField.text = deviceId
        codeField.text = ""
        restaurantField.text = ""
        stationField.text = ""
        errorMessage = ""
        busy = false
        open()
        if (idField.acceptableInput) codeField.forceActiveFocus()
        else idField.forceActiveFocus()
    }

    function submit() {
        if (!addButton.enabled) return
        errorMessage = ""
        busy = true
        mainController.cloudDeviceManager.addDevice(idField.text, codeField.text.trim())
    }

    // Only typed names are sent: without one the device's own name is shown.
    function typedNames() {
        var names = {}
        if (restaurantField.text.trim() !== "") names.restaurant_name = restaurantField.text.trim()
        if (stationField.text.trim() !== "") names.station_name = stationField.text.trim()
        return names
    }

    function finish(deviceId) {
        busy = false
        close()
        added(deviceId)
    }

    onClosed: codeField.text = ""

    Connections {
        target: root.mainController ? root.mainController.cloudDeviceManager : null
        function onAddDeviceFinished(deviceId, errorCode) {
            if (!root.visible || deviceId !== idField.text) return
            if (errorCode === "") {
                var names = root.typedNames()
                if (Object.keys(names).length === 0) root.finish(deviceId)
                else root.mainController.cloudDeviceManager.renameClient(deviceId, names)
                return
            }
            root.busy = false
            if (errorCode === "INVALID_CODE") {
                root.errorMessage = qsTr("The access code is not correct")
            } else if (errorCode === "DEVICE_NOT_FOUND") {
                root.errorMessage = qsTr("No device has this Device ID")
            } else if (errorCode === "TOO_MANY_ATTEMPTS") {
                root.errorMessage = qsTr("Too many attempts. Wait a while and try again.")
            } else {
                root.errorMessage = root.mainController.authManager.refusalText(errorCode)
                    || qsTr("The device could not be added. Check the connection and try again.")
            }
        }
        function onClientSaved(deviceId, errorCode) {
            if (!root.visible || !root.busy || deviceId !== idField.text) return
            if (errorCode === "") {
                root.finish(deviceId)
                return
            }
            root.busy = false
            root.errorMessage = qsTr("The device was added, but its names could not be saved. Check the connection and try again.")
        }
    }

    contentItem: ColumnLayout {
        spacing: Theme.spacingMedium

        Text {
            text: qsTr("Add client")
            font.pixelSize: Theme.fontSizeXLarge
            font.weight: Font.DemiBold
            color: Theme.text
        }
        Text {
            Layout.fillWidth: true
            text: qsTr("Enter the Device ID and access code shown in DialPOS Support on the device. It stays in your list after this, also while offline.")
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }
        QDTextField {
            id: idField
            objectName: "addClientId"
            Layout.fillWidth: true
            placeholderText: qsTr("Enter 9-digit device ID")
            validator: RegularExpressionValidator { regularExpression: /^\d{9}$/ }
            Keys.onReturnPressed: root.submit()
        }
        QDTextField {
            id: codeField
            objectName: "addClientCode"
            Layout.fillWidth: true
            placeholderText: qsTr("Enter access code")
            echoMode: TextInput.Password
            Keys.onReturnPressed: root.submit()
        }
        QDTextField {
            id: restaurantField
            objectName: "addClientRestaurant"
            Layout.fillWidth: true
            placeholderText: qsTr("Business Name (optional)")
            maximumLength: 128
            Accessible.name: placeholderText
            Keys.onReturnPressed: root.submit()
        }
        QDTextField {
            id: stationField
            objectName: "addClientStation"
            Layout.fillWidth: true
            placeholderText: qsTr("Station Name (optional)")
            maximumLength: 128
            Accessible.name: placeholderText
            Keys.onReturnPressed: root.submit()
        }
        Text {
            Layout.fillWidth: true
            text: qsTr("Leave a name empty to use the one the device reports.")
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }
        Text {
            objectName: "addClientError"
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
                text: qsTr("Cancel")
                buttonType: QDButton.Type.Secondary
                onClicked: root.close()
            }
            QDButton {
                id: addButton
                objectName: "addClientSubmit"
                text: qsTr("Add")
                enabled: !root.busy && idField.acceptableInput && codeField.text.trim().length > 0
                onClicked: root.submit()
            }
        }
    }
}
