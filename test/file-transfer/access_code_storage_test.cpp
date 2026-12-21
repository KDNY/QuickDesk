// Copyright 2026 QuickDesk Authors
// Upgrades databases written by an older version and checks that no access
// code, sign-in token or API key is left readable in them.
#include "core/localconfigcenter.h"
#include "core/secretstore.h"
#include "core/userdatacenter.h"
#include "infra/env/applicationcontext.h"
#include "manager/RemoteDeviceManager.h"
#include "manager/ServerManager.h"
#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QSqlDatabase>
#include <QSqlQuery>
#include <QStandardPaths>

#define VERIFY(condition) do { \
    if (!(condition)) qFatal("%s:%d: %s", __FILE__, __LINE__, #condition); \
} while (false)

static QByteArray oldXor(QByteArray text)
{
    const QByteArray key("QuickDeskRemote2024");
    for (int i = 0; i < text.size(); ++i) text[i] = text[i] ^ key[i % key.size()];
    return text.toBase64();
}

static void writeOldDatabase(const QString& file, const QStringList& statements)
{
    {
        auto db = QSqlDatabase::addDatabase("QSQLITE", "old");
        db.setDatabaseName(file);
        VERIFY(db.open());
        for (const auto& sql : statements) {
            QSqlQuery query(db);
            VERIFY(query.exec(sql));
        }
        db.close();
    }
    QSqlDatabase::removeDatabase("old");
}

static QString storedSetting(const QString& file, const QString& name)
{
    QString value;
    {
        auto db = QSqlDatabase::addDatabase("QSQLITE", "raw");
        db.setDatabaseName(file);
        VERIFY(db.open());
        QSqlQuery query(db);
        VERIFY(query.exec("SELECT value FROM key_value_new WHERE name = '" + name + "'"));
        if (query.next()) value = query.value(0).toString();
    }
    QSqlDatabase::removeDatabase("raw");
    return value;
}

static QByteArray contents(const QString& file)
{
    QFile f(file);
    VERIFY(f.open(QIODevice::ReadOnly));
    return f.readAll();
}

static void testSecretStore()
{
    using namespace core;
    VERIFY(protectSecret("").isEmpty());
    VERIFY(revealSecret("").isEmpty());
    VERIFY(revealSecret("123456") == "123456");
    VERIFY(revealSecret(protectSecret("123456")) == "123456");
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS)
    const QString sealed = protectSecret("123456");
    VERIFY(isProtectedSecret(sealed));
    VERIFY(!sealed.contains("123456"));
    VERIFY(revealSecret(sealed.left(sealed.size() - 8)).isEmpty());
#endif
}

int main(int argc, char** argv)
{
    QCoreApplication app(argc, argv);
    QCoreApplication::setApplicationName("access_code_storage_test");
    QStandardPaths::setTestModeEnabled(true);

    testSecretStore();

    auto& context = infra::ApplicationContext::instance();
    VERIFY(context.init());
    VERIFY(QDir(context.dbPath()).removeRecursively());
    VERIFY(QDir().mkpath(context.dbPath()));
    const QString settingsFile = context.dbPath() + "/appconfig.db";
    const QString devicesFile = context.dbPath() + "/userdata.db";
    writeOldDatabase(settingsFile, {
        "CREATE TABLE key_value_new (name TEXT PRIMARY KEY UNIQUE NOT NULL, value TEXT)",
        "INSERT INTO key_value_new VALUES ('savedAccessCode', '975310')", // replaced: lingers in the file
        "REPLACE INTO key_value_new VALUES ('savedAccessCode', '135790')",
        "INSERT INTO key_value_new VALUES ('language', 'en_US')",
        "INSERT INTO key_value_new VALUES ('apiKey', 'old-api-key')",
        "INSERT INTO key_value_new VALUES ('userToken', 'old-user-token')",
        "INSERT INTO key_value_new VALUES ('refreshToken', 'old-refresh-token')",
    });
    writeOldDatabase(devicesFile, {
        "CREATE TABLE remote_devices (id INTEGER PRIMARY KEY AUTOINCREMENT, device_id TEXT NOT NULL UNIQUE, "
        "device_name TEXT, access_password TEXT, is_favorite INTEGER DEFAULT 0, connection_count INTEGER DEFAULT 0, "
        "last_connected_time INTEGER, created_time INTEGER NOT NULL)",
        "INSERT INTO remote_devices (device_id, device_name, access_password, created_time) VALUES "
        "('100000001', 'One', '" + oldXor("246802") + "', 1), ('100000002', 'No code', '', 1)",
    });

    for (int start = 0; start < 2; ++start) { // upgrade, then a normal start
        auto& settings = core::LocalConfigCenter::instance();
        VERIFY(settings.init());
        VERIFY(settings.savedAccessCode() == "135790");
        VERIFY(settings.apiKey() == "old-api-key");
        VERIFY(settings.userToken() == "old-user-token");
        VERIFY(settings.refreshToken() == "old-refresh-token");
        VERIFY(settings.language() == "en_US");
        VERIFY(core::UserDataCenter::instance().init());
        quickdesk::RemoteDeviceManager devices;
        VERIFY(devices.init());
        VERIFY(devices.getDevicePassword("100000001") == "246802");
        VERIFY(devices.getDevicePassword("100000002").isEmpty());
        VERIFY(devices.deviceList().size() == 2);
    }
    // What an older version would read after going back: nothing.
    for (const char* name : {"savedAccessCode", "apiKey", "userToken", "refreshToken"}) {
        VERIFY(storedSetting(settingsFile, name).isEmpty());
    }
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS)
    for (const char* secret : {"135790", "975310", "old-api-key", "old-user-token", "old-refresh-token"}) {
        VERIFY(!contents(settingsFile).contains(secret));
    }
    VERIFY(!contents(devicesFile).contains(oldXor("246802")));
