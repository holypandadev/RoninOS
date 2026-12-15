#include "appimages.h"
#include "localfile.h"

#include <QCryptographicHash>
#include <QDir>
#include <QEventLoop>
#include <atomic>
#include <QFile>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QScopeGuard>
#include <QTimer>
#include <QUrl>

#include <cstdio>
#include <QFileInfo>
#include <QProcess>
#include <QStandardPaths>
#include <QTemporaryDir>
#include "boundedrun.h"

#include "zsync.h"

namespace {

QString dataDir() { return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation); }
QString launchersDir() { return dataDir() + QStringLiteral("/applications"); }
QString iconsDir() { return dataDir() + QStringLiteral("/roninhub/appimages"); }

// What we take out of an AppImage: its launcher text and its icon (a file inside a temp dir).
// What one look inside an AppImage may take out: each file, all of them together, how many.
constexpr qint64 kMemberCap = 8 * 1024 * 1024;
constexpr qint64 kTotalCap = 16 * 1024 * 1024;
constexpr int kFilesCap = 64;

// What one look inside has taken out so far, over all its steps.
struct Budget {
    qint64 bytes = 0;
    int files = 0;
    bool over = false;   // a step would have passed a limit: the whole look fails
};

struct Extracted {
    QString desktop;
    QString icon;
    QString error;
};

bool unsquash(const QString &appImage, qint64 offset, const QString &root, const QStringList &patterns, Budget &budget)
{
    // Only launchers and icons are taken out, and only small ones, with a limit on them all together
    // over every step of one look: a small AppImage that unpacks to far more never fills memory or /tmp.
    if (budget.over)
        return false;
    int rc = -1;
    const QByteArray listing = boundedRun(QStringLiteral("unsquashfs"), QStringList{QStringLiteral("-o"), QString::number(offset), QStringLiteral("-lls"), appImage} + patterns,
                                          60000, 1 << 20, &rc);
    if (rc < 0 || rc > 2)   // stopped at a limit, or no squashfs it can read
        return false;
    qint64 total = budget.bytes;
    int files = budget.files;
    for (const QByteArray &line : listing.split('\n')) {
        const QList<QByteArray> f = line.simplified().split(' ');
        if (f.size() > 5 && f.at(0).startsWith('-')) {
            const qint64 size = f.at(2).toLongLong();
            total += size;
            if (size > kMemberCap || total > kTotalCap || ++files > kFilesCap) {
                budget.over = true;
                return false;
            }
        }
    }
    budget.bytes = total;
    budget.files = files;
    // its messages are only logged: a few KiB of them are enough
    const QByteArray log = boundedRun(QStringLiteral("unsquashfs"), QStringList{QStringLiteral("-no-xattrs"), QStringLiteral("-n"), QStringLiteral("-f"),
                                                                                QStringLiteral("-o"), QString::number(offset), QStringLiteral("-d"), root, appImage}
                                                                        + patterns,
                                      60000, 64 * 1024, &rc, true);
    if (rc < 0 || rc > 2)  // 2: some patterns matched nothing
        qWarning("unsquashfs: %s", log.constData());
    return rc >= 0 && rc <= 2;
}

// The regular file a name inside the AppImage stands for, following its own relative links only.
QString resolve(const QString &appImage, qint64 offset, const QString &root, QString name, Budget &budget)
{
    for (int hops = 0; hops < 4; ++hops) {
        const QFileInfo fi(root + QLatin1Char('/') + name);
        if (!fi.isSymLink())
            return fi.isFile() ? fi.filePath() : QString();
        const QString raw = fi.readSymLink();  // as written in the link, never resolved outside the AppImage
        if (raw.isEmpty() || raw.startsWith(QLatin1Char('/')) || raw.split(QLatin1Char('/')).contains(QStringLiteral("..")))
            return {};
        const QString dir = QFileInfo(name).path();
        name = (dir == QLatin1String(".") ? QString() : dir + QLatin1Char('/')) + raw;
        if (!QFileInfo::exists(root + QLatin1Char('/') + name) && !unsquash(appImage, offset, root, {name}, budget))
            return {};
    }
    return {};
}

