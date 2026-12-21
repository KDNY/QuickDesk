#include "core/secretstore.h"

#include <QByteArray>

#ifdef Q_OS_WIN
#include <qt_windows.h>
#include <dpapi.h>
#elif defined(Q_OS_MACOS)
#include <CommonCrypto/CommonCrypto.h>
#include <CommonCrypto/CommonRandom.h>
#include <Security/Security.h>
#include <cstring>
#endif

namespace core {

#ifdef Q_OS_MACOS
static const QString kPrefix = QStringLiteral("keychain1:");
#else
static const QString kPrefix = QStringLiteral("dpapi1:");
#endif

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

#elif defined(Q_OS_MACOS)

namespace {

constexpr int kIvSize = kCCBlockSizeAES128;
constexpr int kMacSize = CC_SHA256_DIGEST_LENGTH;
constexpr int kKeySize = kCCKeySizeAES256 + kMacSize;  // one key encrypts, the other detects changes

CFMutableDictionaryRef keychainItem()
{
    CFMutableDictionaryRef item = CFDictionaryCreateMutable(
        nullptr, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(item, kSecClass, kSecClassGenericPassword);
    CFDictionarySetValue(item, kSecAttrService, CFSTR("DialPOS Support"));
    CFDictionarySetValue(item, kSecAttrAccount, CFSTR("saved-codes"));
    return item;
}

QByteArray readKey()
{
    CFMutableDictionaryRef query = keychainItem();
    CFDictionarySetValue(query, kSecReturnData, kCFBooleanTrue);
    CFTypeRef found = nullptr;
    QByteArray key;
    if (SecItemCopyMatching(query, &found) == errSecSuccess && found) {
        const auto data = static_cast<CFDataRef>(found);
        key = QByteArray(reinterpret_cast<const char*>(CFDataGetBytePtr(data)), CFDataGetLength(data));
        CFRelease(found);
    }
    CFRelease(query);
    return key.size() == kKeySize ? key : QByteArray();
}

// Empty when the Keychain is locked or the user refused.
QByteArray loadKey(bool create)
{
    static QByteArray key;
    if (key.isEmpty()) {
        key = readKey();
    }
    if (key.isEmpty() && create) {
        QByteArray fresh(kKeySize, Qt::Uninitialized);
        if (CCRandomGenerateBytes(fresh.data(), fresh.size()) != kCCSuccess) {
            return QByteArray();
        }
        CFMutableDictionaryRef item = keychainItem();
        CFDataRef data = CFDataCreate(nullptr, reinterpret_cast<const UInt8*>(fresh.constData()), fresh.size());
        CFDictionarySetValue(item, kSecValueData, data);
        // Never replaces a key that is there but could not be read.
        if (SecItemAdd(item, nullptr) == errSecSuccess) {
            key = fresh;
        }
        CFRelease(data);
        CFRelease(item);
    }
    return key;
}

QByteArray macOf(const QByteArray& key, const QByteArray& bytes)
{
    QByteArray mac(kMacSize, Qt::Uninitialized);
    CCHmac(kCCHmacAlgSHA256, key.constData() + kCCKeySizeAES256, kMacSize, bytes.constData(), bytes.size(), mac.data());
    return mac;
}

// AES-256-CBC. Empty on failure.
QByteArray aes(CCOperation operation, const QByteArray& key, const QByteArray& iv, const QByteArray& in)
{
    QByteArray out(in.size() + kCCBlockSizeAES128, Qt::Uninitialized);
    size_t written = 0;
    if (CCCrypt(operation, kCCAlgorithmAES, kCCOptionPKCS7Padding, key.constData(), kCCKeySizeAES256, iv.constData(),
                in.constData(), in.size(), out.data(), out.size(), &written) != kCCSuccess) {
        return QByteArray();
    }
    out.truncate(static_cast<qsizetype>(written));
    return out;
}

}

QString protectSecret(const QString& plain)
{
    if (plain.isEmpty()) {
        return QString();
    }
    const QByteArray key = loadKey(true);
    QByteArray iv(kIvSize, Qt::Uninitialized);
    if (key.isEmpty() || CCRandomGenerateBytes(iv.data(), iv.size()) != kCCSuccess) {
        return QString();
    }
    const QByteArray sealed = aes(kCCEncrypt, key, iv, plain.toUtf8());
    if (sealed.isEmpty()) {
        return QString();
    }
    const QByteArray body = iv + sealed;
    return kPrefix + QString::fromLatin1((macOf(key, body) + body).toBase64());
}

QString revealSecret(const QString& stored)
{
    if (!isProtectedSecret(stored)) {
        return stored;
    }
    const QByteArray bytes = QByteArray::fromBase64(stored.mid(kPrefix.size()).toLatin1());
    const QByteArray key = loadKey(false);
    if (key.isEmpty() || bytes.size() <= kMacSize + kIvSize) {
        return QString();
    }
    const QByteArray body = bytes.mid(kMacSize);
    const QByteArray mac = macOf(key, body);
    if (timingsafe_bcmp(mac.constData(), bytes.constData(), kMacSize) != 0) {
        return QString();
    }
    return QString::fromUtf8(aes(kCCDecrypt, key, body.left(kIvSize), body.mid(kIvSize)));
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
