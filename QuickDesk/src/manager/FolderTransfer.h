// Copyright 2026 QuickDesk Authors
#ifndef QUICKDESK_MANAGER_FOLDERTRANSFER_H
#define QUICKDESK_MANAGER_FOLDERTRANSFER_H

#include "FileOperations.h"
#include "FileTransferQueue.h"

#include <QObject>
#include <QVariantMap>
#include <functional>

namespace quickdesk {

// Copies whole folders between this computer and the remote one. It walks the
// tree one folder at a time and gives the files to FileTransferQueue.
//
// The host only knows the IDs of the folder it listed last. So the walk goes
// down and up one step at a time and looks for every folder by name again. It
// ends where it began, also after Cancel.
class FolderTransfer final : public QObject {
    Q_OBJECT
public:
    struct Entry {
        QString id;
        QString name;
        bool directory = false;
    };
    struct Listing {
        bool ok = false;
        bool lost = false;  // no answer: nobody knows which folder is listed
        bool truncated = false;
        QString directory;
        QString parent;
        QList<Entry> entries;
    };
    struct Remote {
        std::function<void(const QString& directory, std::function<void(const Listing&)>)> list;
        // Creates a numbered folder when the name is taken.
        std::function<void(const QString& parent, const QString& name,
                           std::function<void(const FileOperation&)>)> createFolder;
    };

    FolderTransfer(FileTransferQueue* queue, Remote remote, const QString& connectionId,
                   const QString& deviceId, bool upload, QObject* parent = nullptr);

    // at: the remote folder on the screen. files and folders are in it
    // (download) or in localFolder (upload).
    void start(const Listing& at, const QString& remotePath, const QString& localFolder,
               const QStringList& folders, const QList<FileTransferQueue::SelectedFile>& files);
    void cancel();
    void connectionClosed();
    void tasksChanged();

    QString id() const { return m_id; }
    QString connectionId() const { return m_connectionId; }
    bool finished() const { return m_finished; }
    bool owns(const QString& taskId) const { return m_owned.contains(taskId); }
    // One row in the list of transfers, for all files together.
    QVariantMap row() const;

signals:
    void changed();

private:
    struct Folder {
        QString source;
        QString target;
    };
    struct Level {
        QString localPath;
        QString remotePath;
        QList<FileTransferQueue::SelectedFile> files;
        QList<Folder> folders;
        int next = 0;
    };
    void createRemoteFolders(int index);
    void sendFiles();
    void nextFolder();
    void openFolder(const Folder& folder);
    void list(const QString& directory, std::function<void(const Listing&)> done);
    void note(const QString& name, const QString& error = QString());
    void finish(const QString& status, const QString& error = QString());

    FileTransferQueue* m_queue;
    Remote m_remote;
    QString m_id, m_connectionId, m_deviceId, m_title, m_status, m_error, m_firstProblem;
    bool m_upload;
    bool m_cancelled = false;
    bool m_finished = false;
    bool m_partial = false;
    int m_done = 0;
    int m_failed = 0;
    double m_progress = 0;
    Listing m_at;
    QList<Level> m_levels;
    QStringList m_running;
    QSet<QString> m_owned;
};

} // namespace quickdesk
#endif
