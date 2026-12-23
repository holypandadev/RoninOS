#include "filewatch.h"

#include <QFileInfo>
#include <QFileSystemWatcher>

FileWatch::FileWatch(const QString &root, const QStringList &files, QObject *parent)
    : QObject(parent), m_root(root), m_files(files), m_watch(new QFileSystemWatcher(this))
{
    arm();
    auto follow = [this] {
        arm();
        emit changed();
    };
    connect(m_watch, &QFileSystemWatcher::directoryChanged, this, follow);
    connect(m_watch, &QFileSystemWatcher::fileChanged, this, follow);
}

void FileWatch::arm()
{
    for (const QString &file : std::as_const(m_files)) {
        for (QString dir = QFileInfo(file).path(); dir.startsWith(m_root); dir = QFileInfo(dir).path()) {
            if (QFileInfo(dir).isDir()) {
                if (!m_watch->directories().contains(dir))
                    m_watch->addPath(dir);
                break;
            }
            if (dir == m_root)
                break;
        }
        if (QFileInfo::exists(file) && !m_watch->files().contains(file))
            m_watch->addPath(file);
    }
}
