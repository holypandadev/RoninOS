#include "aptsources.h"

#include <QFileInfo>
#include <QRegularExpression>
#include <QStorageInfo>
#include <QUrl>

#include <algorithm>
#include <cstring>

QList<AptSource> parseSourceFile(const QString &path, const QString &text)
{
    QList<AptSource> out;
    if (path.endsWith(QLatin1String(".sources"))) {
        // deb822: stanzas of "Key: value"
        AptSource s{path, {}, {}};
        bool enabled = true;
        auto flush = [&] {
            if (!s.url.isEmpty() && enabled)
                out << s;
            s = AptSource{path, {}, {}};
            enabled = true;
        };
        for (QString line : text.split(QLatin1Char('\n'))) {
            line = line.trimmed();
            if (line.startsWith(QLatin1Char('#')))
                continue;
            if (line.isEmpty()) {
                flush();
                continue;
            }
            const QString key = line.section(QLatin1Char(':'), 0, 0).trimmed().toLower();
            const QString value = line.section(QLatin1Char(':'), 1).trimmed();
            if (key == QLatin1String("uris") && s.url.isEmpty())
                s.url = value.section(QLatin1Char(' '), 0, 0);
            else if (key == QLatin1String("signed-by") && value.startsWith(QLatin1Char('/')))
                s.keyring = value;
            else if (key == QLatin1String("enabled") && value.compare(QLatin1String("no"), Qt::CaseInsensitive) == 0)
                enabled = false;
        }
        flush();
        return out;
    }
    static const QRegularExpression deb(QStringLiteral("^deb(?:-src)?\\s+(\\[([^\\]]*)\\]\\s+)?(\\S+)\\s"));
    for (const QString &raw : text.split(QLatin1Char('\n'))) {
        const auto m = deb.match(raw.trimmed() + QLatin1Char(' '));
        if (!m.hasMatch() || !m.captured(3).contains(QLatin1String("://")))
            continue;
        AptSource s{path, m.captured(3), {}};
        for (const QString &opt : m.captured(2).split(QLatin1Char(' '), Qt::SkipEmptyParts))
            if (opt.startsWith(QLatin1String("signed-by=")))
                s.keyring = opt.mid(10);
        out << s;  // every entry: any of them can fail, or name a keyring
    }
    return out;
}

QString sourceStem(const QString &file)
{
    const QString name = QFileInfo(file).fileName();
    return name.left(name.lastIndexOf(QLatin1Char('.')));
}

bool isExternalSourceFile(const QString &fileName)
{
    if (!fileName.endsWith(QLatin1String(".list")) && !fileName.endsWith(QLatin1String(".sources")))
        return false;
    return !fileName.startsWith(QLatin1String("roninos")) && !fileName.startsWith(QLatin1String("debian."));
}

QStringList newFiles(const QStringList &before, const QStringList &after)
{
    QStringList out;
    for (const QString &f : after)
        if (!before.contains(f))
            out << f;
    return out;
}

namespace {

QString normalised(QString url)
{
    while (url.endsWith(QLatin1Char('/')) || url.endsWith(QLatin1String("/.")))
        url.chop(url.endsWith(QLatin1Char('/')) ? 1 : 2);
    return url;
}

// Every source whose URL is the longest prefix of url: several files may use the same one.
QList<const AptSource *> sourcesFor(const QString &url, const QList<AptSource> &sources)
{
    const QString u = normalised(url);
    QList<const AptSource *> best;
    qsizetype bestSize = 0;
    for (const auto &s : sources) {
        const QString base = normalised(s.url);
        if (base.isEmpty() || !(u == base || u.startsWith(base + QLatin1Char('/')) || u.startsWith(base + QLatin1Char(' '))))
            continue;
        if (base.size() > bestSize) {
            best.clear();
            bestSize = base.size();
        }
        if (base.size() == bestSize)
            best << &s;
    }
    return best;
}

} // namespace

bool sameSourceUrl(const QString &a, const QString &b) { return !a.isEmpty() && normalised(a) == normalised(b); }

QString aptListPrefix(const QString &url)
{
    // as apt's URItoFileName: no scheme, user or password; its special characters as %xx; "/" as "_"
    QString rest = normalised(url);
    static const QRegularExpression scheme(QStringLiteral("^[A-Za-z0-9+.-]+:(//)?"));
    const auto m = scheme.match(rest);
    if (!m.hasMatch())
        return {};
    rest = rest.mid(m.capturedLength());
    const qsizetype slash = rest.indexOf(QLatin1Char('/'));
    if (const qsizetype at = rest.left(slash).lastIndexOf(QLatin1Char('@')); !m.captured(1).isEmpty() && at >= 0)
        rest = rest.mid(at + 1);
    QByteArray out;
    for (const char c : (rest + QLatin1Char('/')).toUtf8()) {
        if (c == '/')
            out += '_';
        else if (c <= 0x20 || c == 0x7f || strchr("\\|{}[]<>\"^~_=!@#$%&*", c))
            out += '%' + QByteArray(1, c).toHex();
        else
            out += c;
    }
    return QString::fromLatin1(out);
}

