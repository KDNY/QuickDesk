// Copyright 2026 QuickDesk Authors
// The other computer is played by a real folder. Like the host it only knows
// the IDs of the folder it listed last.
#include "FolderTransfer.h"
#include <QDirIterator>
#include <QTemporaryDir>
#include <QtTest>

using namespace quickdesk;

class FolderTransferTest : public QObject {
    Q_OBJECT

    struct Host {
        QHash<QString, QString> ids;
        int nextId = 0, lists = 0, transfers = 0, limit = 1024;
        QString refuseFolder, failFile, current;
        bool silent = false;

        QString give(const QString& path) {
            const QString id = QString::number(++nextId);
            ids.insert(id, path);
            return id;
        }
        FolderTransfer::Listing list(const QString& path) {
            FolderTransfer::Listing result;
            if (!refuseFolder.isEmpty() && QFileInfo(path).fileName() == refuseFolder) return result;
            ids.clear();
            ++lists;
            current = path;
            result.ok = true;
            result.directory = give(path);
            result.parent = give(QFileInfo(path).absolutePath());
            for (const auto& entry : QDir(path).entryInfoList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden)) {
                if (result.entries.size() == limit) {
                    result.truncated = true;
                    break;
                }
                result.entries.append({give(entry.absoluteFilePath()), entry.fileName(), entry.isDir()});
            }
            return result;
        }
    };

    struct Session {
        QTemporaryDir temp;
        FileTransferQueue queue;
        Host host;
        QString here, there;
        FolderTransfer* transfer = nullptr;
        std::function<void()> afterFile;

        Session() {
            here = temp.filePath("here");
            there = temp.filePath("there");
            QDir().mkpath(here);
            QDir().mkpath(there);
            queue.beginSession("conn", "device");
            connect(&queue, &FileTransferQueue::commandRequested, &queue, [this](const QJsonObject& command) {
                QTimer::singleShot(0, &queue, [this, command] { run(command); });
            });
        }
        void run(const QJsonObject& command) {
            const QString type = command.value("type").toString();
            if (!type.startsWith("start")) return;
            const bool upload = type == "startFileUpload";
            const QString id = QString("t%1").arg(++host.transfers);
            const QString known = host.ids.value(command.value(upload ? "destinationId" : "sourceId").toString());
            QJsonObject reply{{"connectionId", "conn"}, {"jobId", command.value("jobId")}, {"upload", upload},
                              {"type", "selectedFileStartResult"}, {"transferId", known.isEmpty() ? QString() : id}};
            queue.handleMessage(reply);
            if (known.isEmpty()) return;
            const QString from = upload ? command.value("filePath").toString() : known;
            const QString to = (upload ? known : command.value("saveDir").toString()) + '/' + QFileInfo(from).fileName();
            const bool ok = QFileInfo(from).fileName() != host.failFile && QFile::copy(from, to);
            const QString prefix = upload ? "fileTransfer" : "fileDownload";
            queue.handleMessage({{"type", prefix + (ok ? "Complete" : "Error")}, {"connectionId", "conn"},
                                 {"transferId", id}, {"errorMessage", "disk full"}});
            if (afterFile) afterFile();
        }
        void start(bool upload, const QStringList& folders, const QList<FileTransferQueue::SelectedFile>& files = {}) {
            FolderTransfer::Remote remote;
            remote.list = [this](const QString& id, auto done) {
                const QString path = host.ids.value(id);
                QTimer::singleShot(0, &queue, [this, path, done] {
                    FolderTransfer::Listing lost;
                    lost.lost = true;
                    done(host.silent || path.isEmpty() ? lost : host.list(path));
                });
            };
            remote.createFolder = [this](const QString& parent, const QString& name, auto done) {
                const auto reply = answerFileManagerRequest({{"operation", "createFolder"}, {"parent", parent},
                                                             {"name", name}, {"numbered", true}}, true);
                QTimer::singleShot(0, &queue, [done, reply] {
                    done({reply["ok"].toBool(), reply["name"].toString(), reply["error"].toString()});
                });
            };
            transfer = new FolderTransfer(&queue, remote, "conn", "device", upload, &queue);
            connect(&queue, &FileTransferQueue::changed, transfer, &FolderTransfer::tasksChanged);
            auto at = host.list(there);
            auto selected = files;
            if (!upload)
                for (auto& file : selected)
                    for (const auto& entry : at.entries)
                        if (entry.name == file.filename) file.remoteEntry = entry.id;
            transfer->start(at, there, here, folders, selected);
        }
        QString status() const { return transfer->row().value("status").toString(); }
        QString message() const { return transfer->row().value("errorMessage").toString(); }
        QString title() const { return transfer->row().value("filename").toString(); }
    };

    static void write(const QString& path, const QByteArray& data) {
        QDir().mkpath(QFileInfo(path).absolutePath());
        QFile f(path);
        QVERIFY(f.open(QIODevice::WriteOnly));
        QCOMPARE(f.write(data), data.size());
    }
    static QMap<QString, QByteArray> tree(const QString& root) {
        QMap<QString, QByteArray> result;
        QDirIterator it(root, QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden, QDirIterator::Subdirectories);
        while (it.hasNext()) {
            it.next();
            QFile f(it.filePath());
            result.insert(QDir(root).relativeFilePath(it.filePath()),
                          it.fileInfo().isDir() ? QByteArray("<folder>") : f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray("?"));
        }
        return result;
    }
    static void sample(const QString& root) {
        write(root + "/setup.exe", QByteArray(5000, 'x'));
        write(root + "/empty.txt", {});
        write(root + "/a/one.txt", "1");
        write(root + "/a/deep/two.txt", "2");
        write(root + "/a/deep/驱动.txt", "3");
        write(root + "/b/one.txt", "other");
        QDir().mkpath(root + "/nothing");
    }

