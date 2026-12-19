#include "core/secretstore.h"

#include <QByteArray>

#ifdef Q_OS_WIN
#include <qt_windows.h>
#include <dpapi.h>
#endif

namespace core {

static const QString kPrefix = QStringLiteral("dpapi1:");

bool isProtectedSecret(const QString& stored)
{
    return stored.startsWith(kPrefix);
}

#ifdef Q_OS_WIN

QString protectSecret(const QString& plain)
{
    if (plain.isEmpty()) {
        return QString();
    }
    QByteArray bytes = plain.toUtf8();
    DATA_BLOB in { static_cast<DWORD>(bytes.size()), reinterpret_cast<BYTE*>(bytes.data()) };
    DATA_BLOB out {};
    if (!CryptProtectData(&in, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out)) {
        return QString();
    }
    const QByteArray sealed(reinterpret_cast<const char*>(out.pbData), static_cast<int>(out.cbData));
    LocalFree(out.pbData);
    return kPrefix + QString::fromLatin1(sealed.toBase64());
}

QString revealSecret(const QString& stored)
{
    if (!isProtectedSecret(stored)) {
        return stored;
    }
    QByteArray bytes = QByteArray::fromBase64(stored.mid(kPrefix.size()).toLatin1());
    DATA_BLOB in { static_cast<DWORD>(bytes.size()), reinterpret_cast<BYTE*>(bytes.data()) };
    DATA_BLOB out {};
    if (!CryptUnprotectData(&in, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out)) {
        return QString();
    }
    const QString plain = QString::fromUtf8(reinterpret_cast<const char*>(out.pbData), static_cast<int>(out.cbData));
    SecureZeroMemory(out.pbData, out.cbData);
    LocalFree(out.pbData);
    return plain;
}

#else

QString protectSecret(const QString& plain)
{
    return plain;
}

QString revealSecret(const QString& stored)
{
    return isProtectedSecret(stored) ? QString() : stored;
}

#endif

}