QList<SkippedSource> failedSources(const QString &output, const QList<AptSource> &sources)
{
    QList<SkippedSource> out;
    auto add = [&](const QString &url, const QString &reason) {
        for (const AptSource *s : sourcesFor(url, sources)) {
            bool known = false;
            for (auto &o : out)
                if (o.file == s->file) {
                    known = true;
                    if (reason == kBadSignature)
                        o.reason = reason;  // the more telling of the two
                }
            if (!known)
                out << SkippedSource{s->file, s->url, reason};
        }
    };
    static const QRegularExpression err(QStringLiteral("^Err:\\d+ (\\S+)"));
    static const QRegularExpression gpg(QStringLiteral("^[WE]: (?:GPG error|OpenPGP signature verification failed): (\\S+)"));
    static const QRegularExpression unsigned_(QStringLiteral("^E: The repository '(\\S+)"));
    static const QRegularExpression fetch(QStringLiteral("^[WE]: Failed to fetch (\\S+)"));
    const QStringList lines = output.split(QLatin1Char('\n'));
    for (int i = 0; i < lines.size(); ++i) {
        const QString &l = lines.at(i);
        if (auto m = err.match(l); m.hasMatch()) {
            const QString detail = lines.value(i + 1);
            const bool sig = detail.contains(QLatin1String("signature")) || detail.contains(QLatin1String("NO_PUBKEY"))
                             || detail.contains(QLatin1String("not signed")) || detail.contains(QLatin1String("sqv"))
                             || detail.contains(QLatin1String("Missing key"));
            add(m.captured(1), sig ? kBadSignature : QStringLiteral("couldn't be reached"));
        } else if (auto m2 = gpg.match(l); m2.hasMatch()) {
            add(m2.captured(1), kBadSignature);
        } else if (auto m3 = unsigned_.match(l); m3.hasMatch()) {
            add(m3.captured(1), kBadSignature);
        } else if (auto m4 = fetch.match(l); m4.hasMatch()) {
            add(m4.captured(1), QStringLiteral("couldn't be reached"));
        }
    }
    return out;
}

QString skippedSentence(const QString &name, const SkippedSource &s)
{
    const QString host = QUrl(s.url).host();
    QString why = s.reason;
    if (why == QLatin1String("couldn't be reached"))
        why = QStringLiteral("its source couldn't be reached");
    return QStringLiteral("Skipped updates from %1%2: %3.").arg(name, host.isEmpty() ? QString() : QStringLiteral(" (%1)").arg(host), why);
}

bool downloadGoneFromServer(const QString &output)
{
    // "E: Failed to fetch <url>  404  Not Found [IP: ...]" (an http server may say "File not found")
    static const QRegularExpression gone(QStringLiteral("^E: Failed to fetch \\S+\\s+404\\s"), QRegularExpression::MultilineOption);
    return gone.match(output).hasMatch();
}

bool refreshFailedForNetwork(const QString &output)
{
    // "W: Failed to fetch <url>  <reason>" (or E:), one line per index apt couldn't fetch
    static const QRegularExpression fetch(QStringLiteral("^[WE]: Failed to fetch (\\S+)\\s+(.*)$"), QRegularExpression::MultilineOption);
    static const QRegularExpression network(QStringLiteral(
        "Temporary failure resolving|Could not resolve|Unable to connect to|Could not connect to|Connection timed out|"
        "connection timed out|Connection failed|Network is unreachable|No route to host|Could not wait for server fd|"
        "does the network require authentication\\?"));
    // a signature apt refused is a real failure, whatever else couldn't be fetched beside it: apt
    // writes no "Failed to fetch" for it (audit of main 16d13ae). Not "is not signed": apt says that
    // of a captive portal's page too.
    static const QRegularExpression signature(QStringLiteral("^[WE]: (?:OpenPGP signature verification failed|GPG error): (\\S+)"),
                                              QRegularExpression::MultilineOption);
    QStringList unreachable;   // the indexes that failed for want of a network
    int failed = 0;
    for (auto it = fetch.globalMatch(output); it.hasNext();) {
        const auto m = it.next();
        if (!network.match(m.captured(2)).hasMatch())
            return false;
        unreachable << m.captured(1);
        ++failed;
    }
    // ...unless that same source (never another one on its host: review of #52) also answered a portal's page or failed on the network: a source with
    // only Release and Release.gpg gets the portal's HTML checked as a signature (review of
    // lab/roninhub-audit8)
    for (auto it = signature.globalMatch(output); it.hasNext();) {
        const QString base = normalised(it.next().captured(1)) + QLatin1Char('/');
        if (std::none_of(unreachable.cbegin(), unreachable.cend(), [&](const QString &url) { return url.startsWith(base); }))
            return false;
    }
    return failed > 0;
}

bool folderFull(const QStringList &dirs)
{
    return std::any_of(dirs.begin(), dirs.end(), [](const QString &dir) {
        const qint64 room = QStorageInfo(dir).bytesAvailable();
        return room >= 0 && room < 4 * 1024 * 1024;
    });
}
