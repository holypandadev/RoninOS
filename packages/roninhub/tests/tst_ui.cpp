#include <QQmlComponent>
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
    FakeFiles *files = nullptr;
    FakeDebs *debs = nullptr;
    QQmlApplicationEngine *engine = nullptr;
    QQuickWindow *window = nullptr;

    void open(bool emptyCatalogue)
    {
        debs = new FakeDebs;
        hub = new Hub(new FakeFlatpak, debs, [emptyCatalogue](Catalog &c) {
            return emptyCatalogue ? c.load({}, {}) : c.load({FIXTURES "/catalog/flatpak"}, {FIXTURES "/catalog/roninos"});
        });
        files = new FakeFiles;
        hub->setFiles(files);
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
    void showFile(const QString &path, const FileInfo &info)
    {
        files->infos[path] = info;
        hub->openFile(path);
        window->setProperty("page", QStringLiteral("file"));
        QTRY_VERIFY(hub->file().value("state").toString() != QLatin1String("checking"));
        QCoreApplication::processEvents();
    }
    // Text of visible items only.
    QStringList shownTexts() const
    {
        QStringList out;
        for (QQuickItem *item : items())
            if (shown(item) && item->property("text").isValid())
                out << item->property("text").toString();
        return out;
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

    // The app page shows the app's screenshots: a big view and a thumbnail per screenshot;
    // a thumbnail picks what the big view shows. Apps without screenshots show no gallery.
    void app_page_shows_a_screenshot_gallery()
    {
        open(false);
        showApp("org.blender.Blender");
        QQuickItem *gallery = find("screenshotGallery");
        QVERIFY(gallery && shown(gallery));
        QQuickItem *stage = find("screenshotStage");
        QVERIFY(stage);
        QCOMPARE(stage->property("source").toUrl(), QUrl("https://dl.flathub.org/media/blender/image-1-1248x702.png"));
        QQuickItem *second = find("screenshotThumb1");
        QVERIFY(second && shown(second));
        QCOMPARE(second->property("source").toUrl(), QUrl("https://dl.flathub.org/media/blender/image-2_orig.png"));
        QVERIFY(QMetaObject::invokeMethod(second, "choose"));
        QTRY_COMPARE(stage->property("source").toUrl(), QUrl("https://dl.flathub.org/media/blender/image-2_orig.png"));
        showApp("org.kde.krita");
        QVERIFY(!shown(find("screenshotGallery")));
    }

    // Owner, 2026-12-10: app cards in Discover carry no Install button; the app page has it.
    void discover_cards_have_no_install_button()
    {
        open(false);
        window->setProperty("page", QStringLiteral("discover"));
        QCoreApplication::processEvents();
        QVERIFY(shownTexts().contains(QStringLiteral("Krita")));
        QVERIFY2(!shownTexts().contains(QStringLiteral("Install")), qPrintable(shownTexts().join(" | ")));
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
        FileInfo ref;
        ref.kind = FileKind::FlatpakRef;
        ref.name = "Example Game";
        ref.addsSource = true;
        showFile("/d/game.flatpakref", ref);
        for (const QString &t : visibleTexts())
            QVERIFY2(!t.contains("Flathub", Qt::CaseInsensitive), qPrintable(t));
    }

    void file_page_shows_warnings_and_password_note()
    {
        open(false);
        FileInfo steam;
        steam.kind = FileKind::Deb;
        steam.id = "steam-launcher";
        steam.name = "Steam";
        steam.version = "1:1.0.0.81";
        steam.publisher = "Valve Corporation";
        steam.pullsIn = {"libfoo1", "xterm"};
        steam.addsSource = true;
        showFile("/d/steam.deb", steam);
        const QStringList t = shownTexts();
        QVERIFY2(t.contains("Steam"), qPrintable(t.join(" | ")));
        QVERIFY(t.contains("This app doesn't come from RoninOS. Only install apps from sites you trust."));
        QVERIFY(t.contains("It also adds its own app source, so it will get updates from there."));
        QVERIFY(t.contains("Installing it asks for your password."));
        QVERIFY(t.contains("libfoo1, xterm"));
        QVERIFY(t.contains("Valve Corporation"));
        QVERIFY(shown(find("fileInstallButton")));
        QCOMPARE(find("fileInstallButton")->property("text").toString(), QStringLiteral("Install"));
        QVERIFY(!shown(find("fileError")));
    }

    void file_page_shows_permissions()
    {
        open(false);
        FileInfo game;
        game.kind = FileKind::FlatpakBundle;
        game.name = "Example Game";
        game.permissions = {"Use the internet", "Read and change your Downloads folder"};
        showFile("/d/game.flatpak", game);
        const QStringList t = shownTexts();
        QVERIFY2(t.contains("Use the internet"), qPrintable(t.join(" | ")));
        QVERIFY(t.contains("Read and change your Downloads folder"));
        QVERIFY(!t.contains("Installing it asks for your password."));
        FileInfo ai;
        ai.kind = FileKind::AppImage;
        ai.name = "Cool App";
        showFile("/d/Cool.AppImage", ai);
        QCOMPARE(find("fileInstallButton")->property("text").toString(), QStringLiteral("Add to my apps"));
        QVERIFY(shownTexts().contains("AppImages aren't sandboxed: it can read and change all your files."));
    }

    void bad_file_page_has_no_install()
    {
        open(false);
        FileInfo bad;
        bad.error = "This file isn't a valid package.";
        showFile("/d/notes.deb", bad);
        QVERIFY(shown(find("fileError")));
        QVERIFY(shownTexts().contains("This file isn't a valid package."));
        QVERIFY(!shown(find("fileInstallButton")));
    }

    void updates_page_says_which_sources_were_skipped()
    {
        open(false);
        debs->skipped = {{"/etc/apt/sources.list.d/steam-stable.list", "https://repo.steampowered.com/steam/", "its signature isn't valid"}};
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        QVERIFY(done.wait(5000));
        window->setProperty("page", QStringLiteral("updates"));
        QCoreApplication::processEvents();
        QVERIFY(shown(find("skippedSources")));
        QVERIFY(shownTexts().contains("Skipped updates from steam-stable (repo.steampowered.com): its signature isn't valid."));
    }

    void library_lists_app_sources_and_removes_one()
    {
        open(false);
        debs->sourcesList = {{"/etc/apt/sources.list.d/vscode.sources", "https://packages.microsoft.com/repos/code", {}}};
        hub->load();
        window->setProperty("page", QStringLiteral("library"));
        QCoreApplication::processEvents();
        QVERIFY(shown(find("filter-sources")));
        find("libraryPage")->setProperty("filter", QStringLiteral("sources"));
        QCoreApplication::processEvents();
        QVERIFY(shown(find("sourcesList")));
        QTRY_VERIFY(shownTexts().contains("vscode"));
        QVERIFY(shownTexts().contains("https://packages.microsoft.com/repos/code"));
        QQuickItem *remove = find("sourceRemove");
        QVERIFY(shown(remove));
        QMetaObject::invokeMethod(remove, "clicked");
        QCOMPARE(debs->calls, QStringList{"remove-source /etc/apt/sources.list.d/vscode.sources"});
    }

    void no_sources_filter_without_sources()
    {
        open(false);
        window->setProperty("page", QStringLiteral("library"));
        QCoreApplication::processEvents();
        QVERIFY(!shown(find("filter-sources")));
    }
    void this_pc_texts_stay_inside_the_card()
    {
        qputenv("RONINHUB_OS_RELEASE", FIXTURES "/os/long-os-release");
        open(false);
        qunsetenv("RONINHUB_OS_RELEASE");
        QQuickItem *card = find("thisPc");
        QVERIFY(shown(card));
        QList<QQuickItem *> todo{card};
        int texts = 0;
        while (!todo.isEmpty()) {
            QQuickItem *i = todo.takeLast();
            todo << i->childItems();
            if (!i->property("text").isValid() || !i->property("elide").isValid())
                continue;
            ++texts;
            const QRectF r = i->mapRectToItem(card, QRectF(0, 0, i->width(), i->height()));
            QVERIFY2(r.right() <= card->width() - 12, qPrintable(i->property("text").toString()));
        }
        QVERIFY(texts >= 3);
    }

    void pill_button_label_is_centred()
    {
        open(false);
        QQmlComponent c(engine);
        c.setData("import RoninHub\nPillButton { width: 200; kind: \"primary\"; text: \"Install\" }", QUrl());
        QScopedPointer<QObject> o(c.create());
        QVERIFY2(o, qPrintable(c.errorString()));
        auto *button = qobject_cast<QQuickItem *>(o.data());
        button->setParentItem(window->contentItem());
        QCoreApplication::processEvents();
        QQuickItem *label = nullptr;
        QList<QQuickItem *> todo{button};
        while (!todo.isEmpty() && !label) {
            QQuickItem *i = todo.takeLast();
            todo << i->childItems();
            if (i->property("text").toString() == "Install" && i != button)
                label = i;
        }
        QVERIFY(label);
        const QRectF r = label->mapRectToItem(button, QRectF(0, 0, label->implicitWidth(), label->height()));
        QVERIFY2(qAbs(r.center().x() - button->width() / 2) < 2, qPrintable(QString::number(r.center().x())));
    }
};

QTEST_MAIN(TstUi)
#include "tst_ui.moc"
