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

    onClosed: codeField.text = ""

    Connections {
        target: root.mainController ? root.mainController.cloudDeviceManager : null
        function onAddDeviceFinished(deviceId, errorCode) {
            if (!root.visible || deviceId !== idField.text) return
            root.busy = false
            if (errorCode === "") {
                root.close()
                root.added(deviceId)
            } else if (errorCode === "INVALID_CODE") {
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
