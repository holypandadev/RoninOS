#include <QQmlApplicationEngine>
#include <QQuickWindow>
#include <QtQml/qqmlextensionplugin.h>
#include <QtTest>

Q_IMPORT_QML_PLUGIN(RoninHubPlugin)

class TstSmoke : public QObject
{
    Q_OBJECT
private slots:
    void main_window_loads()
    {
        QQmlApplicationEngine engine;
        engine.loadFromModule("RoninHub", "Main");
        QCOMPARE(engine.rootObjects().size(), 1);
        auto *w = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
        QVERIFY(w);
        QCOMPARE(w->title(), QStringLiteral("RoninHub"));
    }
};

QTEST_MAIN(TstSmoke)
#include "tst_smoke.moc"
