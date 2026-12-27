#include "sources.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QProcess>
#include <QTemporaryDir>
#include <QRegularExpression>
#include <QSet>

#include <algorithm>
#include <grp.h>
#include <pwd.h>
#include <unistd.h>

namespace {

bool saysRoninos(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly | QIODevice::Text))
        return false;
    // Only the header matters; Origin comes before the file lists.
    for (int i = 0; i < 40 && !f.atEnd(); ++i) {
        const QByteArray line = f.readLine().trimmed();
        if (line.startsWith("Origin:"))
            return line.mid(7).trimmed() == "RoninOS";
    }
    return false;
}

// Runs `p` as _apt when RoninHub runs as root, as apt runs its own helpers: the lists come from any
// source added (review of lab/roninhub-audit8). False when there's no _apt to run it as.
bool runAsApt(QProcess &p, const QString &ownedDir = {})
{
    if (geteuid() != 0)
        return true;
    const passwd *apt = getpwnam("_apt");
    if (!apt)
        return false;
    const uid_t uid = apt->pw_uid;
    const gid_t gid = apt->pw_gid;
    if (!ownedDir.isEmpty() && chown(QFile::encodeName(ownedDir).constData(), uid, gid) != 0)
        return false;
    p.setChildProcessModifier([uid, gid] {
        if (setgroups(0, nullptr) != 0 || setgid(gid) != 0 || setuid(uid) != 0)
            _exit(127);
    });
    return true;
}

// Signed with a key of `keyring`, as sqv (apt's own verifier in trixie) sees it: an InRelease, or a
// Release with its Release.gpg beside it. Only sqv's exit code counts. `room`: where a folder for the
// signed text can go.
bool signedBy(const QString &keyring, const QString &path, const QString &room)
{
    const QString sqv = qEnvironmentVariable("RONINHUB_SQV", QStringLiteral("/usr/bin/sqv"));
    QStringList args{QStringLiteral("--keyring"), keyring};
    QTemporaryDir out(room + QStringLiteral("/roninhub-XXXXXX"));   // sqv writes the signed text to a file it creates (never an existing one)
    if (path.endsWith(QLatin1String("_InRelease"))) {
        if (!out.isValid())
            return false;
        args << QStringLiteral("--message") << QStringLiteral("--output") << out.filePath(QStringLiteral("text")) << path;
    } else if (QFileInfo::exists(path + QStringLiteral(".gpg"))) {
        args << path + QStringLiteral(".gpg") << path;
    } else {
        return false;
    }
    QProcess p;
    if (!runAsApt(p, out.isValid() ? out.path() : QString()))
        return false;
    p.setStandardOutputFile(QProcess::nullDevice());
    p.setStandardErrorFile(QProcess::nullDevice());
    p.start(sqv, args);
    if (!p.waitForFinished(10000)) {
        p.kill();
        p.waitForFinished(1000);
        return false;
    }
    return p.exitStatus() == QProcess::NormalExit && p.exitCode() == 0;
}

// sqv fails the same for a bad signature and for a full disk, and /tmp is in memory and small: one
// that fails there is checked again in /var/tmp, on the disk (review of #52). The helper's own folder is
// /var/tmp already: with the disk full it is /tmp that may have room.
bool signedBy(const QString &keyring, const QString &path)
{
    QStringList rooms{QDir::tempPath(), QStringLiteral("/var/tmp"), QStringLiteral("/tmp")};
    rooms.removeDuplicates();
    return std::any_of(rooms.cbegin(), rooms.cend(), [&](const QString &room) { return signedBy(keyring, path, room); });
}
QString roninosKeyring() { return qEnvironmentVariable("RONINHUB_RONINOS_KEYRING", QStringLiteral("/usr/share/keyrings/roninos-archive-keyring.pgp")); }

// RoninOS's lists: "Origin: RoninOS" is text anyone can write, so they must also be signed with
// RoninOS's key (independent audit of main 2026-12-16)
bool isRoninosRelease(const QString &path)
{
    return saysRoninos(path) && signedBy(roninosKeyring(), path);
}

// The list-file prefixes ("host_path_") of RoninOS's sources in the apt lists directory.
QStringList roninosPrefixes(const QDir &dir)
{
    QStringList prefixes;
    for (const auto &name : dir.entryList({QStringLiteral("*_InRelease"), QStringLiteral("*_Release")}, QDir::Files)) {
        const QString prefix = name.left(name.lastIndexOf(QLatin1Char('_')) + 1);
        if (isRoninosRelease(dir.filePath(name)) && !prefixes.contains(prefix))
            prefixes << prefix;
    }
    return prefixes;
}