Extracted extract(const QString &path, const QString &scratch)
{
    Extracted out;
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        out.error = QStringLiteral("RoninHub can't find this file.");
        return out;
    }
    const qint64 offset = elfEnd(f.read(64));
    f.seek(offset);
    if (offset <= 0 || f.read(4) != "hsqs") {
        out.error = QStringLiteral("This AppImage is damaged or isn't an AppImage.");
        return out;
    }
    f.close();
    const QString root = scratch + QStringLiteral("/root");
    Budget budget;
    if (!unsquash(path, offset, root, {QStringLiteral("*.desktop"), QStringLiteral(".DirIcon")}, budget)) {
        out.error = QStringLiteral("This AppImage is damaged or isn't an AppImage.");
        return out;
    }
    const QStringList desktops = QDir(root).entryList({QStringLiteral("*.desktop")}, QDir::Files | QDir::System | QDir::Hidden, QDir::Name);
    QString iconName;
    if (!desktops.isEmpty()) {
        const QString file = resolve(path, offset, root, desktops.first(), budget);
        QFile d(file);
        if (!file.isEmpty() && QFileInfo(file).size() < (1 << 20) && d.open(QIODevice::ReadOnly))
            out.desktop = QString::fromUtf8(d.readAll());
        for (const QString &line : out.desktop.split(QLatin1Char('\n')))
            if (line.startsWith(QLatin1String("Icon=")))
                iconName = line.mid(5).trimmed();
    }
    // The icon the launcher names, at the top of the AppImage as the AppImage format asks; else .DirIcon.
    if (!iconName.isEmpty() && !iconName.contains(QLatin1Char('/'))) {
        for (const char *ext : {".png", ".svg"}) {
            const QString name = iconName + QLatin1String(ext);
            unsquash(path, offset, root, {name}, budget);
            if (const QString found = resolve(path, offset, root, name, budget); !found.isEmpty()) {
                out.icon = found;
                break;
            }
        }
    }
    if (out.icon.isEmpty())
        out.icon = resolve(path, offset, root, QStringLiteral(".DirIcon"), budget);
    if (budget.over)
        return Extracted{{}, {}, QStringLiteral("This AppImage is damaged or isn't an AppImage.")};
    return out;
}

QString iconExtension(const QString &file)
{
    QFile f(file);
    if (!f.open(QIODevice::ReadOnly))
        return {};
    const QByteArray head = f.read(512);
    if (head.startsWith("\x89PNG"))
        return QStringLiteral("png");
    if (head.contains("<svg"))
        return QStringLiteral("svg");
    return {};
}

QString desktopValue(const QString &text, const QString &key)
{
    for (const QString &line : text.split(QLatin1Char('\n')))
        if (line.startsWith(key + QLatin1Char('=')))
            return line.mid(key.size() + 1).trimmed();
    return {};
}

QString unescape(QString s)
{
    s.replace(QStringLiteral("\\\\"), QStringLiteral("\x01"));
    s.replace(QStringLiteral("\\n"), QStringLiteral("\n"));
    s.replace(QStringLiteral("\x01"), QStringLiteral("\\"));
    return s;
}

// The update information in an AppImage's runtime, read from the file without running it.
QString updateInfoOf(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly))
        return {};
    const qint64 end = elfEnd(f.read(64));
    if (end <= 0 || end > (qint64(64) << 20))
        return {};
    f.seek(0);
    return appImageUpdateInfo(f.read(end));
}

bool updatable(const QString &path)
{
    const UpdateSource u = parseUpdateInfo(updateInfoOf(path));
    return u.kind == UpdateSource::Zsync || u.kind == UpdateSource::GitHubZsync;
}

std::atomic<bool> g_checksCancelled{false};

