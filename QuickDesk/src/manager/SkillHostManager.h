// Copyright 2026 QuickDesk Authors
// SkillHostManager — manages the quickdesk-skill-host subprocess on the host machine.
//
// Communication path:
//   Qt SkillHostManager ←→ quickdesk-skill-host (stdin/stdout JSON Lines)
//   Qt SkillHostManager ←→ HostManager ←→ Chromium ←→ WebRTC ←→ Client

#ifndef QUICKDESK_MANAGER_SKILLHOSTMANAGER_H
#define QUICKDESK_MANAGER_SKILLHOSTMANAGER_H

#include <QByteArray>
#include <QJsonArray>
#include <QJsonObject>
#include <QObject>
#include <QPointer>
#include <QProcess>
#include <QString>

namespace quickdesk {

class HostManager;

/**
 * @brief Manages the quickdesk-skill-host subprocess and bridges messages between
 *        the skill host and the remote client (via HostManager → Chromium → WebRTC).
 *
 * Protocol (skill-host ↔ SkillHostManager, JSON Lines on stdin/stdout):
 *   Client → Host → SkillHostManager → skill-host stdin:
 *     {"id":"req-1","type":"toolCall","tool":"run_shell","args":{"cmd":"..."}}
 *   skill-host stdout → SkillHostManager → Host → Client:
 *     {"id":"req-1","type":"toolResult","result":"..."}
 *   skill-host stdout → SkillHostManager (capability report):
 *     {"type":"capabilitiesChanged","tools":[...]}
 */
class SkillHostManager : public QObject {
    Q_OBJECT

public:
    explicit SkillHostManager(QObject* parent = nullptr);
    ~SkillHostManager() override;

    // Wire up to the HostManager (must be called before startSkillHost).
    void setHostManager(HostManager* hostManager);

    // Start the skill-host subprocess.  skillHostPath is the path to the
    // quickdesk-skill-host binary; skillsDirs are the directories containing
    // skill SKILL.md files.
    void startSkillHost(const QString& skillHostPath, const QStringList& skillsDirs);

    // Stop the skill-host subprocess gracefully.
    void stopSkillHost();

    bool isRunning() const;

    // The "AI tools" switch of this device's business. Off: the client gets an
    // empty tool list and every call is refused; the user's own setting and the
    // skill host itself are left alone.
    void setAllowed(bool allowed);

    // The "File transfer" switch, for new folder and rename in the File
    // Manager. They use the same channel, but not the skill host.
    void setFilesAllowed(bool allowed) { m_filesAllowed = allowed; }

signals:
    // Emitted when the skill host reports its available tools (on start or hot-reload).
    void capabilitiesChanged(const QJsonArray& tools);

    // Emitted when the skill host sends a response back to the client.
    // SkillHostManager automatically forwards it via HostManager::sendSkillBridgeSend.
    void skillHostResponseReady(const QJsonObject& response);

private slots:
    // Called when the skill-host process writes to stdout.
    void onSkillHostStdout();

    // Called when the skill-host process exits.
    void onSkillHostFinished(int exitCode, QProcess::ExitStatus exitStatus);

    // Called when HostManager receives a skillMessage from the remote client.
    void onMessageFromClient(const QString& jsonData);

private:
    void sendToClient(const QJsonObject& message);

    // Send a JSON object to the skill host's stdin as a single JSON Line.
    void sendToSkillHost(const QJsonObject& message);

    // Handle a complete JSON object received from the skill host.
    void handleSkillHostMessage(const QJsonObject& message);

    QPointer<HostManager> m_hostManager;
    QPointer<QProcess>    m_skillHostProcess;
    QByteArray            m_readBuffer;  // accumulates partial lines from stdout
    bool                  m_allowed = true;
    bool                  m_filesAllowed = true;
    QJsonArray            m_cachedTools; // tools from the last capabilitiesReady
};

} // namespace quickdesk

#endif // QUICKDESK_MANAGER_SKILLHOSTMANAGER_H
