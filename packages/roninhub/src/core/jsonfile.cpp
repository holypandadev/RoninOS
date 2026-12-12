#include "jsonfile.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QSaveFile>

QJsonObject readJsonObject(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly))
        return {};
    return QJsonDocument::fromJson(f.readAll()).object();
}

std::optional<QJsonObject> readJsonObjectToChange(const QString &path)
{
    QFile f(path);
    if (!f.exists())
        return QJsonObject{};
    if (!f.open(QIODevice::ReadOnly))
        return std::nullopt;
    QJsonParseError err{};
    const QJsonDocument doc = QJsonDocument::fromJson(f.readAll(), &err);
    if (err.error != QJsonParseError::NoError || !doc.isObject())
        return std::nullopt;
    return doc.object();
}

bool writeJsonObject(const QString &path, const QJsonObject &o)
{
    QDir().mkpath(QFileInfo(path).absolutePath());
    QSaveFile f(path);
    if (!f.open(QIODevice::WriteOnly))
        return false;
    f.write(QJsonDocument(o).toJson(QJsonDocument::Indented));
    return f.commit();
}

// A look key is a path: "barConfigs/default/position". Inside an array a segment names the
// element whose "id" equals it.
QJsonValue jsonValueAt(const QJsonValue &node, QStringList path)
{
    if (path.isEmpty())
        return node;
    const QString seg = path.takeFirst();
    if (node.isObject())
        return jsonValueAt(node.toObject().value(seg), path);
    if (node.isArray())
        for (const QJsonValue &v : node.toArray())
            if (v.toObject().value(QStringLiteral("id")).toString() == seg)
                return jsonValueAt(v, path);
    return QJsonValue::Undefined;
}

QJsonValue withJsonValue(const QJsonValue &node, QStringList path, const QJsonValue &value)
{
    if (path.isEmpty())
        return value;
    const QString seg = path.takeFirst();
    if (node.isArray()) {
        QJsonArray a = node.toArray();
        for (qsizetype i = 0; i < a.size(); ++i)
            if (a.at(i).toObject().value(QStringLiteral("id")).toString() == seg) {
                a.replace(i, withJsonValue(a.at(i), path, value));
                return a;
            }
        QJsonObject fresh{{QStringLiteral("id"), seg}};
        a.append(withJsonValue(fresh, path, value));
        return a;
    }
    QJsonObject o = node.toObject();
    if (path.isEmpty() && value.isNull()) {  // null: the key goes, and its owner uses its default
        o.remove(seg);
        return o;
    }
    QJsonValue child = o.value(seg);
    if (child.isUndefined() && !path.isEmpty())
        child = QJsonArray();  // a missing list of configs; elements are created by id
    o.insert(seg, withJsonValue(child, path, value));
    return o;
}

bool jsonMatches(const QJsonValue &have, const QJsonValue &want)
{
    if (want.isNull())
        return have.isUndefined() || have.isNull();
    if (want.isObject()) {
        if (!have.isObject())
            return false;
        const QJsonObject h = have.toObject(), w = want.toObject();
        for (auto it = w.begin(); it != w.end(); ++it)
            if (!jsonMatches(h.value(it.key()), it.value()))
                return false;
        return true;
    }
    return have == want;
}