// The versions of `package` in one Packages list.
QStringList versionsIn(const QString &path, const QString &package)
{
    QStringList out;
    const QByteArray text = aptListText(path);
    const QByteArray name = package.toUtf8();
    bool ours = false;
    for (const QByteArray &raw : text.split('\n')) {
        const QByteArray line = raw.trimmed();
        if (line.isEmpty())
            ours = false;
        else if (raw.startsWith(' ') || raw.startsWith('\t'))
            continue;   // a field's continuation (a description's lines), never a field
        else if (line.startsWith("Package:"))
            ours = line.mid(8).trimmed() == name;
        else if (ours && line.startsWith("Version:"))
            out << QString::fromUtf8(line.mid(8).trimmed());
    }
    return out;
}

} // namespace

bool newerVersion(const QString &a, const QString &b)
{
    return QProcess::execute(QStringLiteral("dpkg"), {QStringLiteral("--compare-versions"), a, QStringLiteral("gt"), b}) == 0;
}

// A Packages list's text. apt keeps them compressed when told to (Acquire::GzipIndexes, as Debian's
// container images set it): apt's own apt-helper reads every compression apt writes.
QByteArray aptListText(const QString &path)
{
    const auto read = [](const QByteArray &text) { return text.isNull() ? QByteArray("") : text; };
    if (path.endsWith(QLatin1String("_Packages"))) {
        QFile f(path);
        return f.open(QIODevice::ReadOnly) ? read(f.readAll()) : QByteArray();
    }
    QProcess p;
    if (!runAsApt(p))
        return {};
    p.setStandardErrorFile(QProcess::nullDevice());
    p.start(qEnvironmentVariable("RONINHUB_APT_HELPER", QStringLiteral("/usr/lib/apt/apt-helper")), {QStringLiteral("cat-file"), path});
    QByteArray text;
    while (p.state() != QProcess::NotRunning || p.bytesAvailable()) {
        if (!p.waitForReadyRead(10000) && p.state() != QProcess::NotRunning) {
            p.kill();
            p.waitForFinished(1000);
            return {};
        }
        text += p.readAllStandardOutput();
    }
    return p.exitStatus() == QProcess::NormalExit && p.exitCode() == 0 ? read(text) : QByteArray();
}

StoreCandidate roninosCandidate(const QString &aptListsDir, const QString &package)
{
    StoreCandidate c;
    QDir dir(aptListsDir);
    if (!dir.exists())
        return c;
    const QStringList prefixes = roninosPrefixes(dir);
    QHash<QString, QStringList> others;   // host -> versions
    static const QRegularExpression list(QStringLiteral("_Packages(\\.(gz|xz|lz4|zst|bz2|lzma))?$"));
    for (const auto &name : dir.entryList(QDir::Files, QDir::Name)) {
        if (!list.match(name).hasMatch())
            continue;
        const QStringList versions = versionsIn(dir.filePath(name), package);
        bool ours = false;
        for (const auto &prefix : prefixes)
            ours = ours || name.startsWith(prefix);
        if (!ours) {
            // the source's host, or the list's name for one with none (file:/srv/repo)
            QString host = name.section(QLatin1Char('_'), 0, 0).replace(QLatin1String("%3a"), QLatin1String(":"));
            others[host.isEmpty() ? name : host] += versions;
            continue;
        }
        for (const QString &v : versions)
            if (c.version.isEmpty() || newerVersion(v, c.version))
                c.version = v;
    }
    if (c.version.isEmpty())
        return c;
    for (auto it = others.cbegin(); it != others.cend(); ++it)
        if (it.value().contains(c.version, Qt::CaseInsensitive)) {   // apt matches versions so
            c.otherSource = it.key();
            break;
        }
    return c;
}

