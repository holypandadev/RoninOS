#pragma once
#include <QHash>
#include <QString>

// package -> version for every package dpkg reports as "install ok installed".
QHash<QString, QString> installedDebs(const QString &statusFile);
