// Copyright 2026 QuickDesk Authors
// What a business allows on its devices, and why the server refused its key
// (SignalingServer/docs/user-api-docs.md §2 and §3.4).

#ifndef QUICKDESK_COMMON_BUSINESSFEATURES_H
#define QUICKDESK_COMMON_BUSINESSFEATURES_H

#include <QCoreApplication>
#include <QJsonObject>
#include <QString>

namespace quickdesk {

// The switches only take features away. One the server doesn't name is on:
// older servers have none.
inline bool featureOn(const QJsonObject& features, const QString& name)
{
    return features.value(name).toBool(true);
}

// The key itself was refused, for every device that uses it.
inline bool isKeyRefusal(const QString& code)
{
    return code == QLatin1String("KEY_INVALID") || code == QLatin1String("KEY_OFF")
        || code == QLatin1String("BUSINESS_OFF");
}

// The code of an RFC 7807 body; the reason when a key was refused.
inline QString problemCode(const QJsonObject& problem)
{
    const QString code = problem.value("code").toString();
    const QString reason = problem.value("reason").toString();
    return code == QLatin1String("FORBIDDEN") && isKeyRefusal(reason) ? reason : code;
}

// The text for a refusal, or "" when the code is another kind of error.
inline QString refusalText(const QString& code)
{
    const auto tr = [](const char* text) {
        return QCoreApplication::translate("BusinessRefusal", text);
    };
    if (code == QLatin1String("KEY_INVALID"))
        return tr(QT_TRANSLATE_NOOP("BusinessRefusal", "The server doesn't know this API key. Check it in Settings."));
    if (code == QLatin1String("KEY_OFF"))
        return tr(QT_TRANSLATE_NOOP("BusinessRefusal", "This API key was turned off. Ask DialPOS for a new one."));
    if (code == QLatin1String("BUSINESS_OFF"))
        return tr(QT_TRANSLATE_NOOP("BusinessRefusal", "Support is turned off for this business. Contact DialPOS."));
    if (code == QLatin1String("DEVICE_LIMIT_REACHED"))
        return tr(QT_TRANSLATE_NOOP("BusinessRefusal", "This business has reached its device limit. Contact DialPOS."));
    if (code == QLatin1String("DEVICE_OTHER_BUSINESS"))
        return tr(QT_TRANSLATE_NOOP("BusinessRefusal", "This device belongs to another business. Ask DialPOS to move it."));
    if (code == QLatin1String("FEATURE_OFF"))
        return tr(QT_TRANSLATE_NOOP("BusinessRefusal", "This feature is turned off for this business"));
    return {};
}

} // namespace quickdesk

#endif // QUICKDESK_COMMON_BUSINESSFEATURES_H
