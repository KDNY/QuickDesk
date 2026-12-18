// Copyright 2026 QuickDesk Authors
// Upgrades databases written by an older version and checks that no access
// code is left readable in them.
#include "core/localconfigcenter.h"
#include "core/secretstore.h"
#include "core/userdatacenter.h"
#include "infra/env/applicationcontext.h"
#include "manager/RemoteDeviceManager.h"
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
#ifdef Q_OS_WIN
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
        VERIFY(settings.language() == "en_US");
        VERIFY(core::UserDataCenter::instance().init());
        quickdesk::RemoteDeviceManager devices;
        VERIFY(devices.init());
        VERIFY(devices.getDevicePassword("100000001") == "246802");
        VERIFY(devices.getDevicePassword("100000002").isEmpty());
        VERIFY(devices.deviceList().size() == 2);
    }
#ifdef Q_OS_WIN
    VERIFY(!contents(settingsFile).contains("135790"));
    VERIFY(!contents(settingsFile).contains("975310"));
    VERIFY(!contents(devicesFile).contains(oldXor("246802")));
#endif

    auto& settings = core::LocalConfigCenter::instance();
    settings.setSavedAccessCode("864209");
    VERIFY(settings.savedAccessCode() == "864209");
    quickdesk::RemoteDeviceManager devices;
    VERIFY(devices.init());
    VERIFY(devices.updateDevicePassword("100000001", "753197"));
    VERIFY(devices.getDevicePassword("100000001") == "753197");
    VERIFY(devices.saveDevice("100000003", "864213"));
    VERIFY(devices.getDevicePassword("100000003") == "864213");
#ifdef Q_OS_WIN
    VERIFY(!contents(settingsFile).contains("864209"));
    for (const char* code : {"753197", "864213"}) {
        VERIFY(!contents(devicesFile).contains(code));
        VERIFY(!contents(devicesFile).contains(oldXor(code)));
    }
#endif
    settings.setSavedAccessCode("");
    VERIFY(settings.savedAccessCode("none") == "none");
    return 0;
}
