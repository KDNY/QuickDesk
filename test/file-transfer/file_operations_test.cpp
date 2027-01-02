// Copyright 2026 QuickDesk Authors
#include "FileOperations.h"
#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QTemporaryDir>
#include <cstdlib>

using namespace quickdesk;

#define VERIFY(condition) do { \
    if (!(condition)) qFatal("%s:%d: %s", __FILE__, __LINE__, #condition); \
} while (false)

static void write(const QString& path, const QByteArray& data)
{
    QFile f(path);
    VERIFY(f.open(QIODevice::WriteOnly));
    VERIFY(f.write(data) == data.size());
}

static QByteArray read(const QString& path)
{
    QFile f(path);
    VERIFY(f.open(QIODevice::ReadOnly));
    return f.readAll();
}

int main(int argc, char** argv)
{
    QCoreApplication app(argc, argv);
    for (const char* good : {"Menu", "报告.txt", ".hidden", "a b", "Console", "com10", "nul1"})
        VERIFY(validEntryName(QString::fromUtf8(good)));
    for (const char* bad : {"", ".", "..", "a/b", "a\\b", "C:", "a:b", "a*", "a?", "\"", "<", ">", "|",
                            "a\n", "dot.", "space ", "CON", "nul.txt", "Com1", "lpt9.log"})
        VERIFY(!validEntryName(QString::fromUtf8(bad)));
    VERIFY(!validEntryName(QString(256, 'a')));

    VERIFY(joinPath({}, "C:\\") == "C:/" && joinPath({}, "C:") == "C:/" && joinPath({}, "/") == "/");
    VERIFY(joinPath("C:/", "Downloads") == "C:/Downloads" && joinPath("C:/Downloads", "a") == "C:/Downloads/a");
    VERIFY(parentPath("C:/Downloads/a") == "C:/Downloads" && parentPath("C:/Downloads") == "C:/");
    VERIFY(parentPath("C:/").isEmpty() && parentPath("/home") == "/" && parentPath("/home/a") == "/home");

    QTemporaryDir temp;
    VERIFY(temp.isValid());
    const QString root = temp.path();
    auto made = createFolder(root, "Menu");
    VERIFY(made.ok && made.name == "Menu" && QFileInfo(root + "/Menu").isDir());
    VERIFY(createFolder(root, "Menu").error == "exists");
    VERIFY(createFolder(root, "Menu", true).name == "Menu (1)");
    VERIFY(createFolder(root, "Menu", true).name == "Menu (2)");
    VERIFY(createFolder(root, "../out").error == "name");
    VERIFY(createFolder(root + "/missing", "a").error == "missing");
    VERIFY(createFolder(root + "/Menu/..", "a").error == "missing");
    VERIFY(createFolder("relative", "a").error == "missing");
    VERIFY(createFolder("//server/share", "a").error == "missing");

    write(root + "/one.txt", "one");
    write(root + "/two.txt", "two");
    VERIFY(renameEntry(root, "one.txt", "two.txt").error == "exists");
    VERIFY(read(root + "/one.txt") == "one" && read(root + "/two.txt") == "two");
    VERIFY(renameEntry(root, "one.txt", "Menu").error == "exists");
    VERIFY(renameEntry(root, "one.txt", "Menu/one.txt").error == "name");
    VERIFY(renameEntry(root, "../one.txt", "b").error == "missing");
    VERIFY(renameEntry(root, "gone.txt", "b").error == "missing");
    VERIFY(renameEntry(root, "one.txt", "three.txt").name == "three.txt");
    VERIFY(read(root + "/three.txt") == "one" && !QFile::exists(root + "/one.txt"));
    VERIFY(renameEntry(root, "three.txt", "THREE.txt").ok);
    VERIFY(QDir(root).entryList(QDir::Files).contains("THREE.txt"));
    write(root + "/Menu/inside.txt", "inside");
    VERIFY(renameEntry(root, "Menu", "Lunch").ok && read(root + "/Lunch/inside.txt") == "inside");
#ifdef Q_OS_WIN
    {
        QFile open(root + "/Lunch/inside.txt");
        VERIFY(open.open(QIODevice::ReadOnly));
        const auto busy = renameEntry(root, "Lunch", "Dinner");
        VERIFY(!busy.ok && (busy.error == "denied" || busy.error == "failed"));
        VERIFY(QFileInfo(root + "/Lunch").isDir() && !QFileInfo::exists(root + "/Dinner"));
    }
#endif

    // What the other computer asks for.
    const auto ask = [&](const QString& operation, const QString& name, bool allowed = true) {
        return answerFileManagerRequest({{"id", "7"}, {"type", "fileManager"}, {"operation", operation},
            {"parent", root}, {"name", name}, {"newName", "Asked 2"}, {"numbered", true}}, allowed);
    };
    VERIFY(ask("check", {}).value("ok").toBool() && ask("check", {}).value("id").toString() == "7");
    VERIFY(ask("check", {}).value("type").toString() == "fileManagerResult");
    VERIFY(ask("createFolder", "Asked").value("name").toString() == "Asked");
    VERIFY(ask("rename", "Asked").value("ok").toBool() && QFileInfo(root + "/Asked 2").isDir());
    VERIFY(!ask("delete", "Asked 2").value("ok").toBool());
    VERIFY(ask("check", {}, false).value("error").toString() == "off");
    VERIFY(ask("createFolder", "Refused", false).value("error").toString() == "off");
    VERIFY(ask("rename", "Asked 2", false).value("error").toString() == "off");
    VERIFY(!QFileInfo::exists(root + "/Refused") && QFileInfo(root + "/Asked 2").isDir());
    return EXIT_SUCCESS;
}
