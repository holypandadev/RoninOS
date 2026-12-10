#pragma once
#include <QAbstractListModel>
#include <QStringList>

// Rows of apps (Discover, search, Library) or updates, as QML lists show them.
class AppListModel : public QAbstractListModel
{
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
public:
    enum Role {
        AppIdRole = Qt::UserRole + 1,
        NameRole,
        SummaryRole,
        IconRole,
        InstalledRole,
        KindsRole,   // formats the app exists in: "flatpak", "deb"
        KindRole,    // the row's own format (Library, Updates)
        VersionRole,
        DetailRole,  // second line in Library/Updates
        SizeRole,
        StatusRole,  // "", "waiting", "running", "staged"
        PercentRole,
        AddonRole,
        GroupRole,   // Updates: "system" (at restart) or "apps" (right away)
    };
    struct Row {
        QString appId, name, summary, icon;
        bool installed = false;
        QStringList kinds;
        QString kind, version, detail;
        qint64 size = 0;
        QString status;
        int percent = 0;
        bool addon = false;
        QString group;
    };

    using QAbstractListModel::QAbstractListModel;
    int rowCount(const QModelIndex &parent = {}) const override { return parent.isValid() ? 0 : int(m_rows.size()); }
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    void setRows(const QList<Row> &rows);
    const QList<Row> &rows() const { return m_rows; }
    void setJob(const QString &appId, const QString &status, int percent);

signals:
    void countChanged();

private:
    QList<Row> m_rows;
};
