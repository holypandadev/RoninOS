#include "extrapackages.h"

#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSet>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

std::optional<QList<ExtraPackage>> readExtraPackages(const QString &path, bool mineOnly, QString *problem)
{
    const auto wrong = [problem](const QString &what) {
        if (problem)
            *problem = what;
        return std::nullopt;
    };
    const int fd = open(QFile::encodeName(path).constData(), O_RDONLY | O_CLOEXEC | O_NONBLOCK | (mineOnly ? O_NOFOLLOW : 0));
    if (fd < 0)
        return wrong(QStringLiteral("it isn't there, or it is a link"));
    QFile f;
    struct stat st;
    if (!f.open(fd, QIODevice::ReadOnly, QFileDevice::AutoCloseHandle)) {
        close(fd);
        return wrong(QStringLiteral("it can't be read"));
    }
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || (mineOnly && (st.st_uid != geteuid() || (st.st_mode & (S_IWGRP | S_IWOTH)))))
        return wrong(QStringLiteral("it is someone else's, or others can write it"));
    QJsonParseError error;
    const QJsonDocument doc = QJsonDocument::fromJson(f.read(1 << 20), &error);
    if (error.error != QJsonParseError::NoError || !doc.isObject())
        return wrong(QStringLiteral("it isn't JSON"));
    static const QRegularExpression exact(QStringLiteral("\\A[a-z0-9][a-z0-9.+-]*[a-z0-9.]\\z")),   // no arch, version, wildcard, or apt's + and - at the end
        thirtyTwo(QStringLiteral("\\A([a-z0-9][a-z0-9.+-]*[a-z0-9.]):i386\\z"));
    QList<ExtraPackage> out;
    QSet<QString> seen;
    const QJsonObject o = doc.object();
    for (const char *section : {"plugins", "apps"}) {
        if (!o.value(QLatin1String(section)).isArray())
            return wrong(QStringLiteral("a part is missing"));
        const bool app = QLatin1String(section) == QLatin1String("apps");
        for (const QJsonValue &v : o.value(QLatin1String(section)).toArray()) {
            const QJsonObject e = v.toObject();
            const auto text = [&e](const char *key) { return e.value(QLatin1String(key)).toString(); };
            const auto list = [&e](const char *key) {
                QStringList all;
                for (const QJsonValue &one : e.value(QLatin1String(key)).toArray())
                    all << one.toString();
                return all;
            };
            const ExtraPackage p{text("package"), list("also"), list("names"), text("app"), text("name"), text("summary"), text("launch"), text("note"), text("why")};
            bool ok = exact.match(p.package).hasMatch() && !p.why.isEmpty() && !p.names.contains(QString())
                && (app ? !p.app.isEmpty() && !p.name.isEmpty() : p.app.isEmpty() && !p.names.isEmpty() && p.also.isEmpty());
            for (const QString &also : p.also)
                ok = ok && thirtyTwo.match(also).captured(1) == p.package;
            if (!ok || seen.contains(p.package))
                return wrong(QStringLiteral("the entry \"%1\" isn't right").arg(p.package));
            seen.insert(p.package);
            out << p;
        }
    }
    return out;
}

QList<ExtraPackage> extraPackages()
{
    return readExtraPackages(qEnvironmentVariable("RONINHUB_EXTRA_PACKAGES", QLatin1String(kExtraPackagesFile)), false).value_or(QList<ExtraPackage>{});
}

bool sharedPc(const QString &passwdFile)
{
    QFile f(passwdFile);
    if (!f.open(QIODevice::ReadOnly))
        return true;   // not known: nothing goes
    int people = 0;
    for (const QByteArray &line : f.readAll().split('\n')) {
        const QList<QByteArray> field = line.split(':');
        const int uid = field.value(2).toInt();
        people += field.size() > 6 && uid >= 1000 && uid < 60000 && !field.at(6).endsWith("nologin") && !field.at(6).endsWith("false");
    }
    return people > 1;
}

bool inAppsMenu(const QString &package, const QString &dpkgInfoDir)
{
    for (const QString &name : {package + QStringLiteral(".list"), package + QStringLiteral(":amd64.list")}) {
        QFile f(dpkgInfoDir + QLatin1Char('/') + name);
        if (!f.open(QIODevice::ReadOnly))
            continue;
        for (const QByteArray &file : f.readAll().split('\n'))
            if (file.startsWith("/usr/share/applications/") && file.endsWith(".desktop"))
                return true;
        return false;
    }
    return true;   // not known: it stays
}
