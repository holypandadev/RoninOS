#include "localfile.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QUrl>
#include <QtEndian>

QString appImageUpdateInfo(const QByteArray &elf)
{
    if (elf.size() < 64 || !elf.startsWith("\x7f" "ELF"))
        return {};
    const bool is64 = elf.at(4) == 2;
    const bool little = elf.at(5) == 1;
    const auto *d = reinterpret_cast<const uchar *>(elf.constData());
    const qint64 n = elf.size();
    auto u16 = [&](qint64 off) -> quint64 { return off + 2 > n ? 0 : (little ? qFromLittleEndian<quint16>(d + off) : qFromBigEndian<quint16>(d + off)); };
    auto u32 = [&](qint64 off) -> quint64 { return off + 4 > n ? 0 : (little ? qFromLittleEndian<quint32>(d + off) : qFromBigEndian<quint32>(d + off)); };
    auto u64 = [&](qint64 off) -> quint64 { return off + 8 > n ? 0 : (little ? qFromLittleEndian<quint64>(d + off) : qFromBigEndian<quint64>(d + off)); };
    auto word = [&](qint64 off) { return is64 ? u64(off) : u32(off); };
    const quint64 shoff = word(is64 ? 0x28 : 0x20);
    const quint64 entsize = u16(is64 ? 0x3A : 0x2E);
    const quint64 shnum = u16(is64 ? 0x3C : 0x30);
    const quint64 strndx = u16(is64 ? 0x3E : 0x32);
    // every sum below is checked against the file's size first, so nothing can wrap round
    const quint64 total = quint64(n);
    auto fits = [total](quint64 off, quint64 len) { return off <= total && len <= total - off; };
    if (shnum == 0 || entsize < (is64 ? 64u : 40u) || strndx >= shnum || entsize * shnum > total || !fits(shoff, entsize * shnum))
        return {};
    auto section = [&](quint64 i, quint64 *offset, quint64 *size) {
        const qint64 h = qint64(shoff + i * entsize);
        *offset = word(h + (is64 ? 24 : 16));
        *size = word(h + (is64 ? 32 : 20));
        return quint32(u32(h));
    };
    quint64 strOff = 0, strSize = 0;
    section(strndx, &strOff, &strSize);
    if (!fits(strOff, strSize))
        return {};
    static const QByteArray wanted(".upd_info", 10);  // with its terminating NUL
    for (quint64 i = 0; i < shnum; ++i) {
        quint64 off = 0, len = 0;
        const quint32 name = section(i, &off, &len);
        if (name >= strSize || !fits(off, len) || strSize - name < quint64(wanted.size()))
            continue;
        if (QByteArrayView(elf.constData() + strOff + name, wanted.size()) != wanted)
            continue;
        QByteArray text = elf.mid(qsizetype(off), qsizetype(len));
        const qsizetype nul = text.indexOf('\0');
        if (nul >= 0)
            text.truncate(nul);
        return QString::fromUtf8(text).trimmed();
    }
    return {};
}

bool updateUrlAllowed(const QUrl &url)
{
    if (!url.isValid() || url.host().isEmpty())
        return false;
    if (url.scheme() == QLatin1String("https"))
        return true;
    // Over plain http anyone on the network could swap the file and its checksum together; only
    // this machine itself (as the tests' servers are) is trusted that way.
    const QString host = url.host();
    return url.scheme() == QLatin1String("http")
           && (host == QLatin1String("localhost") || host == QLatin1String("::1") || QRegularExpression(QStringLiteral("^127(\\.\\d{1,3}){3}$")).match(host).hasMatch());
}

UpdateSource parseUpdateInfo(const QString &info)
{
    UpdateSource u;
    if (info.isEmpty())
        return u;
    const QStringList f = info.split(QLatin1Char('|'));
    u.kind = UpdateSource::Unsupported;
    if (f.value(0) == QLatin1String("zsync") && f.size() == 2 && updateUrlAllowed(QUrl(f[1]))) {
        u.kind = UpdateSource::Zsync;
        u.url = f[1];
    } else if (f.value(0) == QLatin1String("gh-releases-zsync") && f.size() == 5 && !f[1].isEmpty() && !f[2].isEmpty()) {
        u.kind = UpdateSource::GitHubZsync;
        u.owner = f[1];
        u.repo = f[2];
        u.tag = f[3];
        u.glob = f[4];
    }
    return u;
}

ZsyncHeader parseZsyncHeader(const QByteArray &data)
{
    ZsyncHeader h;
    for (const QByteArray &raw : data.left(4096).split('\n')) {
        const QString line = QString::fromUtf8(raw).trimmed();
        if (line.isEmpty())
            break;  // the block checksums follow
        const QString key = line.section(QLatin1Char(':'), 0, 0);
        const QString value = line.section(QLatin1Char(':'), 1).trimmed();
        if (key == QLatin1String("Filename"))
            h.filename = value;
        else if (key == QLatin1String("URL"))
            h.url = value;
        else if (key == QLatin1String("SHA-1"))
            h.sha1 = value.toLower();
        else if (key == QLatin1String("Length"))
            h.length = value.toLongLong();
    }
    static const QRegularExpression hex(QStringLiteral("\\A[0-9a-f]{40}\\z"));
    if (!hex.match(h.sha1).hasMatch())
        h.sha1.clear();
    return h;
}

QString releaseAssetUrl(const QByteArray &releaseJson, const QString &glob)
{
    const QRegularExpression match(QRegularExpression::wildcardToRegularExpression(glob, QRegularExpression::UnanchoredWildcardConversion)
                                   .prepend(QLatin1Char('^')).append(QLatin1Char('$')));
    for (const auto &a : QJsonDocument::fromJson(releaseJson).object().value(QStringLiteral("assets")).toArray()) {
        const QJsonObject o = a.toObject();
        if (match.match(o.value(QStringLiteral("name")).toString()).hasMatch())
            return o.value(QStringLiteral("browser_download_url")).toString();
    }
    return {};
}
