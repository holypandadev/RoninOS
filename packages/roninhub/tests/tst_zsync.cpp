#include <QCryptographicHash>
#include <QtTest>

#include "zsync.h"

namespace {
// A .zsync control file as zsyncmake writes one (single-block matching: Hash-Lengths 1,4,16).
QByteArray control(const QByteArray &file, int bs, const QString &rsumChecksum = QStringLiteral("1,4,16"))
{
    const QStringList hl = rsumChecksum.split(QLatin1Char(','));
    const int rb = hl[1].toInt(), cb = hl[2].toInt();
    QByteArray out = "zsync: 0.6.2\nFilename: new\nBlocksize: " + QByteArray::number(bs) + "\nLength: " + QByteArray::number(file.size())
                     + "\nHash-Lengths: " + rsumChecksum.toLatin1() + "\nURL: new\nSHA-1: "
                     + QCryptographicHash::hash(file, QCryptographicHash::Sha1).toHex() + "\n\n";
    for (qint64 off = 0; off < file.size(); off += bs) {
        QByteArray block = file.mid(off, bs);
        block.resize(bs, '\0');
        out += zsyncRsum(block.constData(), bs).right(rb);
        out += QCryptographicHash::hash(block, QCryptographicHash::Md4).left(cb);
    }
    return out;
}
QByteArray random(int n, quint32 seed)
{
    QByteArray b(n, Qt::Uninitialized);
    for (int i = 0; i < n; ++i) {
        seed = seed * 1103515245u + 12345u;
        b[i] = char(seed >> 16);
    }
    return b;
}
} // namespace

class TstZsync : public QObject
{
    Q_OBJECT
private slots:
    void rsum_is_zsyncs_weak_checksum()
    {
        // a = sum of bytes, b = sum of the running a: for "abc" a = 294, b = 97 + 195 + 294 = 586
        QCOMPARE(zsyncRsum("abc", 3).toHex(), QByteArray("0126024a"));
    }

    void control_file_is_parsed()
    {
        const QByteArray file = random(10000, 1);
        const ZsyncControl c = parseZsyncControl(control(file, 2048, "2,3,5"));
        QVERIFY(c.valid());
        QCOMPARE(c.blocksize, 2048);
        QCOMPARE(c.blocks(), 5);
        QCOMPARE(c.seqMatches, 2);
        QCOMPARE(c.rsumBytes, 3);
        QCOMPARE(c.checksumBytes, 5);
        QCOMPARE(c.sums.size(), 5 * 8);
        QVERIFY(!parseZsyncControl(control(file, 2048).chopped(3)).valid());  // block sums cut off
        QVERIFY(!parseZsyncControl("<html>404</html>").valid());
    }

    // A wrong or tampered control file must not make RoninHub write terabytes or overflow.
    void oversized_control_files_are_refused()
    {
        const QByteArray head = "zsync: 0.6.2\nFilename: x.AppImage\nMTime: Tue, 08 Dec 2026 10:00:00 +0000\nHash-Lengths: 1,4,16\n"
                                "URL: x.AppImage\nSHA-1: " + QByteArray(40, 'a') + "\n";
        // 8 TiB in 2 KiB blocks: 2^32 blocks, which an int count wraps to 0
        QVERIFY(!parseZsyncControl(head + "Blocksize: 2048\nLength: 8796093022208\n\n").valid());
        // 16 MiB blocks: block size times block number overflows an int
        QVERIFY(!parseZsyncControl(head + "Blocksize: 16777216\nLength: 16777216\n\n" + QByteArray(20, '\0')).valid());
    }

    void unchanged_blocks_come_from_the_old_file_even_when_moved_data()
    {
        QTest::addColumn<QString>("hashLengths");
        QTest::newRow("single blocks, long sums") << QStringLiteral("1,4,16");
        QTest::newRow("pairs of blocks, short sums (zsyncmake's usual)") << QStringLiteral("2,2,5");
    }
    void unchanged_blocks_come_from_the_old_file_even_when_moved()
    {
        QFETCH(QString, hashLengths);
        const int bs = 1024;
        const QByteArray a = random(8 * bs, 2), b = random(8 * bs, 3);
        const QByteArray old = a + b;
        // new: 100 inserted bytes, then a, one changed block, then the rest of b
        QByteArray changed = b;
        changed[3 * bs + 5] = char(changed[3 * bs + 5] ^ 0x55);
        const QByteArray fresh = random(100, 4) + a + changed;
        const ZsyncControl c = parseZsyncControl(control(fresh, bs, hashLengths));
        QVERIFY(c.valid());
        const QVector<qint64> from = zsyncMatch(c, old.constData(), old.size());
        QCOMPARE(from.size(), c.blocks());
        // blocks of the new file are not aligned with a any more after 100 bytes: those are found at shifted offsets
        int found = 0;
        for (int i = 0; i < from.size(); ++i)
            if (from[i] >= 0) {
                ++found;
                QCOMPARE(old.mid(from[i], bs), fresh.mid(qint64(i) * bs, bs));
            }
        QVERIFY2(found >= 12, qPrintable(QString::number(found)));
        const auto missing = zsyncMissing(c, from);
        qint64 bytes = 0;
        for (const auto &r : missing) {
            QVERIFY(r.first <= r.second);
            QVERIFY(r.second < fresh.size());
            bytes += r.second - r.first + 1;
        }
        QVERIFY(bytes < fresh.size() / 3);
        // and every byte of the new file is either found or downloaded
        QByteArray rebuilt(fresh.size(), '\0');
        for (int i = 0; i < from.size(); ++i)
            if (from[i] >= 0)
                rebuilt.replace(qint64(i) * bs, qMin<qint64>(bs, fresh.size() - qint64(i) * bs), old.mid(from[i], bs).left(fresh.size() - qint64(i) * bs));
        for (const auto &r : missing)
            rebuilt.replace(r.first, r.second - r.first + 1, fresh.mid(r.first, r.second - r.first + 1));
        QCOMPARE(rebuilt, fresh);
    }

    void nothing_in_common_means_everything_is_downloaded()
    {
        const QByteArray fresh = random(5000, 5);
        const ZsyncControl c = parseZsyncControl(control(fresh, 1024));
        const QByteArray old = random(3000, 6);
        const auto missing = zsyncMissing(c, zsyncMatch(c, old.constData(), old.size()));
        QCOMPARE(missing.size(), 1);
        QCOMPARE(missing[0], qMakePair(qint64(0), qint64(4999)));
        QVERIFY(zsyncMissing(c, zsyncMatch(c, nullptr, 0)).size() == 1);  // no old file at all
    }
};

QTEST_GUILESS_MAIN(TstZsync)
#include "tst_zsync.moc"
