#include "synchronizer.h"
#include <QMetaProperty>

void Synchronizer::componentComplete()
{
    const QMetaObject *mo = metaObject();
    for (int i = Synchronizer::staticMetaObject.propertyCount(); i < mo->propertyCount(); ++i) {
        QQmlProperty p(this, QString::fromLatin1(mo->property(i).name()));
        if (p.isValid() && p.isProperty())
            m_declared.append(p);
    }
    if (!m_target.isValid() || m_declared.isEmpty())
        return;
    m_target.connectNotifySignal(this, SLOT(targetChanged()));
    for (const QQmlProperty &p : std::as_const(m_declared))
        p.connectNotifySignal(this, SLOT(declaredChanged()));
    copyFrom(m_declared.first());
}

void Synchronizer::targetChanged()
{
    copyFrom(m_target);
}

void Synchronizer::declaredChanged()
{
    const int signal = senderSignalIndex();
    for (const QQmlProperty &p : std::as_const(m_declared)) {
        if (p.property().notifySignalIndex() == signal || m_declared.size() == 1) {
            copyFrom(p);
            return;
        }
    }
}

void Synchronizer::copyFrom(const QQmlProperty &from)
{
    if (m_copying)
        return;
    m_copying = true;
    const QVariant value = from.read();
    if (!(from == m_target) && m_target.read() != value)
        m_target.write(value);
    for (const QQmlProperty &p : std::as_const(m_declared))
        if (!(p == from) && p.read() != value)
            p.write(value);
    m_copying = false;
}
