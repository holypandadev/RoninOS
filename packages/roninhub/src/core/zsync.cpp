#include "zsync.h"

#include <QCryptographicHash>
#include <QHash>

#include <cstring>

bool ZsyncControl::valid() const
{
    // the size and block size are capped first, so the block count and offsets can't overflow
    if (!header.valid() || header.length <= 0 || header.length > maxLength || blocksize < 512 || blocksize > maxBlocksize
        || (blocksize & (blocksize - 1)) != 0)
        return false;
    const qint64 count = (header.length + blocksize - 1) / blocksize;  // at most 2^25 with the caps
    return rsumBytes >= 1 && rsumBytes <= 4 && checksumBytes >= 3 && checksumBytes <= 16 && seqMatches >= 1 && seqMatches <= 2
           && sums.size() == count * (rsumBytes + checksumBytes);
}

ZsyncControl parseZsyncControl(const QByteArray &data)
{
    ZsyncControl c;
    const qsizetype end = data.indexOf("\n\n");
    if (end < 0)
        return c;
    c.header = parseZsyncHeader(data.left(end + 1));
    for (const QByteArray &raw : data.left(end).split('\n')) {
        const qsizetype colon = raw.indexOf(':');
        if (colon < 0)
            continue;
        const QByteArray key = raw.left(colon).trimmed(), value = raw.mid(colon + 1).trimmed();
        if (key == "Blocksize")
            c.blocksize = value.toInt();
        else if (key == "Hash-Lengths") {
            const QList<QByteArray> f = value.split(',');
            if (f.size() == 3) {
                c.seqMatches = f[0].toInt();
                c.rsumBytes = f[1].toInt();
                c.checksumBytes = f[2].toInt();
            }
        }
    }
    c.sums = data.mid(end + 2);
    return c;
}

namespace {
struct Rsum {
    quint16 a = 0, b = 0;
};
Rsum rsum(const uchar *d, int len)
{
    Rsum r;
    for (int i = 0; i < len; ++i) {
        r.a += d[i];
        r.b += r.a;
    }
    return r;
}
// The stored form keeps the last rsumBytes of a(2) b(2), big-endian.
quint32 key(Rsum r, int rsumBytes)
{
    const quint32 full = (quint32(r.a) << 16) | r.b;
    return rsumBytes >= 4 ? full : full & ((1u << (8 * rsumBytes)) - 1);
}
} // namespace

QByteArray zsyncRsum(const char *data, int len)
{
    const Rsum r = rsum(reinterpret_cast<const uchar *>(data), len);
    const char out[4] = {char(r.a >> 8), char(r.a), char(r.b >> 8), char(r.b)};
    return QByteArray(out, 4);
}

// zsync's way: with seqMatches 2 (what zsyncmake picks for most files) the stored weak sums are
// short, so a block only counts when the block after it matches too.
QVector<qint64> zsyncMatch(const ZsyncControl &c, const char *oldData, qint64 oldSize)
{
    const int n = c.blocks();
    QVector<qint64> from(n, -1);
    const int bs = c.blocksize, entry = c.rsumBytes + c.checksumBytes;
    const int seq = c.seqMatches >= 2 && n >= 2 ? 2 : 1;
    if (!c.valid() || !oldData || oldSize < qint64(seq) * bs)
        return from;
    auto stored = [&](int i) {
        quint64 k = 0;
        for (int j = 0; j < c.rsumBytes; ++j)
            k = (k << 8) | uchar(c.sums.at(qsizetype(i) * entry + j));
        return k;
    };
    auto same = [&](const QByteArray &md4, int i) {
        return std::memcmp(md4.constData(), c.sums.constData() + qsizetype(i) * entry + c.rsumBytes, size_t(c.checksumBytes)) == 0;
    };
    const int shift = 8 * c.rsumBytes;
    QMultiHash<quint64, int> table;
    table.reserve(n);
    for (int i = 0; i + seq <= n; ++i)
        table.insert(seq == 2 ? (stored(i) << shift) | stored(i + 1) : stored(i), i);

    const auto *d = reinterpret_cast<const uchar *>(oldData);
    const qint64 span = qint64(seq) * bs;
    Rsum r1, r2;
    auto reset = [&](qint64 pos) {
        r1 = rsum(d + pos, bs);
        if (seq == 2)
            r2 = rsum(d + pos + bs, bs);
    };
    auto roll = [&](Rsum &r, qint64 start) {
        const uchar out = d[start], in = d[start + bs];
        r.a = quint16(r.a - out + in);
        r.b = quint16(r.b - quint16(bs * out) + r.a);
    };
    int left = n;
    reset(0);
    for (qint64 pos = 0; pos + span <= oldSize && left > 0;) {
        const quint64 k = seq == 2 ? (quint64(key(r1, c.rsumBytes)) << shift) | key(r2, c.rsumBytes) : key(r1, c.rsumBytes);
        bool matched = false;
        const auto range = table.equal_range(k);
        if (range.first != range.second) {
            const QByteArray md1 = QCryptographicHash::hash(QByteArrayView(oldData + pos, bs), QCryptographicHash::Md4).left(c.checksumBytes);
            const QByteArray md2 = seq == 2 ? QCryptographicHash::hash(QByteArrayView(oldData + pos + bs, bs), QCryptographicHash::Md4).left(c.checksumBytes)
                                            : QByteArray();
            for (auto it = range.first; it != range.second; ++it) {
                const int i = it.value();
                if (!same(md1, i) || (seq == 2 && !same(md2, i + 1)))
                    continue;
                for (int s = 0; s < seq; ++s)
                    if (from[i + s] < 0) {
                        from[i + s] = pos + qint64(s) * bs;
                        --left;
                    }
                matched = true;  // the same blocks may appear more than once in the new file: keep going
            }
        }
        if (matched && pos + bs + span <= oldSize) {
            pos += bs;  // what follows a match most likely matches too
            reset(pos);
            continue;
        }
        if (pos + span >= oldSize)
            break;
        roll(r1, pos);
        if (seq == 2)
            roll(r2, pos + bs);
        ++pos;
    }
    return from;
}

QList<QPair<qint64, qint64>> zsyncMissing(const ZsyncControl &c, const QVector<qint64> &from)
{
    QList<QPair<qint64, qint64>> out;
    const qint64 length = c.header.length, bs = c.blocksize;
    for (int i = 0; i < c.blocks(); ++i) {
        if (i < from.size() && from[i] >= 0)
            continue;
        const qint64 first = i * bs, last = qMin(length, first + bs) - 1;
        if (!out.isEmpty() && out.last().second + 1 == first)
            out.last().second = last;
        else
            out << qMakePair(first, last);
    }
    return out;
}
