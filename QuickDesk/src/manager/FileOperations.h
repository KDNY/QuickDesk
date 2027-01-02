// Copyright 2026 QuickDesk Authors
// New folder and rename for the File Manager, on this computer and, through
// the session's message channel, on the remote one.
#ifndef QUICKDESK_MANAGER_FILEOPERATIONS_H
#define QUICKDESK_MANAGER_FILEOPERATIONS_H

#include <QJsonObject>
#include <QString>

namespace quickdesk {

struct FileOperation {
    bool ok = false;
    QString name;   // the name it has now
    QString error;  // "name", "exists", "missing", "denied", "failed" or "off"
};

// One name inside a folder, never a path. Uses the rules of Windows on every
// system, so a folder can be sent both ways.
bool validEntryName(const QString& name);

// The File Manager shows names; these follow them from the list of drives.
QString joinPath(const QString& parent, const QString& name);
QString parentPath(const QString& path);

// Neither replaces anything. numbered: "Menu (1)" when "Menu" is taken.
FileOperation createFolder(const QString& parent, const QString& name, bool numbered = false);
FileOperation renameEntry(const QString& parent, const QString& name, const QString& newName);

// Answers a {"type":"fileManager"} message of the controlling computer.
QJsonObject answerFileManagerRequest(const QJsonObject& request, bool allowed);

} // namespace quickdesk
#endif
