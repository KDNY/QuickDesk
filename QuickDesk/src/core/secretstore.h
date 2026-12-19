#pragma once

#include <QString>

namespace core {

// Keeps access codes, sign-in tokens and the API key unreadable in the app's
// local databases. On Windows the value is encrypted with DPAPI for the
// signed-in Windows user, so a copied database opens nowhere else. Other
// platforms have no store yet and keep the value as given.

// Returns "" for "" and when Windows refuses to encrypt.
QString protectSecret(const QString& plain);

// Returns "" when the value cannot be opened here (another user or PC).
// A value without the protected prefix is returned unchanged.
QString revealSecret(const QString& stored);

bool isProtectedSecret(const QString& stored);

}
