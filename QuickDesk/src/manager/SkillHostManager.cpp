// Copyright 2026 QuickDesk Authors
// SkillHostManager implementation

#include "SkillHostManager.h"
#include "FileOperations.h"
#include "HostManager.h"
#include "common/BusinessFeatures.h"
#include "infra/log/log.h"

#include <QJsonDocument>
#include <QProcess>
#include <QRegularExpression>
#include <QStringList>
#include <QTimer>
#include <QtConcurrentRun>

namespace quickdesk {

SkillHostManager::SkillHostManager(QObject* parent)
    : QObject(parent)
{}

SkillHostManager::~SkillHostManager()
{
    if (m_skillHostProcess) {
        if (m_skillHostProcess->state() != QProcess::NotRunning) {
            m_skillHostProcess->kill();
            m_skillHostProcess->waitForFinished(1000);
        }
        delete m_skillHostProcess;
        m_skillHostProcess = nullptr;
    }
}

void SkillHostManager::setHostManager(HostManager* hostManager)
{
    m_hostManager = hostManager;

    // Wire: client → skill-host
    connect(m_hostManager, &HostManager::skillMessage,
            this, &SkillHostManager::onMessageFromClient);

    // When a new client connects, push cached skill-host capabilities
    connect(m_hostManager, &HostManager::clientConnected,
            this, [this](const QString& /*connectionId*/, const QJsonObject& /*info*/) {
        if (m_cachedTools.isEmpty() || !m_allowed) return;

        QJsonObject msg;
        msg["type"] = QStringLiteral("capabilitiesReady");
        msg["tools"] = m_cachedTools;
        sendToClient(msg);

        LOG_INFO("SkillHostManager: pushed cached capabilities ({} tools) to new client",
                 m_cachedTools.size());
    });
}

void SkillHostManager::startSkillHost(const QString& skillHostPath, const QStringList& skillsDirs)
{
    if (m_skillHostProcess && m_skillHostProcess->state() != QProcess::NotRunning) {
        LOG_WARN("SkillHostManager: skill-host already running");
        return;
    }

    delete m_skillHostProcess;
    m_skillHostProcess = new QProcess(this);
    m_skillHostProcess->setProgram(skillHostPath);

    QStringList args;
    for (const auto& dir : skillsDirs) {
        if (!dir.isEmpty()) {
            args << "--skills-dir" << dir;
        }
    }
    m_skillHostProcess->setArguments(args);

    connect(m_skillHostProcess, &QProcess::readyReadStandardOutput,
            this, &SkillHostManager::onSkillHostStdout);
    // The skill host writes skill load failures (and everything else tracing
    // produces) to stderr. Without this the app only ever saw "0 tool(s)" and
    // had no way to say why, so keep those lines in the app log.
    connect(m_skillHostProcess, &QProcess::readyReadStandardError, this, [this]() {
        if (!m_skillHostProcess) {
            return;
        }
        QString text = QString::fromUtf8(m_skillHostProcess->readAllStandardError());
        // tracing_subscriber colours its output; the log file should not carry
        // the escape sequences.
        static const QRegularExpression ansi(QStringLiteral("\u001b\\[[0-9;]*m"));
        text.remove(ansi);
        const QStringList lines = text.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
        for (const QString& line : lines) {
            LOG_WARN("SkillHost: {}", line.trimmed().toStdString());
        }
    });
    connect(m_skillHostProcess,
            QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &SkillHostManager::onSkillHostFinished);
    connect(m_skillHostProcess, &QProcess::started, this, [this]() {
        LOG_INFO("SkillHostManager: skill-host started (pid={})", m_skillHostProcess->processId());
    });
    connect(m_skillHostProcess, &QProcess::errorOccurred, this, [skillHostPath](QProcess::ProcessError err) {
        if (err == QProcess::FailedToStart) {
            LOG_ERROR("SkillHostManager: failed to start skill-host at {}", skillHostPath.toStdString());
        }
    });

    m_skillHostProcess->start();
}

void SkillHostManager::stopSkillHost()
{
    if (!m_skillHostProcess) return;

    if (m_skillHostProcess->state() == QProcess::NotRunning) {
        delete m_skillHostProcess;
        m_skillHostProcess = nullptr;
        m_readBuffer.clear();
        m_cachedTools = QJsonArray();
        return;
    }

    QProcess* proc = m_skillHostProcess;
    m_skillHostProcess = nullptr;
    m_readBuffer.clear();
    m_cachedTools = QJsonArray();

    proc->terminate();
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            proc, &QObject::deleteLater);

    QTimer::singleShot(3000, proc, [proc]() {
        if (proc->state() == QProcess::NotRunning) return;
        LOG_WARN("SkillHostManager: skill-host did not terminate, killing...");
        proc->kill();
    });
}

