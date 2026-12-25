#include "storetext.h"

#include <QRegularExpression>
#include <algorithm>

namespace {

QString oneLicence(QString id)
{
    if (id.startsWith(QLatin1String("LicenseRef-"), Qt::CaseInsensitive)) {
        const QString name = id.mid(11).section(QLatin1Char('='), 0, 0).toLower();
        if (name.startsWith(QLatin1String("proprietary")))
            return QStringLiteral("Proprietary");
        if (name == QLatin1String("free") || name == QLatin1String("public-domain") || name.contains(QLatin1String("public-domain")))
            return name == QLatin1String("free") ? QStringLiteral("Free software") : QStringLiteral("Public domain");
        return QStringLiteral("Its own licence");
    }
    if (id == QLatin1String("CC0-1.0"))
        return QStringLiteral("Public domain (CC0)");
    QString tail;
    if (id.endsWith(QLatin1Char('+'))) {
        id.chop(1);
        tail = QStringLiteral(" or later");
    } else if (id.endsWith(QLatin1String("-or-later"))) {
        id.chop(9);
        tail = QStringLiteral(" or later");
    } else if (id.endsWith(QLatin1String("-only"))) {
        id.chop(5);
    }
    // the dash before the version: "Apache-2.0", "GPL-3.0"
    static const QRegularExpression version(QStringLiteral("-(?=[0-9])"));
    return id.replace(version, QStringLiteral(" ")) + tail;
}

struct Folder {
    QString path;
    bool write = false;
};

bool folderOf(const QString &permission, Folder *f)
{
    static const QString change = QStringLiteral("Read and change "), read = QStringLiteral("Read ");
    if (permission.startsWith(change))
        *f = {permission.mid(change.size()), true};
    else if (permission.startsWith(read))
        *f = {permission.mid(read.size()), false};
    else
        return false;
    return true;
}

bool holds(const Folder &had, const Folder &wants)
{
    if (wants.write && !had.write)
        return false;
    if (had.path == wants.path || had.path == QLatin1String("all files on this computer"))
        return true;
    return had.path == QLatin1String("all your files")
        && (wants.path.startsWith(QLatin1String("your ")) || wants.path.startsWith(QLatin1String("the folder ~/")));
}

} // namespace

QString readableLicence(const QString &spdx)
{
    static const QRegularExpression join(QStringLiteral("\\s+(AND|OR)\\s+"), QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression with(QStringLiteral("\\s+WITH\\s+\\S+"), QRegularExpression::CaseInsensitiveOption);
    QString s = spdx.simplified();
    s.remove(QLatin1Char('('));
    s.remove(QLatin1Char(')'));
    s.remove(with);   // an exception to it: too fine a point here
    QStringList names;
    for (const QString &id : s.split(join, Qt::SkipEmptyParts))
        if (const QString name = oneLicence(id.trimmed()); !name.isEmpty() && !names.contains(name))
            names << name;
    if (names.size() > 2)
        return QStringLiteral("Several licences");
    const bool either = names.size() == 2 && s.contains(QRegularExpression(QStringLiteral("\\sOR\\s"), QRegularExpression::CaseInsensitiveOption));
    return names.join(either ? QStringLiteral(" or ") : QStringLiteral(" and "));
}

QStringList newPermissions(const QStringList &before, const QStringList &after)
{
    static const QString allDevices = QStringLiteral("Use all devices, such as cameras and game controllers");
    static const QStringList someDevices{QStringLiteral("Use the graphics card"), QStringLiteral("Use game controllers and other input devices"),
                                         QStringLiteral("Run virtual machines"), QStringLiteral("Use USB devices")};
    QStringList out;
    for (const QString &p : after) {
        if (before.contains(p) || (someDevices.contains(p) && before.contains(allDevices)))
            continue;
        Folder wants;
        if (folderOf(p, &wants) && std::any_of(before.cbegin(), before.cend(), [&](const QString &b) {
                Folder had;
                return folderOf(b, &had) && holds(had, wants);
            }))
            continue;
        out << p;
    }
    return out;
}
