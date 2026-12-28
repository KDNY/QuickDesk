#include "localconfigcenter.h"

#include "core/db/appconfigdatabase.h"
#include "core/secretstore.h"
#include "infra/log/log.h"

namespace core {

#define LCC_FUNCTION_IMP_FLOAT(getName, setName)                                                 \
    float LocalConfigCenter::getName(const float& defaultValue)                                  \
    {                                                                                            \
        QString value = m_configDatabase->get(#getName);                                         \
        if (value.isEmpty()) {                                                                   \
            return defaultValue;                                                                 \
        }                                                                                        \
        return value.toFloat();                                                                  \
    }                                                                                            \
                                                                                                 \
    void LocalConfigCenter::set##setName(const float& value)                                     \
    {                                                                                            \
        if (!m_configDatabase->get(#getName).isEmpty() && qFuzzyCompare(getName(0.0f), value)) { \
            return;                                                                              \
        }                                                                                        \
                                                                                                 \
        m_configDatabase->set(#getName, QString::number(value));                                 \
        Q_EMIT signal##setName##Changed(value);                                                  \
    }

#define LCC_FUNCTION_IMP_INT(getName, setName)                                   \
    int LocalConfigCenter::getName(const int& defaultValue)                      \
    {                                                                            \
        QString value = m_configDatabase->get(#getName);                         \
        if (value.isEmpty()) {                                                   \
            return defaultValue;                                                 \
        }                                                                        \
        return value.toInt();                                                    \
    }                                                                            \
                                                                                 \
    void LocalConfigCenter::set##setName(const int& value)                       \
    {                                                                            \
        if (!m_configDatabase->get(#getName).isEmpty() && getName(0) == value) { \
            return;                                                              \
        }                                                                        \
                                                                                 \
        m_configDatabase->set(#getName, QString::number(value));                 \
        Q_EMIT signal##setName##Changed(value);                                  \
    }

#define LCC_FUNCTION_IMP_BOOL(getName, setName)                                      \
    bool LocalConfigCenter::getName(const bool& defaultValue)                        \
    {                                                                                \
        QString value = m_configDatabase->get(#getName);                             \
        if (value.isEmpty()) {                                                       \
            return defaultValue;                                                     \
        }                                                                            \
        return value.toInt();                                                        \
    }                                                                                \
                                                                                     \
    void LocalConfigCenter::set##setName(const bool& value)                          \
    {                                                                                \
        if (!m_configDatabase->get(#getName).isEmpty() && getName(false) == value) { \
            return;                                                                  \
        }                                                                            \
                                                                                     \
        m_configDatabase->set(#getName, QString::number(value));                     \
        Q_EMIT signal##setName##Changed(value);                                      \
    }

#define LCC_FUNCTION_IMP_STRING(getName, setName)                                 \
    QString LocalConfigCenter::getName(const QString& defaultValue)               \
    {                                                                             \
        QString value = m_configDatabase->get(#getName);                          \
        if (value.isEmpty()) {                                                    \
            return defaultValue;                                                  \
        }                                                                         \
        return value;                                                             \
    }                                                                             \
                                                                                  \
    void LocalConfigCenter::set##setName(const QString& value)                    \
    {                                                                             \
        if (!m_configDatabase->get(#getName).isEmpty() && getName("") == value) { \
            return;                                                               \
        }                                                                         \
                                                                                  \
        m_configDatabase->set(#getName, value);                                   \
        Q_EMIT signal##setName##Changed(value);                                   \
    }

// Older versions keep these values in plain text under the getter's name. The
// protected value has its own name, so going back to an older version finds
// nothing saved instead of using the encrypted text as the value.
#define LCC_PROTECTED_KEY(getName) #getName "Protected"

#define LCC_FUNCTION_IMP_SECRET(getName, setName)                                           \
    QString LocalConfigCenter::getName(const QString& defaultValue)                         \
    {                                                                                       \
        QString value = revealSecret(m_configDatabase->get(LCC_PROTECTED_KEY(getName)));    \
        if (value.isEmpty()) {                                                              \
            return defaultValue;                                                            \
        }                                                                                   \
        return value;                                                                       \
    }                                                                                       \
                                                                                            \
    void LocalConfigCenter::set##setName(const QString& value)                              \
    {                                                                                       \
        if (getName("") == value) {                                                         \
            return;                                                                         \
        }                                                                                   \
                                                                                            \
        m_configDatabase->set(LCC_PROTECTED_KEY(getName), protectSecret(value));            \
        Q_EMIT signal##setName##Changed(value);                                             \
    }

LocalConfigCenter::LocalConfigCenter(QObject* parent)
    : QObject(parent)
{
    m_configDatabase = new AppConfigDataBase();
}

LocalConfigCenter::~LocalConfigCenter()
{
    delete m_configDatabase;
    m_configDatabase = nullptr;
}

bool LocalConfigCenter::init()
{
    if (!m_configDatabase->init()) {
        return false;
    }
    static const struct { const char* plainKey; const char* protectedKey; } kSecrets[] = {
        { "savedAccessCode", LCC_PROTECTED_KEY(savedAccessCode) },
        { "apiKey", LCC_PROTECTED_KEY(apiKey) },
        { "userToken", LCC_PROTECTED_KEY(userToken) },
        { "refreshToken", LCC_PROTECTED_KEY(refreshToken) },
    };
    bool upgraded = false;
    for (const auto& secret : kSecrets) {
        const QString plain = m_configDatabase->get(secret.plainKey);
        if (plain.isEmpty()) {
            continue;
        }
        // Newer than any protected value: this version always clears it.
        const QString sealed = protectSecret(plain);
        if (sealed.isEmpty() || !m_configDatabase->set(secret.protectedKey, sealed)) {
            LOG_ERROR("Could not protect the saved {}", secret.plainKey);
        }
        m_configDatabase->set(secret.plainKey, "");
        upgraded = true;
    }
    if (upgraded) {
        m_configDatabase->compact();
    }
    return true;
}

LCC_FUNCTION_IMP_BOOL(groupWindowVerticalScreen, GroupWindowVerticalScreen);
LCC_FUNCTION_IMP_BOOL(remoteTabBarPinned, RemoteTabBarPinned);
LCC_FUNCTION_IMP_BOOL(remoteDesktopMiniMapVisible, RemoteDesktopMiniMapVisible);

LCC_FUNCTION_IMP_INT(accessCodeRefreshInterval, AccessCodeRefreshInterval);
LCC_FUNCTION_IMP_INT(darkTheme, DarkTheme);

LCC_FUNCTION_IMP_SECRET(savedAccessCode, SavedAccessCode);
LCC_FUNCTION_IMP_SECRET(apiKey, ApiKey);
LCC_FUNCTION_IMP_SECRET(userToken, UserToken);
LCC_FUNCTION_IMP_SECRET(refreshToken, RefreshToken);

LCC_FUNCTION_IMP_STRING(language, Language);
LCC_FUNCTION_IMP_STRING(preferredVideoCodec, PreferredVideoCodec);
LCC_FUNCTION_IMP_STRING(accessCodeNextRefreshTime, AccessCodeNextRefreshTime);
LCC_FUNCTION_IMP_STRING(signalingServerUrl, SignalingServerUrl);
LCC_FUNCTION_IMP_STRING(restaurantName, RestaurantName);
LCC_FUNCTION_IMP_STRING(stationName, StationName);
LCC_FUNCTION_IMP_STRING(businessFeatures, BusinessFeatures);
LCC_FUNCTION_IMP_STRING(turnServersJson, TurnServersJson);

LCC_FUNCTION_IMP_BOOL(autoStartDefaultSet, AutoStartDefaultSet);
LCC_FUNCTION_IMP_BOOL(trayMessageShown, TrayMessageShown);

LCC_FUNCTION_IMP_BOOL(skillHostEnabled, SkillHostEnabled);
LCC_FUNCTION_IMP_STRING(mcpTransportMode, McpTransportMode);
LCC_FUNCTION_IMP_STRING(extraSkillsDirs, ExtraSkillsDirs);
LCC_FUNCTION_IMP_STRING(trustConfirmMode, TrustConfirmMode);

LCC_FUNCTION_IMP_BOOL(autoPrivacyScreenOnConnect, AutoPrivacyScreenOnConnect);

LCC_FUNCTION_IMP_STRING(accessTokenExpiresAt, AccessTokenExpiresAt);
LCC_FUNCTION_IMP_STRING(refreshTokenExpiresAt, RefreshTokenExpiresAt);
LCC_FUNCTION_IMP_STRING(userId, UserId);
LCC_FUNCTION_IMP_STRING(username, Username);
LCC_FUNCTION_IMP_STRING(lastDeviceId, LastDeviceId);
LCC_FUNCTION_IMP_STRING(listedDeviceId, ListedDeviceId);

}