private slots:
    void copiesTheWholeTree_data() {
        QTest::addColumn<bool>("upload");
        QTest::newRow("upload") << true;
        QTest::newRow("download") << false;
    }
    void copiesTheWholeTree() {
        QFETCH(bool, upload);
        Session s;
        const QString from = upload ? s.here : s.there, to = upload ? s.there : s.here;
        sample(from + "/Driver");
        write(from + "/Second/x.txt", "x");
        write(from + "/loose.txt", "loose");
        write(to + "/Driver/setup.exe", "keep me");
        s.start(upload, {"Driver", "Second"}, {{"loose.txt", upload ? s.here + "/loose.txt" : QString(), {}}});
        QTRY_VERIFY(s.transfer->finished());
        QCOMPARE(s.message(), QString());
        QCOMPARE(s.status(), QString("complete"));
        QCOMPARE(tree(to + "/Driver (1)"), tree(from + "/Driver"));
        QCOMPARE(tree(to + "/Second"), tree(from + "/Second"));
        QCOMPARE(tree(to + "/Driver").value("setup.exe"), QByteArray("keep me"));
        QVERIFY(QFile::exists(to + "/loose.txt"));
        QVERIFY(s.title().contains("Driver") && s.title().contains("8"));
        // Back where it began, and nothing left in the queue.
        QCOMPARE(s.host.current, s.there);
        QTRY_COMPARE(s.queue.tasks().size(), 0);
        QVERIFY(s.queue.canQueueSelectedBatch("conn"));
    }
    void moreFilesThanOneBatch_data() { copiesTheWholeTree_data(); }
    void moreFilesThanOneBatch() {
        QFETCH(bool, upload);
        Session s;
        const QString from = upload ? s.here : s.there, to = upload ? s.there : s.here;
        for (int i = 0; i < 600; ++i) write(QString("%1/Many/%2.txt").arg(from).arg(i), QByteArray::number(i));
        s.start(upload, {"Many"});
        QTRY_VERIFY_WITH_TIMEOUT(s.transfer->finished(), 20000);
        QCOMPARE(s.status(), QString("complete"));
        QCOMPARE(tree(to), tree(from));
    }
    void goesOnAfterAProblemAndSaysSo() {
        Session s;
        sample(s.there + "/Driver");
        s.host.failFile = "two.txt";
        s.host.refuseFolder = "b";
        s.start(false, {"Driver"});
        QTRY_VERIFY(s.transfer->finished());
        QCOMPARE(s.status(), QString("error"));
        QVERIFY2(s.message().contains("2 ") && s.message().contains("two.txt"), qPrintable(s.message()));
        QVERIFY(QFile::exists(s.here + "/Driver/a/deep/驱动.txt"));
        QVERIFY(QFileInfo(s.here + "/Driver/nothing").isDir());
    }
    void saysWhenTheHostShowsOnlyAPart() {
        Session s;
        sample(s.there + "/Driver");
        s.host.limit = 4;
        s.start(false, {"Driver"});
        QTRY_VERIFY(s.transfer->finished());
        QCOMPARE(s.status(), QString("error"));
        QVERIFY(s.message().contains("1,024"));
    }
    void aNameFromTheOtherComputerIsNeverAPath() {
        Session s;
        sample(s.there + "/Driver");
        FolderTransfer::Remote remote;
        int lists = 0;
        remote.list = [&](const QString&, auto) { ++lists; };
        FolderTransfer transfer(&s.queue, remote, "conn", "device", false);
        FolderTransfer::Listing at;
        at.ok = true;
        at.directory = "1";
        at.entries = {{"2", "../evil", true}, {"3", "C:\\evil", true}, {"4", "nul", true}};
        transfer.start(at, "C:/Downloads", s.here, {"../evil", "C:\\evil", "nul"}, {});
        QVERIFY(transfer.finished() && lists == 0);
        QCOMPARE(transfer.row().value("status").toString(), QString("error"));
        QVERIFY(tree(s.here).isEmpty());
        QVERIFY(!QFileInfo::exists(s.temp.filePath("evil")));
    }
    void cancelStopsAndReturns_data() { copiesTheWholeTree_data(); }
    void cancelStopsAndReturns() {
        QFETCH(bool, upload);
        Session s;
        sample((upload ? s.here : s.there) + "/Driver");
        int files = 0;
        s.afterFile = [&] { if (++files == 3) s.transfer->cancel(); };
        s.start(upload, {"Driver"});
        QTRY_VERIFY(s.transfer->finished());
        QCOMPARE(s.status(), QString("cancelled"));
        QVERIFY(files < 6);
        QCOMPARE(s.host.current, s.there);
        QTRY_VERIFY(s.queue.canQueueSelectedBatch("conn"));
    }
    void endsWithTheConnection() {
        Session s;
        sample(s.there + "/Driver");
        s.afterFile = [&] { s.queue.endSession("conn"); };
        s.start(false, {"Driver"});
        QTRY_VERIFY(s.transfer->finished());
        QCOMPARE(s.status(), QString("disconnected"));
    }
    void noAnswerEndsIt() {
        Session s;
        sample(s.there + "/Driver");
        s.start(false, {"Driver"});
        s.host.silent = true;
        QTRY_VERIFY(s.transfer->finished());
        QCOMPARE(s.status(), QString("error"));
    }
};

QTEST_GUILESS_MAIN(FolderTransferTest)
#include "folder_transfer_test.moc"
