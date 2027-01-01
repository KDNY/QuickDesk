// Copyright 2026 QuickDesk Authors
// The File Manager between two computers: the real ClientManager here, the real
// HostManager and SkillHostManager there. Only the connection programs in
// between are played by this test. Like the real host they know only the IDs of
// the folder that was listed last.
#include "core/localconfigcenter.h"
#include "core/secretstore.h"
#include "infra/env/applicationcontext.h"
#include "manager/ClientManager.h"
#include "manager/FileOperations.h"
#include "manager/HostManager.h"
#include "manager/NativeMessaging.h"
#include "manager/SkillHostManager.h"
#include <QDirIterator>
#include <QGuiApplication>
#include <QLocalServer>
#include <QLocalSocket>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QUuid>
#include <QtTest>

using namespace quickdesk;

namespace core {
bool isProtectedSecret(const QString&) { return false; }
QString protectSecret(const QString& plain) { return plain; }
QString revealSecret(const QString& stored) { return stored; }
}

// Both ends of the two pipes between the app and its connection program.
struct Pipes {
    QLocalServer servers[2];
    QLocalSocket toApp, toProgram;
    std::unique_ptr<NativeMessaging> app, program;

    Pipes() {
        QLocalSocket* ends[2];
        QLocalSocket* sockets[2] = {&toApp, &toProgram};
        for (int i = 0; i < 2; ++i) {
            const QString name = "file-manager-test-" + QUuid::createUuid().toString(QUuid::Id128);
            if (!servers[i].listen(name)) qFatal("no pipe");
            sockets[i]->connectToServer(name);
            if (!sockets[i]->waitForConnected(3000) || (!servers[i].hasPendingConnections() &&
                !servers[i].waitForNewConnection(3000))) qFatal("no connection");
            ends[i] = servers[i].nextPendingConnection();
        }
        app = std::make_unique<NativeMessaging>(&toApp, &toProgram);
        program = std::make_unique<NativeMessaging>(ends[1], ends[0]);
    }
};

struct Computers {
    // Not in the system's folder: that can have more entries than a listing shows.
    QTemporaryDir temp{QDir::currentPath() + "/file-manager-XXXXXX"};
    Pipes clientPipes, hostPipes;
    ClientManager client;
    HostManager hostManager;
    SkillHostManager skillHost;
    QHash<QString, QString> ids;
    QString connection, here, there;
    int nextId = 0, transfers = 0;
    bool oldApp = false;
    QVariantMap local, remote;
    int lists = 0;

