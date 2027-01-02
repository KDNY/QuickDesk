// Copyright 2026 QuickDesk Authors
#include "FileOperations.h"

#include <QDir>
#include <QFileInfo>
#include <QRegularExpression>

#ifdef Q_OS_WIN
#include <windows.h>
#endif

namespace quickdesk {
namespace {

// A folder on a drive of this computer, written out in full. Network paths
// would make Windows sign in to another server.
bool usableParent(const QString& parent)
{
    const QString path = QDir::fromNativeSeparators(parent);
#ifdef Q_OS_WIN
    static const QRegularExpression drive(QStringLiteral("^[A-Za-z]:/"));
    if (!drive.match(path).hasMatch()) return false;
#else
    if (!path.startsWith('/')) return false;
#endif
    if (path.split('/').contains(QStringLiteral(".."))) return false;
    const QFileInfo folder(path);
    return folder.isDir() && !folder.isSymLink() && !folder.isJunction();
}

FileOperation failure(const char* error)
{
    return {false, {}, QString::fromLatin1(error)};
}

} // namespace

bool validEntryName(const QString& name)
{
    static const QRegularExpression forbidden(QStringLiteral(R"([\x00-\x1f\\/:*?"<>|])"));
    static const QRegularExpression device(
        QStringLiteral(R"(^(con|prn|aux|nul|com[0-9]|lpt[0-9])\s*(\..*)?$)"),
        QRegularExpression::CaseInsensitiveOption);
    return !name.isEmpty() && name.size() <= 255 && !name.endsWith('.') && !name.endsWith(' ') &&
           !name.contains(forbidden) && !device.match(name).hasMatch();
}

QString joinPath(const QString& parent, const QString& name)
{
    if (parent.isEmpty()) {
        static const QRegularExpression drive(QStringLiteral(R"(^[A-Za-z]:[\\/]?$)"));
        return drive.match(name).hasMatch() ? name.left(2) + '/' : name;
    }
    return parent.endsWith('/') ? parent + name : parent + '/' + name;
}

QString parentPath(const QString& path)
{
    const auto slash = path.lastIndexOf('/');
    if (slash < 0 || slash == path.size() - 1) return {};
    return path.left(slash == 0 || path.at(slash - 1) == ':' ? slash + 1 : slash);
}

FileOperation createFolder(const QString& parent, const QString& name, bool numbered)
{
    if (!validEntryName(name)) return failure("name");
    if (!usableParent(parent)) return failure("missing");
    const QDir dir(parent);
    for (int i = 0; i < (numbered ? 1000 : 1); ++i) {
        const QString wanted = i ? QStringLiteral("%1 (%2)").arg(name).arg(i) : name;
        // mkdir fails when something has the name, also when it got it just now.
        if (dir.mkdir(wanted)) return {true, wanted, {}};
        if (!QFileInfo::exists(dir.filePath(wanted)))
            return failure(QFileInfo(parent).isWritable() ? "failed" : "denied");
    }
    return failure("exists");
}

FileOperation renameEntry(const QString& parent, const QString& name, const QString& newName)
{
    if (!validEntryName(newName)) return failure("name");
    if (name.isEmpty() || name == "." || name == ".." || name.contains('/') || name.contains('\\') ||
        !usableParent(parent))
        return failure("missing");
    const QDir dir(parent);
    const QFileInfo entry(dir.filePath(name));
    if (!entry.exists() || entry.isSymLink() || entry.isJunction()) return failure("missing");
    if (name == newName) return {true, newName, {}};
#ifdef Q_OS_WIN
    // Not QFile::rename: that copies the file when Windows refuses the rename.
    const auto native = [&](const QString& file) {
        return (QStringLiteral("\\\\?\\") +
                QDir::toNativeSeparators(QDir::cleanPath(dir.absoluteFilePath(file)))).toStdWString();
    };
    if (MoveFileExW(native(name).c_str(), native(newName).c_str(), 0)) return {true, newName, {}};
    switch (GetLastError()) {
    case ERROR_ALREADY_EXISTS:
    case ERROR_FILE_EXISTS:
        return failure("exists");
    case ERROR_FILE_NOT_FOUND:
    case ERROR_PATH_NOT_FOUND:
        return failure("missing");
    case ERROR_ACCESS_DENIED:
        return failure(QFileInfo::exists(dir.filePath(newName)) &&
                       name.compare(newName, Qt::CaseInsensitive) != 0 ? "exists" : "denied");
    default:
        return failure("failed");
    }
#else
    if (QFileInfo::exists(dir.filePath(newName)) && name.compare(newName, Qt::CaseInsensitive) != 0)
        return failure("exists");
    return QDir(parent).rename(name, newName) ? FileOperation{true, newName, {}} : failure("failed");
#endif
}

QJsonObject answerFileManagerRequest(const QJsonObject& request, bool allowed)
{
    const QString operation = request.value("operation").toString();
    const QString parent = request.value("parent").toString();
    const QString name = request.value("name").toString();
    FileOperation result = failure("failed");
    if (!allowed) result = failure("off");
    else if (operation == QLatin1String("check")) result = {true, {}, {}};
    else if (operation == QLatin1String("createFolder"))
        result = createFolder(parent, name, request.value("numbered").toBool());
    else if (operation == QLatin1String("rename"))
        result = renameEntry(parent, name, request.value("newName").toString());
    return {{"id", request.value("id")}, {"type", "fileManagerResult"}, {"ok", result.ok},
            {"name", result.name}, {"error", result.error}};
}

} // namespace quickdesk
