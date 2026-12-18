#include "dbbase.h"

#include <QDir>
#include <QSqlDatabase>
#include <QSqlError>
#include <QSqlQuery>

#include "infra/log/log.h"

namespace infra {

bool DBBase::init(const QString& path, const QString& name)
{
    QDir dbDir(path);
    if (!dbDir.mkpath(path)) {
        return false;
    }

    QSqlDatabase db = QSqlDatabase::addDatabase("QSQLITE", name);
    db.setDatabaseName(path + QDir::separator() + name);
    if (!db.open()) {
        LOG_ERROR("{} open failed:{}", name.toStdString(), db.lastError().text().toStdString());
        return false;
    }
    // Overwrite replaced and deleted values: these databases hold access codes.
    QSqlQuery("PRAGMA secure_delete = ON", db);

    return initTables();
}

void DBBase::compact(const QString& name)
{
    QSqlQuery query(QSqlDatabase::database(name));
    if (!query.exec("VACUUM")) {
        LOG_WARN("{} compact failed:{}", name.toStdString(), query.lastError().text().toStdString());
    }
}

}
