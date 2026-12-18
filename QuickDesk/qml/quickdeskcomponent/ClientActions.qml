// Connect, Edit and Delete for one client row (util/ClientRows.js), the same on
// the Remote Control and Device List pages.
import QtQuick
import "../component"

Item {
    id: root

    property var mainController

    // Password known (the account's access code, or the one saved with a favorite).
    signal connectRequested(string deviceId, string password)
    // The technician has to enter it.
    signal passwordNeeded(string deviceId)
    signal showToast(string message, int toastType)

    function connectTo(row) {
        if (row.own) {
            root.showToast(qsTr("This is the PC you are using"), QDToast.Type.Info)
        } else if (row.registered && !row.online) {
            root.showToast(qsTr("This device is offline"), QDToast.Type.Info)
        } else {
            var password = row.signedIn ? mainController.cloudDeviceManager.getDeviceAccessCode(row.deviceId) : ""
            password = password || row.password
            if (password) root.connectRequested(row.deviceId, password)
            else root.passwordNeeded(row.deviceId)
        }
    }

    function edit(row) { editDialog.openFor(row) }
    function remove(row) { deleteDialog.openFor(row) }

    EditClientDialog {
        id: editDialog
        mainController: root.mainController
        onSaved: root.showToast(qsTr("Client saved"), QDToast.Type.Success)
    }

    DeleteClientDialog {
        id: deleteDialog
        mainController: root.mainController
        onDeleted: root.showToast(qsTr("Client deleted"), QDToast.Type.Success)
    }
}
