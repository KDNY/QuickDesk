import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"
import "../quickdeskcomponent"

Item {
    id: root
    
    // Controller reference passed from MainWindow
    property var mainController
    
    // Aborted connections (window creation failed) - suppress state change toasts
    property var abortedConnections: ({})
    
    // Signal for connection request
    signal connectRequested(string deviceId, string password)
    
    // Signal for showing toast (unified toast in MainWindow)
    signal showToast(string message, int toastType)
    
    // All connection entry points fill the same form and use the same flow.
    function connectWithCredentials(deviceId, password) {
        if (deviceId === mainController.deviceId) {
            root.showToast(qsTr("This is the PC you are using"), 2)
            return
        }
        remoteDeviceSelector.deviceId = deviceId
        remotePasswordInput.text = password
        if (!/^\d{9}$/.test(deviceId)) {
            root.showToast(qsTr("Device ID must be 9 digits"), 2)
            return
        }
        if (password.length === 0) {
            root.showToast(qsTr("Please enter access password"), 2)
            return
        }
        connectBtn.connectingState = true
        root.connectRequested(deviceId, password)
    }

    // A client without a known password: fill in its ID, the technician enters
    // the access password and presses Connect.
    function askForPassword(deviceId) {
        remoteDeviceSelector.deviceId = deviceId
        remotePasswordInput.text = ""
        remotePasswordInput.forceActiveFocus()
        root.showToast(qsTr("Enter the access password of this device, then press Connect"), QDToast.Type.Info)
    }

    // Function to reset connecting state (called when duplicate connection detected)
    function resetConnectingState() {
        if (connectBtn) {
            connectBtn.resetConnectingState()
        }
    }
    
    Rectangle {
        anchors.fill: parent
        color: Theme.background
        
        // Left: this PC and the connect form (scrolls if the window is too low).
        Flickable {
            id: leftColumn
            objectName: "dashboardLeft"
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.margins: Theme.spacingLarge
            width: Math.max(280, Math.min(400, parent.width * 0.34))
            contentWidth: width
            contentHeight: leftContent.height
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: QDScrollBar { }

            ColumnLayout {
                id: leftContent
                width: leftColumn.width
                height: Math.max(implicitHeight, leftColumn.height)
                spacing: Theme.spacingLarge

                // Host Information Card
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingSmall
                
                    Text {
                        text: qsTr("Host Information")
                        font.pixelSize: Theme.fontSizeLarge
                        font.weight: Font.DemiBold
                        color: Theme.text
                    }
                
                    QDCard {
                        Layout.fillWidth: true
                        Layout.preferredHeight: cardColumn.implicitHeight + Theme.spacingLarge * 2

                        Column {
                            id: cardColumn
                            anchors.fill: parent
                            anchors.margins: Theme.spacingLarge
                            spacing: Theme.spacingMedium
                        
                            // Device ID
                            Text {
                                width: parent.width
                                text: qsTr("Device ID")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.textSecondary
                            }
                        
                            Row {
                                width: parent.width
                                height: copyIdBtn.height
                                spacing: Theme.spacingSmall
                            
                                Text {
                                    width: parent.width - copyIdBtn.width - parent.spacing
                                    text: mainController.deviceId || qsTr("Loading...")
                                    font.pixelSize: 26
                                    font.weight: Font.Bold
                                    font.family: "Consolas"
                                    color: mainController.deviceId ? Theme.primary : Theme.textDisabled
                                    elide: Text.ElideMiddle
                                    verticalAlignment: Text.AlignVCenter
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            
                                QDIconButton {
                                    id: copyIdBtn
                                    iconSource: FluentIconGlyph.copyGlyph
                                    enabled: mainController.deviceId && mainController.deviceId.length > 0
                                    anchors.verticalCenter: parent.verticalCenter
                                    onClicked: {
                                        mainController.copyToClipboard(mainController.deviceId)
                                        root.showToast(qsTr("Device ID copied"), QDToast.Type.Success)
                                    }
                                
                                    QDToolTip {
                                        visible: parent.hovered
                                        text: qsTr("Copy Device ID")
                                    }
                                }
                            }
                        
                            Rectangle {
                                width: parent.width
                                height: 1
                                color: Theme.border
                            }
                        
                            // Temporary Password Header with Auto-refresh Info
                            Row {
                                width: parent.width
                                spacing: Theme.spacingXXLarge
                            
                                Text {
                                    text: qsTr("Access Code")
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.textSecondary
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            
                                Text {
                                    text: qsTr("Auto-refresh: ") + (mainController.nextAccessCodeRefreshTime || qsTr("Never"))
                                    font.pixelSize: Theme.fontSizeSmall - 1
                                    color: Theme.textSecondary
                                    anchors.verticalCenter: parent.verticalCenter
                                    visible: mainController.accessCode
                                }
                            }
                        
                            Row {
                                width: parent.width
                                height: refreshBtn.height
                                spacing: Theme.spacingSmall
                            
                                Text {
                                    width: parent.width - refreshBtn.width - copyPwdBtn.width - parent.spacing * 2
                                    text: mainController.accessCode || qsTr("Loading...")
                                    font.pixelSize: 24
                                    font.weight: Font.Bold
                                    font.family: "Consolas"
                                    color: mainController.accessCode ? Theme.success : Theme.textDisabled
                                    verticalAlignment: Text.AlignVCenter
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            
                                QDIconButton {
                                    id: refreshBtn
                                    iconSource: FluentIconGlyph.refreshGlyph
                                    enabled: mainController.signalingState === "connected"
                                    anchors.verticalCenter: parent.verticalCenter
                                    onClicked: {
                                        console.log("Refresh access code clicked")
                                        mainController.refreshAccessCode()
                                    }
                                
                                    QDToolTip {
                                        visible: parent.hovered
                                        text: mainController.signalingState === "connected" ? 
                                              qsTr("Refresh Access Code") : qsTr("Connect to server first")
                                    }
                                }
                            
                                QDIconButton {
                                    id: copyPwdBtn
                                    iconSource: FluentIconGlyph.copyGlyph
                                    enabled: mainController.accessCode && mainController.accessCode.length > 0
                                    anchors.verticalCenter: parent.verticalCenter
                                    onClicked: {
                                        mainController.copyToClipboard(mainController.accessCode)
                                        root.showToast(qsTr("Access Code copied"), QDToast.Type.Success)
                                    }
                                
                                    QDToolTip {
                                        visible: parent.hovered
                                        text: qsTr("Copy Access Code")
                                    }
                                }
                            }
                        
                            QDButton {
                                width: parent.width
                                text: qsTr("Copy Device Info")
                                buttonType: QDButton.Type.Secondary
                                iconText: FluentIconGlyph.shareGlyph
                                enabled: mainController.deviceId && mainController.deviceId.length > 0
                                         && mainController.accessCode && mainController.accessCode.length > 0
                                onClicked: {
                                    var serverUrl = mainController.serverManager.serverUrl
                                    var deviceId = mainController.deviceId
                                    var accessCode = mainController.accessCode
                                    var shareText = qsTr("Device ID") + ": " + deviceId + "\n"
                                                  + qsTr("Access Code") + ": " + accessCode
                                    var webclientUrl = mainController.presetManager.webclientUrl
                                    if (webclientUrl) {
                                        var accessLink = webclientUrl + "?server="
                                            + encodeURIComponent(serverUrl)
                                            + "&device=" + encodeURIComponent(deviceId)
                                            + "&code=" + encodeURIComponent(accessCode)
                                        shareText += "\n" + qsTr("Access Link") + ": " + accessLink
                                    }
                                    mainController.copyToClipboard(shareText)
                                    root.showToast(qsTr("Device info copied to clipboard"), QDToast.Type.Success)
                                }
                            }

                            StationNamesForm {
                                width: parent.width
                                mainController: root.mainController
                                onSaved: root.showToast(qsTr("Names saved"), QDToast.Type.Success)
                            }

                            // Who is viewing this PC right now, each with a way to end it.
                            Repeater {
                                model: mainController && mainController.hostManager ? mainController.hostManager.clientIds : []

                                RowLayout {
                                    required property string modelData
                                    objectName: "viewerRow"
                                    width: cardColumn.width
                                    spacing: Theme.spacingSmall

                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Viewing this PC: %1").arg(
                                            mainController.cloudDeviceManager.getDeviceDisplayName(
                                                mainController.hostManager.getClientDeviceId(modelData) || modelData))
                                        font.pixelSize: Theme.fontSizeSmall
                                        color: Theme.warning
                                        elide: Text.ElideRight
                                    }

                                    QDIconButton {
                                        objectName: "viewerDisconnect"
                                        iconSource: FluentIconGlyph.cancelGlyph
                                        buttonSize: QDIconButton.Size.Small
                                        onClicked: mainController.hostManager.kickClient(modelData)

                                        QDToolTip {
                                            visible: parent.hovered
                                            text: qsTr("Disconnect")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            
                // Connect to Remote Card
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: Theme.spacingSmall
                
                    Text {
                        text: qsTr("Connect to Remote")
                        font.pixelSize: Theme.fontSizeLarge
                        font.weight: Font.DemiBold
                        color: Theme.text
                    }
                
                    QDCard {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumHeight: connectCardColumn.implicitHeight + Theme.spacingLarge * 2

                        Column {
                            id: connectCardColumn
                            anchors.fill: parent
                            anchors.margins: Theme.spacingLarge
                            spacing: Theme.spacingMedium
                        
                            // Device ID input with history
                            Column {
                                width: parent.width
                                spacing: 4
                            
                                Text {
                                    text: qsTr("Remote Device ID")
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.textSecondary
                                }
                            
                                RemoteDeviceSelector {
                                    id: remoteDeviceSelector
                                    width: parent.width
                                    placeholderText: qsTr("Enter 9-digit device ID")
                                    mainController: root.mainController
                                
                                    deviceList: mainController && mainController.remoteDeviceManager ? 
                                               mainController.remoteDeviceManager.deviceList : []
                                
                                    // When user selects a device from history
                                    onDeviceSelected: function(deviceId) {
                                        console.log("Device selected from history:", deviceId)
                                        // Auto-fill password
                                        var savedPassword = mainController.remoteDeviceManager.getDevicePassword(deviceId)
                                        if (savedPassword) {
                                            remotePasswordInput.text = savedPassword
                                        }
                                    }
                                
                                    // When user deletes a device from history
                                    onDeviceDeleted: function(deviceId) {
                                        console.log("Deleting device from history:", deviceId)
                                        mainController.remoteDeviceManager.removeDevice(deviceId)
                                        root.showToast(qsTr("Device removed from history"), 1) // Info type
                                    
                                        // Clear input if the deleted device was currently entered
                                        if (remoteDeviceSelector.deviceId === deviceId) {
                                            remoteDeviceSelector.deviceId = ""
                                            remotePasswordInput.text = ""
                                        }
                                    }
                                }
                            
                                Text {
                                    visible: remoteDeviceSelector.deviceId.length > 0 && remoteDeviceSelector.deviceId.length !== 9
                                    text: qsTr("Device ID must be 9 digits")
                                    font.pixelSize: Theme.fontSizeSmall - 1
                                    color: Theme.error
                                }
                            }
                        
                            // Password input
                            Column {
                                width: parent.width
                                spacing: 4
                            
                                Text {
                                    text: qsTr("Access Password")
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.textSecondary
                                }
                            
                                QDTextField {
                                    id: remotePasswordInput
                                    width: parent.width
                                    placeholderText: qsTr("Enter access password")
                                    echoMode: showPasswordBtn.checked ? TextInput.Normal : TextInput.Password
                                
                                    Row {
                                        anchors.right: parent.right
                                        anchors.rightMargin: Theme.spacingSmall
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 4
                                    
                                        QDIconButton {
                                            id: showPasswordBtn
                                            iconSource: checked ? FluentIconGlyph.redEyeGlyph : FluentIconGlyph.viewGlyph
                                            buttonSize: QDIconButton.Size.Small
                                            buttonStyle: QDIconButton.Style.Transparent
                                            checkable: true
                                        
                                            QDToolTip {
                                                visible: parent.hovered
                                                text: showPasswordBtn.checked ? qsTr("Hide password") : qsTr("Show password")
                                            }
                                        }
                                    }
                                }
                            }
                        
                            // Connect button
                            QDButton {
                                id: connectBtn
                                width: parent.width
                                text: qsTr("Connect")
                                buttonType: QDButton.Type.Primary
                                enabled: remoteDeviceSelector.deviceId.length === 9 && 
                                         remotePasswordInput.text.length > 0 &&
                                         !connectingState
                            
                                property bool connectingState: false
                            
                                // Function to reset connecting state
                                function resetConnectingState() {
                                    connectingState = false
                                }
                            
                                onClicked: root.connectWithCredentials(
                                    remoteDeviceSelector.deviceId, remotePasswordInput.text)

                                // Reset connecting state after timeout
                                Timer {
                                    id: connectTimeout
                                    interval: 10000  // 10 seconds timeout
                                    running: parent.connectingState
                                    onTriggered: {
                                        parent.connectingState = false
                                    }
                                }
                            }
                        }
                    }
                }
            
            }
        }

        // Right: every client device of the support account.
        ClientListPanel {
            objectName: "dashboardClients"
            anchors.left: leftColumn.right
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.margins: Theme.spacingLarge
            mainController: root.mainController

            onConnectRequested: function(row) { clientActions.connectTo(row) }
            onEditRequested: function(row) { clientActions.edit(row) }
            onDeleteRequested: function(row) { clientActions.remove(row) }
            onLoginRequested: loginDialog.open()
            onAddClientRequested: addClientDialog.openFor(
                /^\d{9}$/.test(remoteDeviceSelector.deviceId) ? remoteDeviceSelector.deviceId : "")
        }
    }

    LoginDialog {
        id: loginDialog
        mainController: root.mainController
    }

    ClientActions {
        id: clientActions
        mainController: root.mainController
        onConnectRequested: function(deviceId, password) { root.connectWithCredentials(deviceId, password) }
        onPasswordNeeded: function(deviceId) { root.askForPassword(deviceId) }
        onShowToast: function(message, toastType) { root.showToast(message, toastType) }
    }

    AddClientDialog {
        id: addClientDialog
        mainController: root.mainController
        onAdded: function(deviceId) { root.showToast(qsTr("Device %1 added").arg(deviceId), QDToast.Type.Success) }
    }

    // Listen to connection state changes
    Connections {
        target: mainController.clientManager
        
        function onConnectionStateChanged(deviceId, state, hostInfo) {
            console.log("Connection state changed:", deviceId, state)
            
            // Reset connecting state (use id reference)
            if (connectBtn) {
                connectBtn.connectingState = false
            }
            
            // Skip toasts for aborted connections (window creation failed)
            if (root.abortedConnections && root.abortedConnections[deviceId]) {
                return
            }
            
            if (state === "connected") {
                root.showToast(qsTr("Connected successfully"), 0) // Success type
            } else if (state === "failed") {
                var errorMsg = hostInfo.error || qsTr("Connection failed")
                root.showToast(qsTr("Connection failed: ") + errorMsg, 2) // Error type
            } else if (state === "disconnected") {
                root.showToast(qsTr("Disconnected"), 1) // Info type
            }
        }
        
        function onErrorOccurred(deviceId, code, message) {
            console.log("Connection error:", deviceId, code, message)
            root.showToast(qsTr("Error: ") + message, 2) // Error type
            
            // Reset connecting state (use id reference)
            if (connectBtn) {
                connectBtn.connectingState = false
            }
        }
    }
    
    Component.onCompleted: {
        console.log("RemoteControlPage loaded, size:", width, "x", height)
        console.log("mainController:", mainController)
        if (mainController) {
            console.log("  deviceId:", mainController.deviceId)
        }
    }
    
    // Connect to refresh access code result
    Connections {
        target: mainController.hostManager
        function onRefreshAccessCodeResult(success, errorCode, errorMessage) {
            if (success) {
                root.showToast(qsTr("Access code refreshed successfully"), QDToast.Type.Success)
            } else {
                root.showToast(qsTr("Refresh failed: ") + errorMessage, QDToast.Type.Error)
            }
        }
    }
}
