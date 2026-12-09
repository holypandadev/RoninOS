#pragma once
#include <QByteArray>
#include <QList>
#include <QPair>
#include <QString>
#include <QVector>

#include "localfile.h"

// A small zsync client (https://zsync.moria.org.uk/): with the .zsync control file of a new
// version, find which blocks of it the old file already has, so only the rest is downloaded.
// Debian's zsync 0.6.2 can't fetch over HTTPS, which is how AppImages publish their updates.
// Whatever this finds, the result is only kept when its SHA-1 matches the control file's.

struct ZsyncControl {
    ZsyncHeader header;
    int blocksize = 0;
    int seqMatches = 1, rsumBytes = 4, checksumBytes = 16;
    QByteArray sums;  // per block: rsumBytes then checksumBytes
    static constexpr qint64 maxLength = qint64(16) << 30;  // 16 GiB: no AppImage is bigger
    static constexpr int maxBlocksize = 1 << 20;
    // only meaningful when valid(): then it fits an int
    int blocks() const { return blocksize > 0 ? int((header.length + blocksize - 1) / blocksize) : 0; }
    bool valid() const;
};
ZsyncControl parseZsyncControl(const QByteArray &data);

// zsync's weak checksum of one block, as the 4 bytes it writes (a then b, big-endian).
QByteArray zsyncRsum(const char *data, int len);

// For each block of the new file: its offset in the old file, or -1 when it must be downloaded.
QVector<qint64> zsyncMatch(const ZsyncControl &control, const char *old, qint64 oldSize);

// The byte ranges [first, last] of the new file to download, merged, for the blocks marked -1.
QList<QPair<qint64, qint64>> zsyncMissing(const ZsyncControl &control, const QVector<qint64> &from);