// Blocking HTTP for the worker threads updates run on.
struct Fetch {
    int status = 0;
    QString error;
    qint64 bytes = 0;
};
Fetch get(QNetworkAccessManager &nam, const QUrl &url, QByteArray *body, QFile *into = nullptr, qint64 at = 0,
          const QByteArray &range = {}, qint64 limit = qint64(64) << 20, bool check = false)
{
    Fetch out;
    QNetworkRequest req(url);
    req.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("RoninHub"));
    req.setTransferTimeout(60000);
    if (!range.isEmpty())
        req.setRawHeader("Range", "bytes=" + range);
    QNetworkReply *reply = nam.get(req);
    QEventLoop loop;
    bool started = false;
    QObject::connect(reply, &QNetworkReply::readyRead, &loop, [&] {
        if (!started) {
            started = true;
            out.status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
            if (into && out.status == 206 && !reply->rawHeader("Content-Range").startsWith("bytes " + QByteArray::number(at) + '-')) {
                out.error = QStringLiteral("the server sent another part than the one asked for");
                reply->abort();
                return;
            }
            if (into)
                into->seek(range.isEmpty() || out.status != 206 ? 0 : at);
        }
        const QByteArray chunk = reply->readAll();
        out.bytes += chunk.size();
        if (into) {
            // never more than the new file's size, whatever the server sends
            if (out.bytes > limit || into->write(chunk) != chunk.size()) {
                out.error = QStringLiteral("the server sent more than the file's size");
                reply->abort();
            }
        } else if (body) {
            if (body->size() + chunk.size() > limit)
                reply->abort();
            else
                body->append(chunk);
        }
    });
    QObject::connect(reply, &QNetworkReply::finished, &loop, &QEventLoop::quit);
    // a last guard on top of the transfer timeout: never wait forever
    QTimer guard;
    guard.setSingleShot(true);
    QObject::connect(&guard, &QTimer::timeout, reply, &QNetworkReply::abort);
    guard.start(5 * 60 * 1000);
    // an update check (not an update the user started) stops when RoninHub closes
    QTimer cancelled;
    if (check) {
        QObject::connect(&cancelled, &QTimer::timeout, reply, [reply] {
            if (AppImages::checksCancelled())
                reply->abort();
        });
        cancelled.start(100);
    }
    if (!reply->isFinished())
        loop.exec();
    out.status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    if (reply->error() != QNetworkReply::NoError && out.error.isEmpty())
        out.error = reply->errorString();
    reply->deleteLater();
    return out;
}

// The .zsync control file an AppImage's update information points to, and its URL.
bool fetchControl(QNetworkAccessManager &nam, const QString &appImage, ZsyncControl *control, QUrl *controlUrl, QString *error, bool check = false)
{
    const UpdateSource u = parseUpdateInfo(updateInfoOf(appImage));
    QUrl url;
    if (u.kind == UpdateSource::Zsync) {
        url = QUrl(u.url);
    } else if (u.kind == UpdateSource::GitHubZsync) {
        const QString api = qEnvironmentVariable("RONINHUB_GITHUB_API", QStringLiteral("https://api.github.com"));
        const QString release = u.tag == QLatin1String("latest") ? QStringLiteral("latest") : QStringLiteral("tags/") + u.tag;
        QByteArray json;
        const Fetch f = get(nam, QUrl(QStringLiteral("%1/repos/%2/%3/releases/%4").arg(api, u.owner, u.repo, release)), &json, nullptr, 0, {}, qint64(64) << 20, check);
        if (!f.error.isEmpty() || f.status != 200) {
            *error = f.error.isEmpty() ? QStringLiteral("HTTP %1").arg(f.status) : f.error;
            return false;
        }
        url = QUrl(releaseAssetUrl(json, u.glob));
    } else {
        *error = QStringLiteral("no update information");
        return false;
    }
    if (!updateUrlAllowed(url)) {
        *error = QStringLiteral("no .zsync file over https");
        return false;
    }
    QByteArray data;
    const Fetch f = get(nam, url, &data, nullptr, 0, {}, qint64(64) << 20, check);
    if (!f.error.isEmpty() || f.status != 200) {
        *error = f.error.isEmpty() ? QStringLiteral("HTTP %1").arg(f.status) : f.error;
        return false;
    }
    *control = parseZsyncControl(data);
    *controlUrl = url;
    if (!control->valid()) {
        *error = QStringLiteral("not a .zsync file");
        return false;
    }
    return true;
}