    Computers() {
        // The listings show the long name of a folder, not "RUNNER~1".
        const QString root = QFileInfo(temp.path()).canonicalFilePath();
        here = root + "/here";
        there = root + "/there";
        QDir().mkpath(here);
        QDir().mkpath(there);
        client.setMessaging(clientPipes.app.get());
        hostManager.setMessaging(hostPipes.app.get());
        skillHost.setHostManager(&hostManager);
        QObject::connect(clientPipes.program.get(), &NativeMessaging::messageReceived, &client,
                         [this](const QJsonObject& message) { fromClient(message); });
        QObject::connect(hostPipes.program.get(), &NativeMessaging::messageReceived, &client,
                         [this](const QJsonObject& message) {
            if (message["type"].toString() == "skillBridgeSend")
                toClient({{"type", "skillBridgeResponse"}, {"data", message["data"]}});
        });
        QObject::connect(&client, &ClientManager::localFileBrowserDirectory, &client,
                         [this](const QString&, int, const QVariantMap& view) { local = view; ++lists; });
        QObject::connect(&client, &ClientManager::remoteFileBrowserDirectory, &client,
                         [this](const QString&, int, const QVariantMap& view) { remote = view; ++lists; });
    }
    void toClient(QJsonObject message) {
        message["connectionId"] = connection;
        clientPipes.program->sendMessage(message);
    }
    QString give(const QString& path) {
        const QString id = QString::number(++nextId);
        ids.insert(id, path);
        return id;
    }
    void fromClient(const QJsonObject& message) {
        const QString type = message["type"].toString();
        if (type == "connectToHost") {
            connection = message["connectionId"].toString();
            toClient({{"type", "connectionStateChanged"}, {"state", "connected"}});
            toClient({{"type", "hostCapabilities"}, {"supportsFileTransfer", true}, {"supportsFileBrowser", true}});
        } else if (type == "skillBridgeSend") {
            const auto request = QJsonDocument::fromJson(message["data"].toString().toUtf8()).object();
            if (oldApp) {
                toClient({{"type", "skillBridgeResponse"}, {"data", QString::fromUtf8(QJsonDocument(QJsonObject{
                    {"id", request["id"]}, {"type", "toolError"}, {"error", "off"}}).toJson())}});
            } else {
                hostPipes.program->sendMessage({{"type", "skillMessage"}, {"data", message["data"]}});
            }
        } else if (type == "listFileBrowserDirectory") {
            const QString asked = message["directoryId"].toString();
            const QString path = ids.value(asked);
            QJsonObject reply{{"type", "fileBrowserDirectory"}, {"requestId", message["requestId"]}, {"ok", false}};
            if (asked.isEmpty() || !path.isEmpty()) list(path, reply);
            toClient(reply);
        } else if (type == "startFileUpload" || type == "startFileDownload") {
            const bool upload = type == "startFileUpload";
            const QString id = QString("t%1").arg(++transfers);
            const QString known = ids.value(message[upload ? "destinationId" : "sourceId"].toString());
            toClient({{"type", "selectedFileStartResult"}, {"jobId", message["jobId"]}, {"upload", upload},
                      {"transferId", known.isEmpty() ? QString() : id}});
            if (known.isEmpty()) return;
            const QString from = upload ? message["filePath"].toString() : known;
            const QString to = (upload ? known : message["saveDir"].toString()) + '/' + QFileInfo(from).fileName();
            const bool ok = QFile::copy(from, to);
            toClient({{"type", QString(upload ? "fileTransfer" : "fileDownload") + (ok ? "Complete" : "Error")},
                      {"transferId", id}, {"errorMessage", "no"}});
        }
    }
    void list(const QString& path, QJsonObject& reply) {
        ids.clear();
        QJsonArray entries;
        const auto add = [&](const QFileInfo& entry, const QString& name) {
            entries.append(QJsonObject{{"id", give(entry.absoluteFilePath())}, {"name", name},
                                       {"directory", entry.isDir()}});
        };
        reply["ok"] = true;
        reply["directoryId"] = QString();
        reply["parentId"] = QString();
        if (path.isEmpty()) {
            for (const auto& drive : QDir::drives())
                add(drive, QDir::toNativeSeparators(drive.absoluteFilePath()));
        } else {
            reply["directoryId"] = give(path);
            if (!QDir(path).isRoot()) reply["parentId"] = give(QFileInfo(path).absolutePath());
            for (const auto& entry : QDir(path).entryInfoList(QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot))
                add(entry, entry.fileName());
        }
        reply["entries"] = entries;
        reply["truncated"] = false;
    }
    static QString find(const QVariantMap& view, const QString& name) {
        for (const auto& value : view.value("entries").toList())
            if (value.toMap().value("name").toString() == name) return value.toMap().value("id").toString();
        return {};
    }
};

class FileManagerTest : public QObject {
    Q_OBJECT
    std::unique_ptr<Computers> pcs;
    int request = 0;

