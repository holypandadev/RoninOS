#pragma once
#include <QHash>
#include <QSet>

#include "appentry.h"

class Catalog
{
public:
    bool load(const QStringList &flatpakDirs, const QStringList &roninosDirs);
    QList<AppEntry> apps() const;
    QList<AppEntry> search(const QString &text) const;
    QList<AppEntry> inCategory(const QString &storeCategory) const;
    const AppEntry *find(const QString &id) const;
    QSet<QString> debAppPackages() const;
    QString error() const { return m_error; }

private:
    QList<AppEntry> m_apps;
    QHash<QString, qsizetype> m_index;
    QString m_error;
};
