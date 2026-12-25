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
        StatusRole,  // "", "waiting", "running", "staged", "updated" (Updates, until the next list)
        PercentRole,
        AddonRole,
        GroupRole,   // Updates: "system" (at restart) or "apps" (right away)
        KeyRole,     // Updates: "<kind>:<id>", unique across formats
        SelectedRole,  // Updates: chosen to install
        NewsRole,      // Updates: what is new in it (safe markup)
        AsksRole,      // Updates: permissions it has and the installed version hasn't
        RemovableRole, // Library: false for a package that is part of RoninOS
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
        QString key;     // Updates: "<kind>:<id>"
        QString jobKey;  // the job whose progress the row shows; empty: its appId
        bool selected = false;
        bool removable = true;
        QString news;
        QStringList asks;
        bool operator==(const Row &) const = default;
        // The same line of the list, whatever it says now.
        bool sameItem(const Row &o) const { return appId == o.appId && kind == o.kind && key == o.key; }
    };

    using QAbstractListModel::QAbstractListModel;
    int rowCount(const QModelIndex &parent = {}) const override { return parent.isValid() ? 0 : int(m_rows.size()); }
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;

    // Changes the rows in place when the list stays or a few rows come or go: a view keeps its place
    // and its items. Another list (a category, a search) starts from the top.
    void setRows(const QList<Row> &rows);
    const QList<Row> &rows() const { return m_rows; }
    void setJob(const QString &appId, const QString &status, int percent);
    void setSelected(const QString &key, bool selected);

signals:
    void countChanged();

private:
    QList<Row> m_rows;
};
