// Which restaurant and station this PC is. The support account's client list
// shows the names.
import QtQuick
import QtQuick.Layouts
import "../component"

ColumnLayout {
    id: root

    required property var mainController
    readonly property var devices: mainController ? mainController.cloudDeviceManager : null
    readonly property bool changed: devices !== null
        && (restaurantField.text.trim() !== devices.restaurantName
            || stationField.text.trim() !== devices.stationName)

    signal saved()

    spacing: Theme.spacingSmall

    function load() {
        if (!devices) return
        restaurantField.text = devices.restaurantName
        stationField.text = devices.stationName
    }

    function save() {
        if (!changed) return
        devices.saveStationNames(restaurantField.text, stationField.text)
        root.saved()
    }

    Component.onCompleted: load()

    Connections {
        target: root.devices
        function onStationNamesChanged() { root.load() }
    }

    component Label: Text {
        Layout.fillWidth: true
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.textSecondary
        elide: Text.ElideRight
    }

    component NameField: QDTextField {
        Layout.fillWidth: true
        // Equal halves, whatever the text is.
        Layout.preferredWidth: 1
        maximumLength: 128
        Keys.onReturnPressed: root.save()
        Keys.onEnterPressed: root.save()
    }

    GridLayout {
        Layout.fillWidth: true
        columns: 2
        columnSpacing: Theme.spacingSmall
        rowSpacing: 4

        Label { Layout.preferredWidth: 1; text: qsTr("Restaurant Name") }
        Label { Layout.preferredWidth: 1; text: qsTr("Station Name") }
        NameField {
            id: restaurantField
            objectName: "restaurantName"
            Accessible.name: qsTr("Restaurant Name")
        }
        NameField {
            id: stationField
            objectName: "stationName"
            Accessible.name: qsTr("Station Name")
        }
    }

    QDButton {
        objectName: "saveStationNames"
        Layout.fillWidth: true
        visible: root.changed
        text: qsTr("Save Names")
        onClicked: root.save()
    }
}
