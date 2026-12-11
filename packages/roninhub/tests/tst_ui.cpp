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
    FakeFlatpak *fp = nullptr;
    QQmlApplicationEngine *engine = nullptr;
    QQuickWindow *window = nullptr;

    void open(bool emptyCatalogue, const QString &lspci = {})
    {
        debs = new FakeDebs;
        fp = new FakeFlatpak;
        hub = new Hub(fp, debs, [emptyCatalogue](Catalog &c) {
            return emptyCatalogue ? c.load({}, {}) : c.load({FIXTURES "/catalog/flatpak"}, {FIXTURES "/catalog/roninos"});
        });
        files = new FakeFiles;
        hub->setFiles(files);
        if (!lspci.isEmpty()) {
            auto *machine = new FakeMachine;
            machine->lspciText = lspci;
            hub->setMachine(machine);
        }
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

    QQuickItem *make(const QByteArray &qml)
    {
        QQmlComponent c(engine);
        c.setData("import QtQuick\nimport RoninHub\n" + qml, QUrl());
        auto *item = qobject_cast<QQuickItem *>(c.create());
        if (!item)
            qWarning() << c.errors();
        else
            item->setParentItem(window->contentItem());
        return item;
    }
    QQuickItem *findIn(QQuickItem *root, const QString &name) const
    {
        QList<QQuickItem *> todo{root};
        while (!todo.isEmpty()) {
            QQuickItem *i = todo.takeLast();
            if (i->objectName() == name)
                return i;
            todo << i->childItems();
        }
        return nullptr;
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
        int cards = 0;
        for (QQuickItem *card : items()) {
            if (card->objectName() != QLatin1String("appTile") || !shown(card))
                continue;
            ++cards;
            QList<QQuickItem *> todo{card};
            while (!todo.isEmpty()) {
                QQuickItem *i = todo.takeLast();
                todo << i->childItems();
                QVERIFY2(!(shown(i) && i->property("text").toString() == QLatin1String("Install")), qPrintable(card->property("name").toString()));
            }
        }
        QCOMPARE(cards, 3);
    }

    // Discover A (owner's pick, 2026-12-10): app cards are wide rows, three across at the default size.
    void discover_cards_are_wide_rows()
    {
        open(false);
        window->setProperty("page", QStringLiteral("discover"));
        QCoreApplication::processEvents();
        QQuickItem *grid = find("appGrid");
        QVERIFY(grid);
        const qreal w = grid->property("cellWidth").toReal(), h = grid->property("cellHeight").toReal();
        QVERIFY2(w > 2.5 * h && h <= 104, qPrintable(QStringLiteral("%1 x %2").arg(w).arg(h)));
        QCOMPARE(qRound(grid->width() / w), 3);
    }

    // Discover opens at its top: the header (title, featured app, categories) is not scrolled away
    // when it grows after the catalogue loads.
    void discover_opens_at_the_top()
    {
        open(false);
        window->setProperty("page", QStringLiteral("discover"));
        QCoreApplication::processEvents();
        QQuickItem *grid = find("appGrid");
        QVERIFY(grid);
        QTRY_COMPARE(grid->property("contentY").toReal(), grid->property("originY").toReal());
        // The featured banner can appear after the apps are laid out (here forced: the test catalogue is
        // too small for one); the header grows and the view must still start at its top.
        QQuickItem *hero = find("hero");
        QVERIFY(hero && !shown(hero));
        hero->setVisible(true);
        QCoreApplication::processEvents();
        QVERIFY(shown(hero));
        QTRY_COMPARE(grid->property("contentY").toReal(), grid->property("originY").toReal());
    }

    // Categories are tiles, four to a row, each with its own icon.
    void categories_are_tiles_four_to_a_row()
    {
        open(false);
        window->setProperty("page", QStringLiteral("discover"));
        QCoreApplication::processEvents();
        const QStringList names = QStringList{QStringLiteral("All")} + hub->categories();
        QVERIFY(names.size() >= 5);
        QList<QQuickItem *> tiles;
        for (const QString &n : names) {
            QQuickItem *t = find(QStringLiteral("category-") + n);
            QVERIFY2(t && shown(t), qPrintable(n));
            QVERIFY2(!t->property("iconName").toString().isEmpty(), qPrintable(n));
            tiles << t;
        }
        for (int i = 1; i < 4; ++i)
            QCOMPARE(tiles[i]->mapToScene({}).y(), tiles[0]->mapToScene({}).y());
        QVERIFY(tiles[4]->mapToScene({}).y() > tiles[0]->mapToScene({}).y());
        QCOMPARE(tiles[4]->mapToScene({}).x(), tiles[0]->mapToScene({}).x());
    }

    // The hero shows one featured app at a time: its name, its first screenshot (or its icon when it has
    // none) and Install; the dots below switch apps.
    void hero_shows_a_featured_app_and_its_screenshot()
    {
        open(false);
        QScopedPointer<QQuickItem> hero(make("Hero { width: 960; model: ListModel { ListElement { appId: \"org.blender.Blender\" } ListElement { appId: \"org.kde.krita\" } } }"));
        QVERIFY(hero);
        QCoreApplication::processEvents();
        QCOMPARE(hero->property("appId").toString(), QStringLiteral("org.blender.Blender"));
        QCOMPARE(findIn(hero.get(), "heroName")->property("text").toString(), QStringLiteral("Blender"));
        QQuickItem *shot = findIn(hero.get(), "heroShot");
        QVERIFY(shot && shown(shot));
        QCOMPARE(shot->property("source").toUrl(), QUrl("https://dl.flathub.org/media/blender/image-1-1248x702.png"));
        QQuickItem *install = findIn(hero.get(), "heroInstall");
        QVERIFY(install && shown(install));
        QCOMPARE(install->property("text").toString(), QStringLiteral("Install"));
        QQuickItem *dot = findIn(hero.get(), "heroDot1");
        QVERIFY(dot && shown(dot));
        QVERIFY(QMetaObject::invokeMethod(dot, "choose"));
        QTRY_COMPARE(hero->property("appId").toString(), QStringLiteral("org.kde.krita"));
        QCOMPARE(findIn(hero.get(), "heroName")->property("text").toString(), QStringLiteral("Krita"));
        QVERIFY(!shown(findIn(hero.get(), "heroShot")));
        QVERIFY(shown(findIn(hero.get(), "heroIcon")));
    }

    // One featured app: no dots.
    void hero_with_one_app_has_no_dots()
    {
        open(false);
        QScopedPointer<QQuickItem> hero(make("Hero { width: 960; model: ListModel { ListElement { appId: \"org.kde.krita\" } } }"));
        QVERIFY(hero);
        QCoreApplication::processEvents();
        QQuickItem *dot = findIn(hero.get(), "heroDot0");
        QVERIFY(!dot || !shown(dot));
    }

    // The About card's facts end with the app's store category (mockup E, 2026-12-10).
    void app_page_says_the_category()
    {
        open(false);
        showApp("org.blender.Blender");
        const QStringList texts = shownTexts();
        QVERIFY(texts.contains(QStringLiteral("Category")));
        QCOMPARE(texts.count(QStringLiteral("Create & Design")), 2);  // page title and the fact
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

    // Updates (approved 2026-12-10): a RoninOS card for what installs at restart, an Apps card for what
    // updates right away; a card without rows is hidden.
    void updates_are_grouped_into_roninos_and_apps()
    {
        open(false);
        debs->upgradeList = {{"base-files", "13.8", "13.9", 70000}};
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        QVERIFY(done.wait(5000));
        window->setProperty("page", QStringLiteral("updates"));
        QCoreApplication::processEvents();
        QQuickItem *system = find("updates-system"), *apps = find("updates-apps");
        QVERIFY(system && apps);
        QVERIFY(shown(system));
        QVERIFY(!shown(apps));
        QStringList texts;
        QList<QQuickItem *> todo{system};
        while (!todo.isEmpty()) {
            QQuickItem *i = todo.takeLast();
            todo << i->childItems();
            if (shown(i) && i->property("text").isValid())
                texts << i->property("text").toString();
        }
        QVERIFY2(texts.contains("RoninOS") && texts.contains("Installs the next time you restart")
                 && texts.contains("RoninOS system update"), qPrintable(texts.join(" | ")));
        fp->updateList << InstalledFlatpak{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"};
        hub->refreshUpdateList();
        QVERIFY(done.wait(5000));
        QCoreApplication::processEvents();
        QVERIFY(shown(apps));
        QVERIFY(shownTexts().contains("Update right away, no restart"));
    }

    // The Drivers card sits between RoninOS and Apps and shows even with no updates; Install on a
    // recommended driver installs it.
    void updates_page_shows_the_drivers_card()
    {
        open(false, "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA102 [GeForce RTX 3080] [10de:2206] (rev a1)\n"
                    "\tKernel driver in use: nouveau\n");
        window->setProperty("page", QStringLiteral("updates"));
        QCoreApplication::processEvents();
        QQuickItem *card = find("updates-drivers");
        QVERIFY(card && shown(card));
        const QStringList texts = shownTexts();
        for (const char *t : {"Drivers", "For this PC's graphics card", "NVIDIA driver", "Recommended",
                              "For your GeForce RTX 3080 · better games and video", "No updates right now."})
            QVERIFY2(texts.contains(QString::fromUtf8(t)), t);
        QVERIFY(find("updates-system")->mapToScene({}).y() < card->mapToScene({}).y() || !shown(find("updates-system")));
        QVERIFY(find("updatesEmpty")->mapToScene({}).y() + find("updatesEmpty")->height() <= card->mapToScene({}).y());
        QQuickItem *install = find("driverInstall0");
        QVERIFY(install && shown(install));
        QCOMPARE(install->property("text").toString(), QStringLiteral("Install"));
        QVERIFY(QMetaObject::invokeMethod(install, "clicked"));
        QVERIFY(debs->calls.contains("driver nvidia"));
    }
    void no_graphics_card_no_drivers_card()
    {
        open(false);
        window->setProperty("page", QStringLiteral("updates"));
        QCoreApplication::processEvents();
        QQuickItem *card = find("updates-drivers");
        QVERIFY(!card || !shown(card));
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
    void window_draws_its_own_title_bar()
    {
        open(false);
        QVERIFY(window->flags() & Qt::FramelessWindowHint);
        for (const char *name : {"titleBar", "windowMinimize", "windowMaximize", "windowClose"})
            QVERIFY2(shown(find(name)), name);
        // the buttons sit at the top right, above the pages
        QQuickItem *close = find("windowClose");
        const QPointF at = close->mapToScene(QPointF(close->width(), 0));
        QVERIFY2(window->width() - at.x() < 16 && at.y() < 16, qPrintable(QString("%1,%2").arg(at.x()).arg(at.y())));
    }

    void title_bar_buttons_maximize_restore_and_close()
    {
        open(false);
        window->show();
        QVERIFY(shown(find("resizeEdges")));
        QVERIFY(QMetaObject::invokeMethod(find("windowMaximize"), "clicked"));
        QTRY_COMPARE(window->visibility(), QWindow::Maximized);
        QVERIFY(!shown(find("resizeEdges")));
        QVERIFY(QMetaObject::invokeMethod(find("windowMaximize"), "clicked"));
        QTRY_COMPARE(window->visibility(), QWindow::Windowed);
        QVERIFY(QMetaObject::invokeMethod(find("windowClose"), "clicked"));
        QTRY_VERIFY(!window->isVisible());
    }

    void title_bar_minimize_asks_for_a_minimized_window()
    {
        open(false);
        window->show();
        QVERIFY(QMetaObject::invokeMethod(find("windowMinimize"), "clicked"));
        QTRY_VERIFY(window->windowStates() & Qt::WindowMinimized);
    }
};

QTEST_MAIN(TstUi)
#include "tst_ui.moc"
