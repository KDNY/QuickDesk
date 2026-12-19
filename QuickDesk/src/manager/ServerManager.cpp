// Copyright 2026 QuickDesk Authors

#include "ServerManager.h"
#include "infra/log/log.h"
#include "../core/localconfigcenter.h"
#include <QCoreApplication>

namespace quickdesk {

namespace {

// The public QuickDesk servers: the default of earlier versions.
constexpr const char* kPublicServerUrls[] = {
    "ws://qdsignaling.quickcoder.cc:8060",
    "wss://qdsignaling.quickcoder.cc",
};
constexpr char kDefaultServerUrl[] = "wss://desk.dialpos.com";

} // namespace

ServerManager::ServerManager(QObject* parent)
    : QObject(parent)
{
    loadSettings();
}

QString ServerManager::serverUrl() const
{
    return m_serverUrl;
}

void ServerManager::setServerUrl(const QString& url)
{
    if (m_serverUrl != url) {
        m_serverUrl = url;
        saveSettings();
        emit serverUrlChanged();
        LOG_INFO("Server URL changed to: {}", url.toStdString());
    }
}

QString ServerManager::status() const
{
    return m_status;
}

void ServerManager::loadSettings()
{
    m_serverUrl = core::LocalConfigCenter::instance().signalingServerUrl();
    for (const char* publicServer : kPublicServerUrls) {
        if (m_serverUrl != QLatin1String(publicServer)) continue;
        m_serverUrl = QLatin1String(kDefaultServerUrl);
        saveSettings();
        LOG_INFO("Migrated signaling server URL to: {}", m_serverUrl.toStdString());
        break;
    }
    LOG_INFO("Loaded signaling server URL: {}", m_serverUrl.toStdString());
}

void ServerManager::saveSettings()
{
    core::LocalConfigCenter::instance().setSignalingServerUrl(m_serverUrl);
    LOG_INFO("Saved signaling server URL: {}", m_serverUrl.toStdString());
}

void ServerManager::updateStatus(const QString& status)
{
    if (m_status != status) {
        m_status = status;
        emit statusChanged();
    }
}

} // namespace quickdesk
