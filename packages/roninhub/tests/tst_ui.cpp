#include <QQmlApplicationEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QtQml/qqmlextensionplugin.h>
#include <QtTest>

#include "fakes.h"
#include "hub.h"
#include "register.h"

Q_IMPORT_QML_PLUGIN(RoninHubPlugin)

// Loads the real window over a Hub with fake backends and checks what each page shows.
class TstUi : public QObject
{
    Q_OBJECT
    Hub *hub = nullptr;
    QQmlApplicationEngine *engine = nullptr;
    QQuickWindow *window = nullptr;

    void open(bool emptyCatalogue)
    {
        hub = new Hub(new FakeFlatpak, new FakeDebs, [emptyCatalogue](Catalog &c) {
            return emptyCatalogue ? c.load({}, {}) : c.load({FIXTURES "/catalog/flatpak"}, {FIXTURES "/catalog/roninos"});
        });
        registerHub(hub);
        engine = new QQmlApplicationEngine;
        engine->loadFromModule("RoninHub", "Main");
        QVERIFY(!engine->rootObjects().isEmpty());
        window = qobject_cast<QQuickWindow *>(engine->rootObjects().constFirst());
        QVERIFY(window);
        hub->load();
        QCoreApplication::processEvents();
    }
    // Every item in the visual tree (Repeater and view delegates included).
    QList<QQuickItem *> items() const
    {
        QList<QQuickItem *> out, todo{window->contentItem()};
        while (!todo.isEmpty()) {
            QQuickItem *i = todo.takeLast();
            out << i;
            todo << i->childItems();
        }
        return out;
    }
    QQuickItem *find(const QString &name) const
    {
        for (QQuickItem *i : items())
            if (i->objectName() == name)
                return i;
        return nullptr;
    }
    void showApp(const QString &id)
    {
        window->setProperty("currentApp", id);
        window->setProperty("page", QStringLiteral("app"));
        QCoreApplication::processEvents();
    }
    static bool shown(QQuickItem *item)
    {
        for (QQuickItem *i = item; i; i = i->parentItem())
            if (!i->isVisible())
                return false;
        return item != nullptr;
    }
    QStringList visibleTexts() const
    {
        QStringList out;
        for (QQuickItem *item : items()) {
            const QVariant text = item->property("text");
            const QVariant placeholder = item->property("placeholderText");
            if (text.isValid())
                out << text.toString();
            if (placeholder.isValid())
                out << placeholder.toString();
        }
        return out;
    }

private slots:
    void cleanup()
    {
        delete engine;
        delete hub;
        engine = nullptr;
        hub = nullptr;
    }

    void discover_shows_an_empty_state_when_the_catalogue_is_empty()
    {
        open(true);
        QVERIFY(shown(find("emptyState")));
        QVERIFY(visibleTexts().contains("Can't load apps right now."));
        QVERIFY(shown(find("tryAgain")));
        QCOMPARE(find("tryAgain")->property("text").toString(), QStringLiteral("Try again"));
    }

    void package_type_card_only_for_two_formats()
    {
        open(false);
        showApp("org.blender.Blender");  // Flatpak and .deb
        QVERIFY(shown(find("packageTypeCard")));
        showApp("net.imput.helium");  // .deb only
        QVERIFY(!shown(find("packageTypeCard")));
    }

    void flatpak_option_checked_by_default()
    {
        open(false);
        showApp("org.blender.Blender");
        QQuickItem *flatpak = find("option-flatpak");
        QQuickItem *deb = find("option-deb");
        QVERIFY(flatpak && deb);
        QCOMPARE(flatpak->property("checked").toBool(), true);
        QCOMPARE(deb->property("checked").toBool(), false);
    }

    void no_flathub_text_anywhere()
    {
        open(false);
        for (const char *page : {"discover", "library", "updates"}) {
            window->setProperty("page", QString::fromLatin1(page));
            QCoreApplication::processEvents();
            for (const QString &t : visibleTexts())
                QVERIFY2(!t.contains("Flathub", Qt::CaseInsensitive), qPrintable(QStringLiteral("%1: %2").arg(page, t)));
        }
        showApp("org.blender.Blender");
        for (const QString &t : visibleTexts())
            QVERIFY2(!t.contains("Flathub", Qt::CaseInsensitive), qPrintable(t));
    }
};

QTEST_MAIN(TstUi)
#include "tst_ui.moc"