bool SkillHostManager::isRunning() const
{
    return m_skillHostProcess && m_skillHostProcess->state() == QProcess::Running;
}

void SkillHostManager::setAllowed(bool allowed)
{
    if (m_allowed == allowed) return;
    m_allowed = allowed;
    LOG_INFO("SkillHostManager: AI tools {} for this business", allowed ? "allowed" : "turned off");

    QJsonObject msg;
    msg["type"] = QStringLiteral("capabilitiesChanged");
    msg["tools"] = allowed ? m_cachedTools : QJsonArray();
    sendToClient(msg);
}

// ---- Private slots ----

void SkillHostManager::onSkillHostStdout()
{
    if (!m_skillHostProcess) return;

    m_readBuffer += m_skillHostProcess->readAllStandardOutput();

    // Process complete JSON lines (delimited by '\n')
    while (true) {
        int newlinePos = m_readBuffer.indexOf('\n');
        if (newlinePos < 0) break;

        QByteArray line = m_readBuffer.left(newlinePos).trimmed();
        m_readBuffer.remove(0, newlinePos + 1);

        if (line.isEmpty()) continue;

        QJsonParseError err;
        QJsonDocument doc = QJsonDocument::fromJson(line, &err);
        if (err.error != QJsonParseError::NoError || !doc.isObject()) {
            LOG_WARN("SkillHostManager: invalid JSON from skill-host: {}",
                     line.toStdString());
            continue;
        }

        handleSkillHostMessage(doc.object());
    }
}

void SkillHostManager::onSkillHostFinished(int exitCode, QProcess::ExitStatus exitStatus)
{
    Q_UNUSED(exitStatus);
    LOG_INFO("SkillHostManager: skill-host exited with code {}", exitCode);
}

void SkillHostManager::onMessageFromClient(const QString& jsonData)
{
    QJsonParseError err;
    QJsonDocument doc = QJsonDocument::fromJson(jsonData.toUtf8(), &err);
    if (err.error != QJsonParseError::NoError || !doc.isObject()) {
        LOG_WARN("SkillHostManager: invalid JSON from client: {}",
                 jsonData.toStdString());
        return;
    }

    const QJsonObject message = doc.object();
    if (message["type"].toString() == QLatin1String("fileManager")) {
        // A drive can be slow: not on the UI thread.
        QtConcurrent::run(answerFileManagerRequest, message, m_filesAllowed)
            .then(this, [this, operation = message["operation"].toString()](const QJsonObject& reply) {
            LOG_INFO("File Manager: {} from the other computer, {}", operation.left(32).toStdString(),
                     reply["ok"].toBool() ? "done" : reply["error"].toString().toStdString());
            sendToClient(reply);
        });
        return;
    }
    if (!m_allowed) {
        QJsonObject reply;
        reply["id"] = message["id"];
        if (message["type"].toString() == QLatin1String("listTools")) {
            reply["type"] = QStringLiteral("toolResult");
            reply["tools"] = QJsonArray();
        } else {
            reply["type"] = QStringLiteral("toolError");
            reply["error"] = refusalText(QStringLiteral("FEATURE_OFF"));
        }
        sendToClient(reply);
        return;
    }
    sendToSkillHost(message);
}

// ---- Private helpers ----

void SkillHostManager::sendToClient(const QJsonObject& message)
{
    if (!m_hostManager) return;
    m_hostManager->sendSkillBridgeSend(
        QString::fromUtf8(QJsonDocument(message).toJson(QJsonDocument::Compact)));
}

void SkillHostManager::sendToSkillHost(const QJsonObject& message)
{
    if (!m_skillHostProcess || m_skillHostProcess->state() != QProcess::Running) {
        LOG_WARN("SkillHostManager: skill-host not running, dropping message");
        return;
    }

    QByteArray line = QJsonDocument(message).toJson(QJsonDocument::Compact);
    line += '\n';
    m_skillHostProcess->write(line);
}

void SkillHostManager::handleSkillHostMessage(const QJsonObject& message)
{
    QString type = message["type"].toString();

    if (type == "capabilitiesReady" || type == "capabilitiesChanged") {
        QJsonArray tools = message["tools"].toArray();
        m_cachedTools = tools;
        LOG_INFO("SkillHostManager: capabilities {}, {} tool(s)",
                 type.toStdString(), tools.size());
        emit capabilitiesChanged(tools);
        // Fall through to forward to connected clients
    }

    if (!m_allowed) return;

    // Forward all messages (toolResult, capabilitiesReady, error, etc.) to the client.
    if (!m_hostManager) return;

    emit skillHostResponseReady(message);
    sendToClient(message);
}

} // namespace quickdesk
