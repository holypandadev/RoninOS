#pragma once
#include <QDBusArgument>
#include <QDBusMetaType>
#include <QList>
#include <QMetaType>
#include <QString>

// One package the RoninOS batch upgrades; D-Bus signature (sssx).
struct UpgradeInfo {
    QString name, from, to;
    qint64 size = 0;
};
Q_DECLARE_METATYPE(UpgradeInfo)

inline QDBusArgument &operator<<(QDBusArgument &arg, const UpgradeInfo &u)
{
    arg.beginStructure();
    arg << u.name << u.from << u.to << u.size;
    arg.endStructure();
    return arg;
}
inline const QDBusArgument &operator>>(const QDBusArgument &arg, UpgradeInfo &u)
{
    arg.beginStructure();
    arg >> u.name >> u.from >> u.to >> u.size;
    arg.endStructure();
    return arg;
}

inline void registerUpgradeInfo()
{
    qRegisterMetaType<UpgradeInfo>();
    qDBusRegisterMetaType<UpgradeInfo>();
    qDBusRegisterMetaType<QList<UpgradeInfo>>();
}
