import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../component"

Item {
    id: root

    property bool showLicenses: false

    // THIRD_PARTY_LICENSES: every component has its name between two lines of "="
    readonly property var licenses: {
        const parts = THIRD_PARTY_LICENSES.split(/^={80}\n(.+)\n={80}\n/m)
        const list = []
        for (let i = 1; i < parts.length; i += 2)
            list.push({ "name": parts[i], "text": parts[i + 1].trim() })
        return list
    }

    onVisibleChanged: if (!visible) showLicenses = false

    Rectangle {
        anchors.fill: parent
        color: Theme.background
    }

    Flickable {
        objectName: "aboutMain"
        visible: !root.showLicenses
        anchors.fill: parent
        contentWidth: width
        contentHeight: contentColumn.implicitHeight
        clip: true

        ScrollBar.vertical: QDScrollBar {}

        Column {
            id: contentColumn
            width: parent.width
            spacing: Theme.spacingLarge

            Item { width: 1; height: Theme.spacingMedium }

            Text {
                x: Theme.spacingXLarge
                text: qsTr("About")
                font.pixelSize: Theme.fontSizeHeading
                font.weight: Font.Bold
                color: Theme.text
            }

            // App Info Card
            QDCard {
                x: Theme.spacingXLarge
                width: parent.width - Theme.spacingXLarge * 2
                height: appInfoColumn.implicitHeight + Theme.spacingLarge * 2

                Column {
                    id: appInfoColumn
                    width: parent.width - Theme.spacingLarge * 2
                    anchors.centerIn: parent
                    spacing: Theme.spacingLarge

                    Row {
                        width: parent.width
                        spacing: Theme.spacingLarge

                        Image {
                            width: 64
                            height: 64
                            source: "qrc:/image/tray/logo.png"
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                        }

                        Column {
                            width: parent.width - 64 - parent.spacing
                            spacing: Theme.spacingXSmall
                            anchors.verticalCenter: parent.verticalCenter

                            Text {
                                text: "DialPOS Support"
                                font.pixelSize: Theme.fontSizeXLarge
                                font.weight: Font.Bold
                                color: Theme.text
                            }

                            Text {
                                text: qsTr("Version") + " " + APP_VERSION
                                font.pixelSize: Theme.fontSizeMedium
                                color: Theme.textSecondary
                            }

                            Text {
                                text: qsTr("Published by KDNY")
                                font.pixelSize: Theme.fontSizeMedium
                                color: Theme.textSecondary
                            }
                        }
                    }

                    Rectangle { width: parent.width; height: 1; color: Theme.border }

                    Text {
                        width: parent.width
                        text: qsTr("Intelligent remote support and AI-powered business management.")
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.DemiBold
                        color: Theme.text
                        wrapMode: Text.WordWrap
                    }

                    Text {
                        width: parent.width
                        text: qsTr("Manage connected devices, provide remote technical assistance, and integrate authorized AI agents with your business operations.")
                        font.pixelSize: Theme.fontSizeMedium
                        color: Theme.text
                        wrapMode: Text.WordWrap
                        lineHeight: 1.4
                    }
                }
            }

            // Links Card
            QDCard {
                x: Theme.spacingXLarge
                width: parent.width - Theme.spacingXLarge * 2
                height: linksColumn.implicitHeight + Theme.spacingLarge * 2

                Column {
                    id: linksColumn
                    width: parent.width - Theme.spacingLarge * 2
                    anchors.centerIn: parent
                    spacing: Theme.spacingMedium

                    Text {
                        text: qsTr("Links")
                        font.pixelSize: Theme.fontSizeLarge
                        font.weight: Font.DemiBold
                        color: Theme.text
                    }

                    Rectangle { width: parent.width; height: 1; color: Theme.border }

                    Repeater {
                        model: [
                            { "icon": FluentIconGlyph.globeGlyph, "name": qsTr("Official Website"), "url": "https://desk.dialpos.com" },
                            { "icon": FluentIconGlyph.linkGlyph, "name": "DialPOS", "url": "https://dialpos.com" },
                            { "icon": FluentIconGlyph.linkGlyph, "name": qsTr("Company Website"), "url": "https://www.kdny.net" },
                            { "icon": FluentIconGlyph.mailGlyph, "name": qsTr("Contact Support"), "url": "https://dialpos.com/contact" },
                            { "icon": FluentIconGlyph.documentGlyph, "name": qsTr("Third-Party Licenses"), "url": "" }
                        ]

                        QDListItem {
                            required property var modelData

                            objectName: modelData.url === "" ? "aboutLicenses" : ""
                            width: linksColumn.width
                            iconSource: modelData.icon
                            text: modelData.name
                            subtitle: modelData.url === "" ? qsTr("Software by others in this app") : modelData.url
                            showChevron: true
                            onClicked: {
                                if (modelData.url === "")
                                    root.showLicenses = true
                                else
                                    Qt.openUrlExternally(modelData.url)
                            }
                        }
                    }
                }
            }

            Item { width: 1; height: Theme.spacingXLarge }
        }
    }

    ColumnLayout {
        visible: root.showLicenses
        anchors.fill: parent
        anchors.margins: Theme.spacingXLarge
        anchors.bottomMargin: 0
        spacing: Theme.spacingLarge

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacingMedium

            QDIconButton {
                objectName: "aboutLicensesBack"
                iconSource: FluentIconGlyph.backGlyph
                onClicked: root.showLicenses = false
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("Third-Party Licenses")
                font.pixelSize: Theme.fontSizeHeading
                font.weight: Font.Bold
                color: Theme.text
                elide: Text.ElideRight
            }
        }

        Text {
            Layout.fillWidth: true
            text: qsTr("DialPOS Support contains software by others. Select an entry to read its copyright notice and license. The same texts are in the licenses folder of the program.")
            font.pixelSize: Theme.fontSizeMedium
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }

        ListView {
            id: licenseList
            objectName: "aboutLicenseList"

            property int openIndex: -1

            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: root.showLicenses ? root.licenses : []
            onModelChanged: openIndex = -1
            ScrollBar.vertical: QDScrollBar {}

            delegate: Column {
                id: entry

                required property int index
                required property var modelData
                readonly property bool open: ListView.view.openIndex === index

                width: ListView.view.width - Theme.spacingLarge  // room for the scroll bar

                QDListItem {
                    width: parent.width
                    text: entry.modelData.name
                    trailing: entry.open ? "−" : "+"
                    onClicked: licenseList.openIndex = entry.open ? -1 : entry.index
                }

                Loader {
                    active: entry.open
                    visible: active
                    width: parent.width

                    sourceComponent: TextEdit {
                        width: parent.width
                        padding: Theme.spacingMedium
                        text: entry.modelData.text
                        textFormat: TextEdit.PlainText
                        readOnly: true
                        selectByMouse: true
                        wrapMode: TextEdit.Wrap
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.textSecondary
                        selectionColor: Theme.primary
                    }
                }
            }
        }
    }
}
