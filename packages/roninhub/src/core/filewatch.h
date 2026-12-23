#pragma once
#include <QObject>
#include <QStringList>

class QFileSystemWatcher;

// Tells when one of these files may have changed: written in place, replaced (written beside it and
// renamed), removed, or made later, its folders too. It never makes a folder just to watch it: the
// nearest one there, down from `root`, is watched until the file's own comes.
class FileWatch : public QObject
{
    Q_OBJECT
public:
    FileWatch(const QString &root, const QStringList &files, QObject *parent = nullptr);

signals:
    void changed();

private:
    void arm();

    QString m_root;
    QStringList m_files;
    QFileSystemWatcher *m_watch;
};