    QVariantMap& view(bool remote) { return remote ? pcs->remote : pcs->local; }
    void list(bool remote, const QString& id) {
        const int before = pcs->lists;
        if (remote) pcs->client.listRemoteFileBrowserDirectory(pcs->connection, ++request, id);
        else pcs->client.listLocalFileBrowserDirectory(pcs->connection, ++request, id);
        QTRY_COMPARE(pcs->lists, before + 1);
        QVERIFY(view(remote).value("ok").toBool());
    }
    // From the drives to the folder by name, as the window does it.
    void open(bool remote, const QString& path) {
        list(remote, {});
        QString at;
        while (at.compare(path, Qt::CaseInsensitive) != 0) {
            QString next;
            for (const auto& value : view(remote).value("entries").toList()) {
                const auto row = value.toMap();
                const QString full = joinPath(at, row.value("name").toString());
                if (!row.value("directory").toBool() ||
                    !(path + '/').startsWith(full.endsWith('/') ? full : full + '/', Qt::CaseInsensitive)) continue;
                next = row.value("id").toString();
                at = full;
                break;
            }
            QVERIFY2(!next.isEmpty(), qPrintable(path + " after " + at));
            list(remote, next);
            if (QTest::currentTestFailed()) return;
        }
    }
    void openBoth() {
        open(false, pcs->here);
        if (!QTest::currentTestFailed()) open(true, pcs->there);
    }
    QString entry(bool remote, const QString& name) { return Computers::find(view(remote), name); }
    QString directory(bool remote) { return view(remote).value("directory").toString(); }
    void connectPcs(bool canChange) {
        QSignalSpy support(&pcs->client, &ClientManager::fileBrowserRemoteSupport);
        pcs->client.connectToHost("200000002", "code", "token", "wss://example.invalid", "windows");
        QTRY_VERIFY(!pcs->connection.isEmpty() && !pcs->client.fileBrowserTarget("200000002").isEmpty());
        list(true, {});
        QTRY_COMPARE(support.size(), 1);
        QCOMPARE(support.first().at(1).toBool(), canChange);
        QCOMPARE(pcs->client.fileBrowserCanChangeRemote(pcs->connection), canChange);
    }
    QString change(const std::function<void()>& what) {
        QSignalSpy done(&pcs->client, &ClientManager::fileBrowserChangeFinished);
        what();
        if (done.isEmpty() && !done.wait(5000)) return "nothing happened";
        return done.size() == 1 ? done.first().at(2).toString() : QString("more than one answer");
    }
    static void write(const QString& path, const QByteArray& data) {
        QDir().mkpath(QFileInfo(path).absolutePath());
        QFile f(path);
        QVERIFY(f.open(QIODevice::WriteOnly) && f.write(data) == data.size());
    }
    static QMap<QString, QByteArray> tree(const QString& root) {
        QMap<QString, QByteArray> result;
        QDirIterator it(root, QDir::AllEntries | QDir::NoDotAndDotDot, QDirIterator::Subdirectories);
        while (it.hasNext()) {
            it.next();
            QFile f(it.filePath());
            result.insert(QDir(root).relativeFilePath(it.filePath()),
                          it.fileInfo().isDir() ? QByteArray("<folder>") : f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray("?"));
        }
        return result;
    }
    static void sample(const QString& root) {
        write(root + "/setup.exe", QByteArray(300000, 'x'));
        write(root + "/a/deep/two.txt", "2");
        write(root + "/b/one.txt", "1");
        QDir().mkpath(root + "/nothing");
    }

private slots:
    void initTestCase() {
        QStandardPaths::setTestModeEnabled(true);
        auto& context = infra::ApplicationContext::instance();
        QVERIFY(context.init());
        QVERIFY(QDir().mkpath(context.dbPath()));
        QVERIFY(core::LocalConfigCenter::instance().init());
    }
    void init() { pcs = std::make_unique<Computers>(); }
    void cleanup() { pcs.reset(); }