QString sha1Of(QFile &f)
{
    QCryptographicHash h(QCryptographicHash::Sha1);
    f.seek(0);
    h.addData(&f);
    return QString::fromLatin1(h.result().toHex());
}

QString sha1Of(const QString &path)
{
    QFile f(path);
    return f.open(QIODevice::ReadOnly) ? sha1Of(f) : QString();
}

// Writes an AppImage's launcher and icon from what was extracted from it.
bool writeLauncher(const QString &id, const QString &target, const Extracted &e, QString *error)
{
    QString icon;
    for (const QString &old : QDir(iconsDir()).entryList({id + QStringLiteral(".png"), id + QStringLiteral(".svg")}, QDir::Files))
        QFile::remove(iconsDir() + QLatin1Char('/') + old);
    if (const QString ext = iconExtension(e.icon); !ext.isEmpty()) {
        QDir().mkpath(iconsDir());
        icon = iconsDir() + QLatin1Char('/') + id + QLatin1Char('.') + ext;
        if (!QFile::copy(e.icon, icon))
            icon.clear();
    }
    QDir().mkpath(launchersDir());
    QFile launcher(AppImages::launcherFile(id));
    if (!launcher.open(QIODevice::WriteOnly | QIODevice::Truncate) || launcher.write(makeLauncher(e.desktop, target, icon).toUtf8()) < 0) {
        *error = QStringLiteral("Couldn't add the AppImage to your apps.");
        return false;
    }
    return true;
}

} // namespace

void AppImages::cancelChecks(bool cancel) { g_checksCancelled = cancel; }
bool AppImages::checksCancelled() { return g_checksCancelled; }

QString AppImages::applicationsDir() { return QDir::homePath() + QStringLiteral("/Applications"); }
QString AppImages::launcherFile(const QString &id) { return launchersDir() + QStringLiteral("/roninhub-appimage-") + id + QStringLiteral(".desktop"); }

FileInfo AppImages::inspect(const QString &path)
{
    FileInfo info;
    info.path = path;
    info.kind = FileKind::AppImage;
    info.size = QFileInfo(path).size();
    info.id = appImageSlug(QFileInfo(path).fileName());
    QTemporaryDir scratch;
    const Extracted e = extract(path, scratch.path());
    if (!e.error.isEmpty()) {
        info.error = e.error;
        return info;
    }
    info.name = desktopValue(e.desktop, QStringLiteral("Name"));
    if (info.name.isEmpty())
        info.name = QFileInfo(path).completeBaseName();
    info.version = desktopValue(e.desktop, QStringLiteral("X-AppImage-Version"));
    info.summary = desktopValue(e.desktop, QStringLiteral("Comment"));
    if (QFile icon(e.icon); !e.icon.isEmpty() && icon.open(QIODevice::ReadOnly))
        info.iconPath = keepIcon(icon.read(512 * 1024 + 1), info.id);
    return info;
}

QString AppImages::add(const QString &path, QString *error)
{
    QTemporaryDir scratch;
    const Extracted e = extract(path, scratch.path());
    if (!e.error.isEmpty()) {
        *error = e.error;
        return {};
    }
    const QString dir = applicationsDir();
    if (!QDir().mkpath(dir)) {
        *error = QStringLiteral("Couldn't create your Applications folder.");
        return {};
    }
    // A free name in ~/Applications (the file may already be there).
    const QString base = appImageSlug(QFileInfo(path).fileName());
    QString id = base;
    QString target = dir + QLatin1Char('/') + id + QStringLiteral(".AppImage");
    const QString source = QFileInfo(path).canonicalFilePath();
    for (int n = 2; QFileInfo::exists(target) && QFileInfo(target).canonicalFilePath() != source; ++n) {
        id = base + QLatin1Char('-') + QString::number(n);
        target = dir + QLatin1Char('/') + id + QStringLiteral(".AppImage");
    }
    if (QFileInfo(target).canonicalFilePath() != source) {
        // Moved, so the app lives in one place; copied when it sits on another drive.
        if (!QFile::rename(path, target)) {
            if (!QFile::copy(path, target)) {
                QFile::remove(target);
                *error = QStringLiteral("Couldn't copy the AppImage to your Applications folder. Check there is free space.");
                return {};
            }
            QFile::remove(path);
        }
    }
    QFile::setPermissions(target, QFile::permissions(target) | QFile::ExeOwner | QFile::ExeUser | QFile::ExeGroup | QFile::ExeOther
                                      | QFile::ReadOwner | QFile::ReadUser | QFile::WriteOwner | QFile::WriteUser);
    return writeLauncher(id, target, e, error) ? id : QString();
}

