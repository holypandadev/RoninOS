// Synchronizer for Qt 6.8, written for RoninOS (Qt.labs.synchronizer is new in Qt 6.10).
// "Synchronizer on prop { property alias source: other.prop }" keeps prop and every property
// declared on the Synchronizer equal: it starts from the declared properties' value, then copies
// whichever side changes to the others.
#pragma once
#include <QObject>
#include <QQmlParserStatus>
#include <QQmlProperty>
#include <QQmlPropertyValueSource>
#include <QList>
#include <qqmlintegration.h>

class Synchronizer : public QObject, public QQmlPropertyValueSource, public QQmlParserStatus
{
    Q_OBJECT
    Q_INTERFACES(QQmlPropertyValueSource QQmlParserStatus)
    QML_ELEMENT

public:
    explicit Synchronizer(QObject *parent = nullptr) : QObject(parent) {}
    void setTarget(const QQmlProperty &property) override { m_target = property; }
    void classBegin() override {}
    void componentComplete() override;

private slots:
    void targetChanged();
    void declaredChanged();

private:
    void copyFrom(const QQmlProperty &from);

    QQmlProperty m_target;
    QList<QQmlProperty> m_declared;
    bool m_copying = false;
};