    void newFolderAndRename_data() {
        QTest::addColumn<bool>("remote");
        QTest::newRow("here") << false;
        QTest::newRow("there") << true;
    }
    void newFolderAndRename() {
        QFETCH(bool, remote);
        const QString root = remote ? pcs->there : pcs->here;
        write(root + "/old.txt", "text");
        write(root + "/Driver/setup.exe", "setup");
        connectPcs(true);
        auto& client = pcs->client;
        const auto create = [&](const QString& name) {
            return change([&] { client.createFileBrowserFolder(pcs->connection, remote, directory(remote), name); });
        };
        const auto rename = [&](const QString& from, const QString& to) {
            return change([&] { client.renameFileBrowserEntry(pcs->connection, remote, entry(remote, from), to); });
        };
        if (!remote) list(false, {});
        QVERIFY(!create("x").isEmpty());  // not in the list of drives
        open(remote, root);
        QCOMPARE(create("Menu"), QString());
        QVERIFY(QFileInfo(root + "/Menu").isDir());
        QVERIFY(create("Menu").contains("already"));
        QVERIFY(create("a/b").contains("can't be used"));
        QCOMPARE(rename("old.txt", "new.txt"), QString());
        QVERIFY(QFile::exists(root + "/new.txt") && !QFile::exists(root + "/old.txt"));
        QCOMPARE(rename("Driver", "Printer"), QString());
        QVERIFY(QFile::exists(root + "/Printer/setup.exe"));
        QVERIFY(rename("Driver", "Again").contains("no longer there"));
        list(remote, directory(remote));
        QVERIFY(rename("new.txt", "Menu").contains("already"));
        QCOMPARE(tree(root).size(), 4);
        // The folder above is known too.
        list(remote, view(remote).value("parentDirectory").toString());
        QCOMPARE(create("Beside"), QString());
        QVERIFY(QFileInfo(QFileInfo(root).path() + "/Beside").isDir());
    }

    void wholeFolders_data() {
        QTest::addColumn<bool>("upload");
        QTest::newRow("send") << true;
        QTest::newRow("receive") << false;
    }
    void wholeFolders() {
        QFETCH(bool, upload);
        const QString from = upload ? pcs->here : pcs->there, to = upload ? pcs->there : pcs->here;
        sample(from + "/Driver");
        write(from + "/loose.txt", "loose");
        write(to + "/Driver/keep.txt", "keep");
        connectPcs(true);
        openBoth();
        if (QTest::currentTestFailed()) return;
        auto& client = pcs->client;
        const auto ids = client.startFileBrowserBatch(pcs->connection, upload,
            {entry(!upload, "Driver"), entry(!upload, "loose.txt")}, directory(upload));
        QCOMPARE(ids.size(), 1);
        QVERIFY(client.fileBrowserBusy(pcs->connection) && !client.fileBrowserCanStart(pcs->connection));
        QVERIFY(client.startFileBrowserBatch(pcs->connection, upload, {entry(!upload, "loose.txt")},
                                             directory(upload)).isEmpty());
        QTRY_VERIFY_WITH_TIMEOUT(!client.fileBrowserBusy(pcs->connection), 20000);
        const auto rows = client.fileTransferTasks();
        QCOMPARE(rows.size(), 1);
        const auto row = rows.first().toMap();
        QCOMPARE(row.value("taskId").toString(), ids.first());
        QCOMPARE(row.value("errorMessage").toString(), QString());
        QCOMPARE(row.value("status").toString(), QString("complete"));
        QCOMPARE(tree(to + "/Driver (1)"), tree(from + "/Driver"));
        QCOMPARE(tree(to + "/Driver").size(), 1);
        QVERIFY(QFile::exists(to + "/loose.txt"));
        // The window shows the same folder again and goes on working.
        QVERIFY(client.fileBrowserCanStart(pcs->connection));
        list(true, client.fileBrowserRemoteDirectory(pcs->connection));
        QVERIFY(!entry(true, "Driver").isEmpty());
        QCOMPARE(change([&] { client.createFileBrowserFolder(pcs->connection, true, directory(true), "After"); }), QString());
        QVERIFY(QFileInfo(pcs->there + "/After").isDir());
        client.clearCompletedFileTasks();
        QVERIFY(client.fileTransferTasks().isEmpty());
    }