bool linkTrustedLists(const QString &aptListsDir, const QString &into)
{
    QDir(into).removeRecursively();
    const QDir dir(aptListsDir);
    if (!dir.exists() || !QDir().mkpath(into + QStringLiteral("/partial")))
        return false;
    QStringList releases;   // every source's beginning of its files' names
    QSet<QString> trusted;
    for (const auto &name : dir.entryList({QStringLiteral("*_InRelease"), QStringLiteral("*_Release")}, QDir::Files)) {
        const QString prefix = name.left(name.lastIndexOf(QLatin1Char('_')) + 1), path = dir.filePath(name);
        releases << prefix;
        if (signedBy(QStringLiteral("/usr/share/keyrings/debian-archive-keyring.pgp"), path) || isRoninosRelease(path))
            trusted.insert(prefix);
    }
    if (trusted.isEmpty())
        return false;
    for (const auto &name : dir.entryList(QDir::Files)) {
        QString own;
        for (const QString &prefix : std::as_const(releases))
            if (name.startsWith(prefix) && prefix.size() > own.size())
                own = prefix;
        if (trusted.contains(own) && !QFile::link(dir.filePath(name), into + QLatin1Char('/') + name))
            return false;
    }
    return true;
}

QStringList roninosComponentFiles(const QString &aptListsDir)
{
    QDir dir(aptListsDir);
    if (!dir.exists())
        return {};
    const QStringList prefixes = roninosPrefixes(dir);
    static const QRegularExpression components(QStringLiteral("Components-[a-z0-9_]+\\.(yml|xml)(\\.gz)?$"));
    QStringList out;
    for (const auto &name : dir.entryList(QDir::Files, QDir::Name)) {
        if (!components.match(name).hasMatch())
            continue;
        for (const auto &prefix : prefixes)
            if (name.startsWith(prefix)) {
                out << dir.filePath(name);
                break;
            }
    }
    return out;
}

QMap<QString, QString> flatpakAppstreamDirs(const QString &installationPath, const QString &arch)
{
    QMap<QString, QString> out;
    QDir root(installationPath + QStringLiteral("/appstream"));
    for (const auto &remote : root.entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
        const QString active = root.filePath(remote + QLatin1Char('/') + arch + QStringLiteral("/active"));
        if (QFileInfo::exists(active + QStringLiteral("/appstream.xml")) || QFileInfo::exists(active + QStringLiteral("/appstream.xml.gz")))
            out.insert(remote, active);
    }
    return out;
}

QString prepareCatalogDir(const QString &dir, const QStringList &files, const QString &iconsOrigin, const QString &iconsDir)
{
    QDir(dir).removeRecursively();
    QDir().mkpath(dir + QStringLiteral("/xml"));
    QDir().mkpath(dir + QStringLiteral("/yaml"));
    int n = 0;
    for (const auto &file : files) {
        const QString name = QFileInfo(file).fileName();
        const bool yaml = name.contains(QLatin1String(".yml"));
        QFile::link(file, QStringLiteral("%1/%2/%3-%4").arg(dir, yaml ? QStringLiteral("yaml") : QStringLiteral("xml")).arg(n++).arg(name));
    }
    if (!iconsOrigin.isEmpty() && !iconsDir.isEmpty() && QFileInfo(iconsDir).isDir()) {
        QDir().mkpath(dir + QStringLiteral("/icons"));
        QFile::link(iconsDir, dir + QStringLiteral("/icons/") + iconsOrigin);
    }
    return dir;
}

CatalogDirs prepareCatalog(const QString &cacheRoot, const QString &aptListsDir, const QString &roninosIconsDir,
                           const QString &flatpakInstallation, const QString &arch)
{
    CatalogDirs out;
    // Remove what earlier runs prepared for remotes that are gone.
    QDir root(cacheRoot);
    for (const auto &old : root.entryList({QStringLiteral("flatpak-*")}, QDir::Dirs))
        QDir(root.filePath(old)).removeRecursively();

    const QStringList roninos = roninosComponentFiles(aptListsDir);
    if (!roninos.isEmpty())
        out.roninos << prepareCatalogDir(cacheRoot + QStringLiteral("/roninos"), roninos, QStringLiteral("roninos"), roninosIconsDir);

    const auto remotes = flatpakAppstreamDirs(flatpakInstallation, arch);
    for (auto it = remotes.cbegin(); it != remotes.cend(); ++it) {
        QString file = it.value() + QStringLiteral("/appstream.xml");
        if (!QFileInfo::exists(file))
            file += QStringLiteral(".gz");
        // Flatpak writes origin="flatpak" into every remote's data; icons follow that origin.
        out.flatpak << prepareCatalogDir(cacheRoot + QStringLiteral("/flatpak-") + it.key(), {file}, QStringLiteral("flatpak"),
                                         it.value() + QStringLiteral("/icons"));
    }
    return out;
}
