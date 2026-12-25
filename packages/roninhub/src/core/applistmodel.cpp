#include "applistmodel.h"

QVariant AppListModel::data(const QModelIndex &index, int role) const
{
    if (!index.isValid() || index.row() >= m_rows.size())
        return {};
    const Row &r = m_rows.at(index.row());
    switch (role) {
    case Qt::DisplayRole:
    case NameRole: return r.name;
    case AppIdRole: return r.appId;
    case SummaryRole: return r.summary;
    case IconRole: return r.icon;
    case InstalledRole: return r.installed;
    case KindsRole: return r.kinds;
    case KindRole: return r.kind;
    case VersionRole: return r.version;
    case DetailRole: return r.detail;
    case SizeRole: return r.size;
    case StatusRole: return r.status;
    case PercentRole: return r.percent;
    case AddonRole: return r.addon;
    case GroupRole: return r.group;
    case KeyRole: return r.key;
    case SelectedRole: return r.selected;
    case NewsRole: return r.news;
    case AsksRole: return r.asks;
    case RemovableRole: return r.removable;
    }
    return {};
}

QHash<int, QByteArray> AppListModel::roleNames() const
{
    return {{AppIdRole, "appId"}, {NameRole, "name"}, {SummaryRole, "summary"}, {IconRole, "icon"}, {InstalledRole, "installed"},
            {KindsRole, "kinds"}, {KindRole, "kind"}, {VersionRole, "version"}, {DetailRole, "detail"}, {SizeRole, "size"},
            {StatusRole, "status"}, {PercentRole, "percent"}, {AddonRole, "addon"}, {GroupRole, "group"},
            {KeyRole, "key"}, {SelectedRole, "selected"}, {RemovableRole, "removable"},
            {NewsRole, "news"}, {AsksRole, "asks"}};
}

void AppListModel::setRows(const QList<Row> &rows)
{
    constexpr qsizetype few = 3;
    const qsizetype before = m_rows.size(), after = rows.size(), shorter = qMin(before, after);
    qsizetype head = 0, tail = 0;
    while (head < shorter && m_rows.at(head).sameItem(rows.at(head)))
        ++head;
    while (tail < shorter - head && m_rows.at(before - 1 - tail).sameItem(rows.at(after - 1 - tail)))
        ++tail;
    const qsizetype gone = before - head - tail, come = after - head - tail;
    if (gone > few || come > few || head + tail == 0) {
        if (before == 0 && after == 0)
            return;
        beginResetModel();
        m_rows = rows;
        endResetModel();
    } else {
        if (gone) {
            beginRemoveRows({}, int(head), int(head + gone - 1));
            m_rows.remove(head, gone);
            endRemoveRows();
        }
        if (come) {
            beginInsertRows({}, int(head), int(head + come - 1));
            for (qsizetype i = 0; i < come; ++i)
                m_rows.insert(head + i, rows.at(head + i));
            endInsertRows();
        }
        for (qsizetype i = 0; i < after; ++i)
            if (!(m_rows.at(i) == rows.at(i))) {
                m_rows[i] = rows.at(i);
                emit dataChanged(index(int(i)), index(int(i)));
            }
    }
    if (before != after)
        emit countChanged();
}

void AppListModel::setJob(const QString &appId, const QString &status, int percent)
{
    for (int i = 0; i < m_rows.size(); ++i)
        if ((m_rows[i].jobKey.isEmpty() ? m_rows[i].appId : m_rows[i].jobKey) == appId && (m_rows[i].status != status || m_rows[i].percent != percent)) {
            m_rows[i].status = status;
            m_rows[i].percent = percent;
            emit dataChanged(index(i), index(i), {StatusRole, PercentRole});
        }
}

void AppListModel::setSelected(const QString &key, bool selected)
{
    for (int i = 0; i < m_rows.size(); ++i)
        if (m_rows[i].key == key && m_rows[i].selected != selected) {
            m_rows[i].selected = selected;
            emit dataChanged(index(i), index(i), {SelectedRole});
        }
}
