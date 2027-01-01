// Copyright 2026 QuickDesk Authors
#include "FolderTransfer.h"

#include <QDirIterator>
#include <QPointer>
#include <QTimer>
#include <QUuid>

namespace quickdesk {
namespace {
constexpr int kBatch = 256;  // the most FileTransferQueue takes at once
}

FolderTransfer::FolderTransfer(FileTransferQueue* queue, Remote remote, const QString& connectionId,
                               const QString& deviceId, bool upload, QObject* parent)
    : QObject(parent)
    , m_queue(queue)
    , m_remote(std::move(remote))
    , m_id(QUuid::createUuid().toString(QUuid::WithoutBraces))
    , m_connectionId(connectionId)
    , m_deviceId(deviceId)
    , m_status(upload ? "uploading" : "downloading")
    , m_upload(upload)
{}

void FolderTransfer::start(const Listing& at, const QString& remotePath, const QString& localFolder,
                           const QStringList& folders,
                           const QList<FileTransferQueue::SelectedFile>& files)
{
    m_at = at;
    const auto others = folders.size() + files.size() - 1;
    m_title = others > 0 ? tr("%1 and %2 more").arg(folders.value(0)).arg(others) : folders.value(0);
    Level level{localFolder, remotePath, files, {}, 0};
    for (const auto& name : folders) level.folders.append({name, {}});
    m_levels.append(level);
    emit changed();
    if (m_upload) createRemoteFolders(0);
    else sendFiles();
}

// Upload: the folders first, because the host gives the IDs in a new listing.
void FolderTransfer::createRemoteFolders(int index)
{
    auto& level = m_levels.last();
    if (m_cancelled) {
        nextFolder();
        return;
    }
    if (index >= level.folders.size()) {
        level.folders.removeIf([](const Folder& folder) { return folder.target.isEmpty(); });
        if (level.folders.isEmpty()) {
            sendFiles();
            return;
        }
        list(m_at.directory, [this](const Listing& listing) {
            if (!listing.ok) {
                finish("error", tr("The folder on the other computer can't be opened any more."));
                return;
            }
            m_at = listing;
            sendFiles();
        });
        return;
    }
    const QString name = level.folders.at(index).source;
    m_remote.createFolder(level.remotePath, name,
                          [self = QPointer(this), index, name](const FileOperation& result) {
        if (!self || self->m_finished) return;
        if (result.ok) self->m_levels.last().folders[index].target = result.name;
        else self->note(name, tr("The folder could not be created."));
        self->createRemoteFolders(index + 1);
    });
}

void FolderTransfer::sendFiles()
{
    auto& files = m_levels.last().files;
    QList<FileTransferQueue::SelectedFile> batch;
    while (!m_cancelled && !files.isEmpty() && batch.size() < kBatch) {
        auto file = files.takeFirst();
        if (m_upload) {
            file.remoteEntry = m_at.directory;
            if (!QFileInfo(file.localFile).isReadable()) {
                note(file.filename);
                continue;
            }
        }
        batch.append(file);
    }
    if (batch.isEmpty()) {
        nextFolder();
        return;
    }
    const QStringList ids = m_queue->enqueueSelectedBatch(m_connectionId, m_upload, batch,
                                                          m_levels.last().localPath);
    if (ids.isEmpty()) {
        finish("error", tr("The files could not be sent. Check both folders."));
        return;
    }
    m_running = ids;
    for (const auto& id : ids) m_owned.insert(id);
    tasksChanged();
}

void FolderTransfer::tasksChanged()
{
    if (m_finished || m_running.isEmpty()) return;
    int done = 0;
    bool waiting = false, unconfirmed = false, disconnected = false;
    QList<QPair<QString, QString>> problems;
    for (const auto& value : m_queue->tasks()) {
        const auto task = value.toMap();
        if (!m_running.contains(task.value("taskId").toString())) continue;
        const QString status = task.value("status").toString();
        if (status == "complete") ++done;
        else if (status == "uncertain") unconfirmed = true;
        else if (status == "disconnected") disconnected = true;
        else if (status == "error" || status == "cancelled")
            problems.append({task.value("filename").toString(), task.value("errorMessage").toString()});
        else {
            waiting = true;
            if (status != "queued") m_progress = task.value("progress").toDouble();
        }
    }
    if (waiting) {
        emit changed();
        return;
    }
    m_queue->forget(m_running);
    m_running.clear();
    m_done += done;
    m_progress = 0;
    if (disconnected) {
        connectionClosed();
        return;
    }
    if (unconfirmed) {
        finish("error", tr("A file was not confirmed. Reconnect before sending again."));
        return;
    }
    if (!m_cancelled)
        for (const auto& problem : problems) note(problem.first, problem.second);
    emit changed();
    // The queue is still in the middle of this change.
    QTimer::singleShot(0, this, [this] { if (!m_finished) sendFiles(); });
}

void FolderTransfer::nextFolder()
{
    auto& level = m_levels.last();
    if (!m_cancelled && level.next < level.folders.size()) {
        const Folder folder = level.folders.at(level.next++);
        openFolder(folder);
        return;
    }
    if (m_levels.size() > 1) {
        m_levels.removeLast();
        list(m_at.parent, [this](const Listing& listing) {
            if (!listing.ok) {
                finish("error", tr("The folder on the other computer can't be opened any more."));
                return;
            }
            m_at = listing;
            nextFolder();
        });
        return;
    }
    if (m_cancelled) finish("cancelled");
    else if (m_failed)
        finish("error", tr("%1 could not be copied. First: %2").arg(m_failed).arg(m_firstProblem));
    else if (m_partial)
        finish("error", tr("Not everything was copied: a folder has more than 1,024 items."));
    else finish("complete");
}

void FolderTransfer::openFolder(const Folder& folder)
{
    const QString remoteName = m_upload ? folder.target : folder.source;
    QString id;
    for (const auto& entry : m_at.entries)
        if (entry.directory && entry.name == remoteName) id = entry.id;
    if (id.isEmpty()) {
        note(folder.source, m_at.truncated
            ? tr("The folder on the other computer has more than 1,024 items.")
            : tr("The folder is no longer there."));
        nextFolder();
        return;
    }

    const auto& above = m_levels.last();
    Level level;
    level.remotePath = joinPath(above.remotePath, remoteName);
    if (m_upload) {
        level.localPath = joinPath(above.localPath, folder.source);
        QDirIterator it(level.localPath, QDir::Dirs | QDir::Files | QDir::Hidden |
                                         QDir::NoDotAndDotDot | QDir::NoSymLinks);
        while (it.hasNext()) {
            it.next();
            const QFileInfo file = it.fileInfo();
            if (file.isSymLink() || file.isJunction()) continue;
            if (file.isDir()) level.folders.append({file.fileName(), {}});
            else if (file.isFile()) level.files.append({file.fileName(), file.absoluteFilePath(), {}});
        }
    } else {
        // A name of the other computer becomes a folder here only after this check.
        const auto created = createFolder(above.localPath, folder.source, true);
        if (!created.ok) {
            note(folder.source, tr("The folder could not be created."));
            nextFolder();
            return;
        }
        level.localPath = joinPath(above.localPath, created.name);
    }

    list(id, [this, level, folder](const Listing& listing) mutable {
        if (!listing.ok) {
            note(folder.source, tr("The folder could not be opened."));
            nextFolder();
            return;
        }
        m_at = listing;
        if (!m_upload) {
            m_partial = m_partial || listing.truncated;
            for (const auto& entry : listing.entries) {
                if (entry.directory) level.folders.append({entry.name, {}});
                else level.files.append({entry.name, {}, entry.id});
            }
        }
        m_levels.append(level);
        if (m_upload) createRemoteFolders(0);
        else sendFiles();
    });
}

void FolderTransfer::list(const QString& directory, std::function<void(const Listing&)> done)
{
    m_remote.list(directory, [self = QPointer(this), done = std::move(done)](const Listing& listing) {
        if (!self || self->m_finished) return;
        if (listing.lost)
            self->finish("error", tr("The other computer didn't answer."));
        else
            done(listing);
    });
}

void FolderTransfer::note(const QString& name, const QString& error)
{
    if (!m_failed++)
        m_firstProblem = error.isEmpty() ? name : QStringLiteral("%1 (%2)").arg(name, error);
}

void FolderTransfer::cancel()
{
    if (m_finished || m_cancelled) return;
    m_cancelled = true;
    m_status = "cancelling";
    emit changed();
    // The last one first: the file that is being sent must not make room for the next.
    const auto running = m_running;
    for (auto it = running.crbegin(); it != running.crend(); ++it) m_queue->cancel(*it);
}

void FolderTransfer::connectionClosed()
{
    if (!m_finished) finish("disconnected", tr("Connection closed. Not everything was copied."));
}

void FolderTransfer::finish(const QString& status, const QString& error)
{
    m_finished = true;
    m_status = status;
    m_error = error;
    m_progress = status == "complete" ? 1 : 0;
    m_levels.clear();
    emit changed();
}

QVariantMap FolderTransfer::row() const
{
    return {{"taskId", m_id}, {"transferId", QString()}, {"deviceId", m_deviceId},
            {"filename", tr("%1 (%2 files copied)").arg(m_title).arg(m_done)},
            {"direction", m_upload ? "upload" : "download"}, {"progress", m_progress},
            {"status", m_status}, {"errorMessage", m_error}, {"savePath", QString()},
            {"selected", true}, {"paused", false}, {"folder", true}};
}

} // namespace quickdesk