QList<InstalledAppImage> AppImages::list()
{
    QList<InstalledAppImage> out;
    const QDir dir(launchersDir());
    for (const QString &name : dir.entryList({QStringLiteral("roninhub-appimage-*.desktop")}, QDir::Files, QDir::Name)) {
        QFile f(dir.filePath(name));
        if (!f.open(QIODevice::ReadOnly))
            continue;
        const QString text = QString::fromUtf8(f.read(1 << 20));
        InstalledAppImage a;
        a.id = name.mid(18).chopped(8);
        a.name = desktopValue(text, QStringLiteral("Name"));
        a.path = unescape(desktopValue(text, QStringLiteral("X-RoninHub-AppImage")));
        a.icon = unescape(desktopValue(text, QStringLiteral("Icon")));
        if (!a.icon.startsWith(QLatin1Char('/')))
            a.icon.clear();
        a.version = desktopValue(text, QStringLiteral("X-AppImage-Version"));
        a.updatable = updatable(a.path);
        out << a;
    }
    return out;
}

bool AppImages::remove(const QString &id, QString *error)
{
    if (id.isEmpty() || appImageSlug(id) != id) {
        *error = QStringLiteral("No AppImage called %1.").arg(id);
        return false;
    }
    for (const InstalledAppImage &a : list()) {
        if (a.id != id)
            continue;
        // Only a file in ~/Applications is ever deleted, whatever the launcher says.
        const QFileInfo file(a.path);
        if (file.exists() && file.absoluteDir().canonicalPath() == QDir(applicationsDir()).canonicalPath() && !QFile::remove(a.path)) {
            *error = QStringLiteral("Couldn't delete %1. Check the file isn't open.").arg(a.name);
            return false;
        }
        QFile::remove(launcherFile(id));
        for (const QString &icon : QDir(iconsDir()).entryList({id + QStringLiteral(".png"), id + QStringLiteral(".svg")}, QDir::Files))
            QFile::remove(iconsDir() + QLatin1Char('/') + icon);
        return true;
    }
    *error = QStringLiteral("No AppImage called %1.").arg(id);
    return false;
}

bool AppImages::hasUpdate(const InstalledAppImage &app, QString *error)
{
    QNetworkAccessManager nam;
    ZsyncControl control;
    QUrl url;
    QString why;
    if (!fetchControl(nam, app.path, &control, &url, &why, true)) {
        if (error)
            *error = why;
        return false;
    }
    return control.header.sha1 != sha1Of(app.path);
}