    void filesAloneStillWork() {
        write(pcs->here + "/one.txt", "1");
        connectPcs(true);
        openBoth();
        if (QTest::currentTestFailed()) return;
        QCOMPARE(pcs->client.startFileBrowserBatch(pcs->connection, true, {entry(false, "one.txt")},
                                                   directory(true)).size(), 1);
        QTRY_VERIFY(!pcs->client.fileBrowserBusy(pcs->connection));
        QCOMPARE(tree(pcs->there).value("one.txt"), QByteArray("1"));
    }

    void neverADriveOrTheFolderAbove() {
        connectPcs(true);
        list(false, {});
        const QString drive = pcs->local.value("entries").toList().first().toMap().value("id").toString();
        open(true, pcs->there);
        QVERIFY(pcs->client.startFileBrowserBatch(pcs->connection, true, {drive}, directory(true)).isEmpty());
        open(false, pcs->here);
        QVERIFY(pcs->client.startFileBrowserBatch(pcs->connection, true,
            {pcs->local.value("parentDirectory")}, directory(true)).isEmpty());
        QVERIFY(pcs->client.startFileBrowserBatch(pcs->connection, false,
            {pcs->remote.value("parentDirectory")}, directory(false)).isEmpty());
        QVERIFY(pcs->client.startFileBrowserBatch(pcs->connection, false,
            {directory(true)}, directory(false)).isEmpty());
    }

    void fileTransferSwitchedOffOverThere() {
        pcs->skillHost.setAllowed(true);
        pcs->skillHost.setFilesAllowed(false);
        connectPcs(false);
    }
    void worksWithAiToolsOff() {
        pcs->skillHost.setAllowed(false);
        connectPcs(true);
        open(true, pcs->there);
        QCOMPARE(change([&] { pcs->client.createFileBrowserFolder(pcs->connection, true, directory(true), "x"); }), QString());
    }

    void oldAppOverThere() {
        pcs->oldApp = true;
        write(pcs->there + "/old.txt", "text");
        sample(pcs->there + "/Driver");
        sample(pcs->here + "/Driver");
        connectPcs(false);
        openBoth();
        if (QTest::currentTestFailed()) return;
        auto& client = pcs->client;
        QVERIFY(!change([&] { client.renameFileBrowserEntry(pcs->connection, true, entry(true, "old.txt"), "new.txt"); }).isEmpty());
        QVERIFY(QFile::exists(pcs->there + "/old.txt"));
        QVERIFY(client.startFileBrowserBatch(pcs->connection, true, {entry(false, "Driver")}, directory(true)).isEmpty());
        // Folders can still be fetched from it.
        QCOMPARE(client.startFileBrowserBatch(pcs->connection, false, {entry(true, "Driver")}, directory(false)).size(), 1);
        QTRY_VERIFY_WITH_TIMEOUT(!client.fileBrowserBusy(pcs->connection), 20000);
        QCOMPARE(tree(pcs->here + "/Driver (1)"), tree(pcs->there + "/Driver"));
    }

    void theConnectionEndsInTheMiddle() {
        sample(pcs->there + "/Driver");
        connectPcs(true);
        openBoth();
        if (QTest::currentTestFailed()) return;
        QCOMPARE(pcs->client.startFileBrowserBatch(pcs->connection, false, {entry(true, "Driver")}, directory(false)).size(), 1);
        pcs->toClient({{"type", "connectionStateChanged"}, {"state", "disconnected"}});
        QTRY_VERIFY(!pcs->client.fileBrowserBusy(pcs->connection));
        QCOMPARE(pcs->client.fileTransferTasks().size(), 1);
        QCOMPARE(pcs->client.fileTransferTasks().first().toMap().value("status").toString(), QString("disconnected"));
    }
};

int main(int argc, char** argv)
{
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QGuiApplication app(argc, argv);
    QCoreApplication::setApplicationName("file_manager_test");
    FileManagerTest test;
    return QTest::qExec(&test, argc, argv);
}
#include "file_manager_test.moc"