#endif

    auto& settings = core::LocalConfigCenter::instance();
    // No server was ever saved: ours. The public QuickDesk server moves to ours, any other one stays.
    VERIFY(quickdesk::ServerManager().serverUrl() == "wss://desk.dialpos.com");
    for (const char* publicServer : {"ws://qdsignaling.quickcoder.cc:8060", "wss://qdsignaling.quickcoder.cc"}) {
        settings.setSignalingServerUrl(publicServer);
        VERIFY(quickdesk::ServerManager().serverUrl() == "wss://desk.dialpos.com");
        VERIFY(storedSetting(settingsFile, "signalingServerUrl") == "wss://desk.dialpos.com");
    }
    settings.setSignalingServerUrl("wss://support.example.com");
    VERIFY(quickdesk::ServerManager().serverUrl() == "wss://support.example.com");

    // Kept after a restart, and stored as typed.
    VERIFY(settings.restaurantName().isEmpty() && settings.stationName().isEmpty());
    settings.setRestaurantName(QString::fromUtf8("Caf\xC3\xA9 \"Test\" 'One'"));
    settings.setStationName("Till 1");
    VERIFY(settings.init());
    VERIFY(settings.restaurantName() == QString::fromUtf8("Caf\xC3\xA9 \"Test\" 'One'"));
    VERIFY(settings.stationName() == "Till 1");
    settings.setStationName("");
    VERIFY(settings.stationName().isEmpty());

    settings.setSavedAccessCode("864209");
    VERIFY(settings.savedAccessCode() == "864209");
    settings.setApiKey("new-api-key");
    VERIFY(settings.apiKey() == "new-api-key");
    settings.setUserToken("new-user-token");
    VERIFY(settings.userToken() == "new-user-token");
    settings.setRefreshToken("new-refresh-token");
    VERIFY(settings.refreshToken() == "new-refresh-token");
    quickdesk::RemoteDeviceManager devices;
    VERIFY(devices.init());
    VERIFY(devices.updateDevicePassword("100000001", "753197"));
    VERIFY(devices.getDevicePassword("100000001") == "753197");
    VERIFY(devices.saveDevice("100000003", "864213"));
    VERIFY(devices.getDevicePassword("100000003") == "864213");
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS)
    for (const char* secret : {"864209", "new-api-key", "new-user-token", "new-refresh-token"}) {
        VERIFY(!contents(settingsFile).contains(secret));
    }
    for (const char* code : {"753197", "864213"}) {
        VERIFY(!contents(devicesFile).contains(code));
        VERIFY(!contents(devicesFile).contains(oldXor(code)));
    }
#endif
    settings.setSavedAccessCode("");
    VERIFY(settings.savedAccessCode("none") == "none");
    settings.setApiKey(""); // cleared in Settings
    VERIFY(settings.apiKey().isEmpty());
    settings.setUserToken(""); // signed out
    settings.setRefreshToken("");
    VERIFY(settings.userToken().isEmpty());
    VERIFY(settings.refreshToken().isEmpty());
    for (const char* name : {"savedAccessCodeProtected", "apiKeyProtected", "userTokenProtected", "refreshTokenProtected"}) {
        VERIFY(storedSetting(settingsFile, name).isEmpty());
    }

    // Signed in with an older version in between: its values are the newer ones.
    writeOldDatabase(settingsFile, {
        "REPLACE INTO key_value_new VALUES ('refreshTokenProtected', 'dpapi1:stale')",
        "REPLACE INTO key_value_new VALUES ('refreshToken', 'newer-refresh-token')",
    });
    VERIFY(settings.init());
    VERIFY(settings.refreshToken() == "newer-refresh-token");
    VERIFY(storedSetting(settingsFile, "refreshToken").isEmpty());
    return 0;
}