bool AppImages::update(const QString &id, QString *error, const std::function<void(int)> &progress)
{
    InstalledAppImage app;
    for (const auto &a : list())
        if (a.id == id)
            app = a;
    const QString name = app.name.isEmpty() ? id : app.name;
    const QFileInfo file(app.path);
    if (app.id.isEmpty() || !file.exists() || file.absoluteDir().canonicalPath() != QDir(applicationsDir()).canonicalPath()) {
        *error = QStringLiteral("No AppImage called %1.").arg(id);
        return false;
    }
    const QString offline = QStringLiteral("Couldn't update %1. Check your internet connection.").arg(name);
    const QString mismatch = QStringLiteral("Couldn't update %1: the download didn't match what its developer published.").arg(name);
    QNetworkAccessManager nam;
    ZsyncControl control;
    QUrl controlUrl;
    QString why;
    if (!fetchControl(nam, app.path, &control, &controlUrl, &why)) {
        qWarning("appimage update %s: %s", qPrintable(id), qPrintable(why));
        *error = offline;
        return false;
    }
    const QUrl url = controlUrl.resolved(QUrl(control.header.url.isEmpty() ? control.header.filename : control.header.url));
    if (!updateUrlAllowed(url)) {
        qWarning("appimage update %s: not over https: %s", qPrintable(id), qPrintable(url.toString()));
        *error = offline;
        return false;
    }

    // The new file is put together next to the old one, under a hidden name, and renamed over it
    // only once its SHA-1 is right: the old one stays usable until then.
    const QString part = file.absolutePath() + QStringLiteral("/.") + file.fileName() + QStringLiteral(".part");
    QFile::remove(part);
    QFile out(part);
    auto cleanup = qScopeGuard([&] {
        out.close();
        QFile::remove(part);
    });
    QFile old(app.path);
    if (!old.open(QIODevice::ReadOnly) || !out.open(QIODevice::ReadWrite | QIODevice::Truncate)) {
        *error = QStringLiteral("Couldn't update %1. Check there is free space.").arg(name);
        return false;
    }
    const qint64 length = control.header.length;
    const uchar *oldData = old.size() > 0 ? old.map(0, old.size()) : nullptr;
    const QVector<qint64> from = zsyncMatch(control, reinterpret_cast<const char *>(oldData), old.size());
    const qint64 bs = control.blocksize;
    for (int i = 0; i < from.size(); ++i)
        if (from[i] >= 0) {
            const qint64 n = qMin(bs, length - qint64(i) * bs);
            out.seek(qint64(i) * bs);
            if (out.write(reinterpret_cast<const char *>(oldData) + from[i], n) != n) {
                *error = QStringLiteral("Couldn't update %1. Check there is free space.").arg(name);
                return false;
            }
        }
    // Download what's missing; neighbouring ranges a few blocks apart go in one request.
    QList<QPair<qint64, qint64>> ranges;
    for (const auto &r : zsyncMissing(control, from)) {
        if (!ranges.isEmpty() && r.first - ranges.last().second <= 4 * bs)
            ranges.last().second = r.second;
        else
            ranges << r;
    }
    qint64 wanted = 0, got = 0;
    for (const auto &r : ranges)
        wanted += r.second - r.first + 1;
    bool whole = false;
    for (const auto &r : ranges) {
        const Fetch f = get(nam, url, nullptr, &out, r.first, QByteArray::number(r.first) + '-' + QByteArray::number(r.second), length);
        if (!f.error.isEmpty() || (f.status != 206 && f.status != 200)) {
            qWarning("appimage update %s: %s", qPrintable(id), qPrintable(f.error.isEmpty() ? QString::number(f.status) : f.error));
            *error = offline;
            return false;
        }
        if (f.status == 200) {  // the server sent the whole file
            whole = true;
            break;
        }
        got += f.bytes;
        if (progress && wanted > 0)
            progress(int(got * 100 / wanted));
    }
    out.resize(length);
    out.flush();
    if (sha1Of(out) != control.header.sha1 && !whole) {
        // Something matched wrongly, or the server's parts don't fit together: try the whole file once.
        out.resize(0);
        const Fetch f = get(nam, url, nullptr, &out, 0, {}, length);
        if (!f.error.isEmpty() || f.status != 200) {
            *error = offline;
            return false;
        }
        out.flush();
    }
    if (out.size() != length || sha1Of(out) != control.header.sha1) {
        *error = mismatch;
        return false;
    }
    out.setPermissions(old.permissions() | QFile::ExeOwner | QFile::ExeUser | QFile::ReadOwner | QFile::WriteOwner);
    out.close();
    old.unmap(const_cast<uchar *>(oldData));
    old.close();
    QTemporaryDir scratch;
    const Extracted e = extract(part, scratch.path());
    if (!e.error.isEmpty()) {
        *error = QStringLiteral("Couldn't update %1: the new version is damaged.").arg(name);
        return false;
    }
    if (::rename(QFile::encodeName(part).constData(), QFile::encodeName(app.path).constData()) != 0) {
        *error = QStringLiteral("Couldn't update %1. Check the file isn't open.").arg(name);
        return false;
    }
    cleanup.dismiss();
    return writeLauncher(id, app.path, e, error);
}
