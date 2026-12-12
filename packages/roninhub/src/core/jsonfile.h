#pragma once
#include <QJsonObject>
#include <QJsonValue>
#include <QStringList>
#include <optional>

// JSON settings files (Dux Shell's settings.json, session.json).
QJsonObject readJsonObject(const QString &path);
// For a read before a write: empty when the file is missing, nothing when it is there but not
// a JSON object (the user broke it by hand; writing would replace all of it).
std::optional<QJsonObject> readJsonObjectToChange(const QString &path);
bool writeJsonObject(const QString &path, const QJsonObject &o);  // atomic

// A path such as "barConfigs/default/position": inside an array a segment names the element
// whose "id" equals it. Undefined when missing.
QJsonValue jsonValueAt(const QJsonValue &node, QStringList path);
// `node` with the value at `path` replaced; missing objects and array elements are created.
QJsonValue withJsonValue(const QJsonValue &node, QStringList path, const QJsonValue &value);
// Whether `have` is what a look set as `want`: null means missing; an object may have more keys
// (Dux Shell adds its own defaults); anything else is equal.
bool jsonMatches(const QJsonValue &have, const QJsonValue &want);
