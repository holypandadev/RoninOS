#pragma once
#include <QDBusArgument>
#include <QDBusMetaType>
#include <QString>
#include <QVariantMap>

// polkit's Subject, (sa{sv}), as org.freedesktop.PolicyKit1.Authority.CheckAuthorization takes it.
struct PolkitSubject {
    QString kind;
    QVariantMap details;
};
Q_DECLARE_METATYPE(PolkitSubject)

inline QDBusArgument &operator<<(QDBusArgument &arg, const PolkitSubject &s)
{
    arg.beginStructure();
    arg << s.kind << s.details;
    arg.endStructure();
    return arg;
}

inline const QDBusArgument &operator>>(const QDBusArgument &arg, PolkitSubject &s)
{
    arg.beginStructure();
    arg >> s.kind >> s.details;
    arg.endStructure();
    return arg;
}

inline void registerPolkitSubject() { qDBusRegisterMetaType<PolkitSubject>(); }
