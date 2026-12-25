#pragma once
#include <QString>
#include <QStringList>

// Words for what the store's data says in codes.

// "GPL-3.0-or-later" → "GPL 3.0 or later", "LicenseRef-proprietary=https://..." → "Proprietary".
QString readableLicence(const QString &spdx);

// Of the permissions an update asks for (plainPermissions), the ones the installed version hasn't got
// in any form: a folder inside one it could already read and change is nothing new.
QStringList newPermissions(const QStringList &before, const QStringList &after);
