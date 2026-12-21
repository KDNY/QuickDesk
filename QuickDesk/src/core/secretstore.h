#pragma once

#include <QString>

namespace core {

// Keeps access codes, sign-in tokens and the API key unreadable in the app's
// local databases. On Windows the value is encrypted with DPAPI for the
// signed-in Windows user, on a Mac with a key kept in the user's Keychain, so a
// copied database opens nowhere else. Other platforms keep the value as given.

// Returns "" for "" and when the system refuses to encrypt.
QString protectSecret(const QString& plain);

// Returns "" when the value cannot be opened here (another user or computer).
// A value without the protected prefix is returned unchanged.
QString revealSecret(const QString& stored);

bool isProtectedSecret(const QString& stored);

}
