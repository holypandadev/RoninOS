#include <QQmlComponent>
#include <QQmlApplicationEngine>
#include <QQmlProperty>
#include <QQuickItem>
#include <QQuickWindow>
#include <QtQml/qqmlextensionplugin.h>
#include <QPointer>
#include <QScopeGuard>
#include <QtTest>
#include <QRegularExpression>
#include <QClipboard>
#include <cmath>
#include <functional>

#include "fakes.h"
#include "hub.h"
#include "register.h"
#include "desktopsettings.h"
#include "pcsettings.h"
#include "disklist.h"
#include "systeminfo.h"
#include "extras.h"
#include <QTemporaryDir>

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
    FakeCommands *cmd = nullptr;
    DesktopSettings *desktop = nullptr;
    PcSettings *pc = nullptr;
    FakeDiskHelper *diskHelper = nullptr;
    QList<Disk> disks;   // set before open()
    SystemInfo *system = nullptr;
    Extras *extras = nullptr;
    QSet<QString> brought;   // by RoninHub, for plugins
    SystemReading reading;   // what "About this System" reads; set before open()
    bool withSteam = false;    // the one with Steam
    bool withAddons = false;   // the catalogue with Lutris and MangoHud; set before open()
    QTemporaryDir *home = nullptr;
    QString welcomeFile;   // set before open() to have a first run with the welcome
    QTemporaryDir welcomeDir;

    QByteArray session = "Hyprland";   // the desktop RoninHub is opened in; set before open()

    void open(bool emptyCatalogue, const QString &lspci = {})
    {
        qputenv("XDG_CURRENT_DESKTOP", session);
        debs = new FakeDebs;
        fp = new FakeFlatpak;
        hub = new Hub(fp, debs, [emptyCatalogue, addons = withAddons, steam = withSteam](Catalog &c) {
            if (steam)
                return c.load({FIXTURES "/catalog/search"}, {});
            if (addons)
                return c.load({FIXTURES "/addons"}, {});
            return emptyCatalogue ? c.load({}, {}) : c.load({FIXTURES "/catalog/flatpak"}, {FIXTURES "/catalog/roninos"});
        });
        files = new FakeFiles;
        hub->setFiles(files);
        if (!lspci.isEmpty()) {
            auto *machine = new FakeMachine;
            machine->lspciText = lspci;
            hub->setMachine(machine);
        }
        // An earlier open() in the same test leaves its engine bound to the old objects: keep them.
        home = new QTemporaryDir;
        QDir().mkpath(home->path() + "/.config/dms");
        QFile::copy(FIXTURES "/dms/settings.json", home->path() + "/.config/dms/settings.json");
        QFile(home->path() + "/.config/dms/settings.json").setPermissions(QFile::ReadOwner | QFile::WriteOwner);
        cmd = new FakeCommands;
        cmd->outputs["dms ipc call plugins status barClock"] = "loaded";
        desktop = new DesktopSettings(cmd, FIXTURES "/looks", home->path());
        desktop->setThemesDir(SHIPPED_THEMES);
        pc = new PcSettings(cmd, home->path(), {QStringLiteral(FIXTURES)});
        pc->setSystemConfigDirs({});
        pc->setDebs(debs);
        pc->addStartupApp("com.discordapp.Discord");
        if (!welcomeFile.isEmpty())
            hub->setWelcomeState(welcomeFile);
        diskHelper = new FakeDiskHelper;
        system = new SystemInfo([r = reading] { return r; });
        qputenv("RONINHUB_EXTRA_PACKAGES", SHIPPED_DATA "/extra-packages.json");
        extras = new Extras(cmd, desktop, home->path(), home->path() + "/cache", [](const QString &what, std::function<void(const QByteArray &)> done) {
            QFile f(QStringLiteral(FIXTURES "/extras/") + what + ".json");
            done(f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray());
        });
        extras->setPackages({[] { return QSet<QString>{}; }, [this](const QStringList &p, std::function<void(bool)> done) { hub->installPrograms(p, std::move(done)); },
                              [this] { return brought; },
                              [this](const QStringList &p, std::function<void(const QStringList &)> done) { hub->removePrograms(p, std::move(done)); }});
        registerHub(hub, desktop, pc, new DiskList(diskHelper, cmd, [d = disks](bool *ok) { *ok = true; return d; }), system, extras);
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
    // The Accessible.name an item sets (its attached Accessible object), or empty.
    static QString accessibleName(QObject *item)
    {
        for (QObject *child : item->children())
            if (QByteArray(child->metaObject()->className()).contains("AccessibleAttached"))
                return child->property("name").toString();
        return {};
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

    void openUpdates()
    {
        open(false);
        debs->upgradeList = {{"base-files", "13.8", "13.9", 70000}, {"libfoo1", "1.0", "2.0", 5000}};
        fp->updateList << InstalledFlatpak{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"};
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        QVERIFY(done.wait(5000));
        window->setProperty("page", QStringLiteral("updates"));
        QCoreApplication::processEvents();
    }

private slots:
    void cleanup()
    {
        welcomeFile.clear();
        session = "Hyprland";
        withAddons = withSteam = false;
        delete engine;
        delete hub;
        engine = nullptr;
        hub = nullptr;
        delete extras;
        extras = nullptr;
        delete desktop;
        delete pc;
        delete system;
        delete cmd;
        delete home;
        desktop = nullptr;
        pc = nullptr;
        system = nullptr;
        reading = {};
        cmd = nullptr;
        home = nullptr;
    }

    void app_page_says_who_made_it_what_it_can_do_and_what_is_new()
    {
        open(false);
        fp->detailsOf["app/org.blender.Blender/x86_64/stable"] = {true, 300000000, {"Use the internet", "Read and change all your files"}};
        showApp("org.blender.Blender");
        QTRY_VERIFY(shown(find("permissions")));
        const QStringList texts = visibleTexts();
        QVERIFY(shown(find("makerChip")));
        QVERIFY(texts.contains("Published by its maker, blender.org"));
        QVERIFY(texts.contains("Read and change all your files"));
        QVERIFY(texts.contains("GPL 3.0 or later"));
        QVERIFY(texts.contains("What's new in 5.1"));
        QVERIFY(find("downloadSize")->property("text").toString().endsWith(" download"));
        QVERIFY(find("downloadSize")->property("text").toString().startsWith("About "));   // its languages and codecs aren't counted
        QVERIFY(shown(find("downloadSize")));
        QVERIFY(!shown(find("permissionsNote")));
        for (const QString &t : texts)
            QVERIFY2(!t.contains("flathub", Qt::CaseInsensitive), qPrintable(t));
        // the one its maker hasn't confirmed, and that can't be asked about
        showApp("org.kde.krita");
        QTRY_VERIFY(visibleTexts().contains("Couldn't check what it can do. Check your internet connection."));
        QVERIFY(!shown(find("makerChip")));
        QVERIFY(!shown(find("downloadSize")));
        QVERIFY(!shown(find("whatsNew")));
    }
    void an_install_is_cancelled_from_the_page()
    {
        open(false);
        showApp("org.kde.krita");
        QVERIFY(!shown(find("cancelButton")));
        QVERIFY(click("installButton"));
        QVERIFY(!shown(find("cancelButton")));   // a job that can't be stopped has none
        fp->jobs.last()->finish(false);
        QCoreApplication::processEvents();
        hub->install("org.blender.Blender", "flatpak");
        QVERIFY(click("installButton"));
        QTRY_VERIFY(shown(find("cancelButton")));
        // on the bar's right, in its line (the owner, 25 Dec)
        auto *bar = qobject_cast<QQuickItem *>(find("progress")), *cancel = qobject_cast<QQuickItem *>(find("cancelButton"));
        QVERIFY(bar && cancel);
        QTRY_COMPARE(cancel->mapToScene({0, 0}).x(), bar->mapToScene({bar->width() + 8, 0}).x());
        QCOMPARE(cancel->mapToScene({0, 0}).y(), bar->mapToScene({0, 0}).y());
        QCOMPARE(cancel->height(), bar->height());
        QVERIFY(click("cancelButton"));
        QTRY_VERIFY(shown(find("installButton")));
        QCOMPARE(fp->calls.size(), 2);
    }
    // wherever a wait for the helper shows, its Cancel does too (review of 392115d)
    void every_wait_has_its_cancel_where_it_shows()
    {
        open(false, "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA102 [GeForce RTX 3080] [10de:2206] (rev a1)\n"
                    "\tKernel driver in use: nouveau\n");
        debs->installedList.insert("blender", "4.3");
        debs->upgradeList = {{"base-files", "13.8", "13.9", 70000}};
        debs->sourcesList = {{"/etc/apt/sources.list.d/vscode.sources", "https://packages.microsoft.com/repos/code", {}}};
        hub->load();
        QSignalSpy listed(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        QVERIFY(listed.wait(5000));
        const auto check = [this](const std::function<void()> &start, const QString &button, const QString &name) {
            const auto before = debs->jobs.size();
            start();
            QTRY_COMPARE(debs->jobs.size(), before + 1);   // the hub has deleted the ones that ended
            QVERIFY2(!shown(find(button)), qPrintable(button));
            Job *job = debs->jobs.last();
            job->reportProgress(0, Job::waitingPhase());
            job->setCancelHandler([job] { job->finish(false); }, true);
            // inside the window; asked for anew each time, as a list draws its rows again
            const auto inside = [this, &button] {
                QQuickItem *b = find(button);
                const QRectF at = b ? b->mapRectToScene(b->boundingRect()) : QRectF();
                return shown(b) && at.width() > 40 && at.left() >= 0 && at.right() <= window->width();
            };
            QTRY_VERIFY2(inside(), qPrintable(button));
            QCOMPARE(accessibleName(find(button)), name);
            QVERIFY(click(button));
            QTRY_VERIFY2(!shown(find(button)), qPrintable(button));
            QTRY_VERIFY(!hub->busy());
        };
        showApp("org.blender.Blender");
        const auto removeIt = [this] { hub->remove("org.blender.Blender", "deb"); };
        check(removeIt, "cancelButton", "Cancel removing Blender");
        window->setProperty("page", QStringLiteral("library"));
        QTRY_VERIFY(find("libraryCancel_org.blender.Blender"));
        check(removeIt, "libraryCancel_org.blender.Blender", "Cancel removing Blender");
        find("libraryPage")->setProperty("filter", "sources");
        QTRY_VERIFY(find("sourceCancel"));
        const QString source = accessibleName(find("sourceCancel"));
        QVERIFY2(source.startsWith("Cancel removing "), qPrintable(source));
        check([this] { QVERIFY(click("sourceRemove")); }, "sourceCancel", source);
        QTRY_VERIFY(shown(find("sourceRemove")));
        window->setProperty("page", QStringLiteral("drivers"));
        QTRY_VERIFY(find("driverCancel0"));
        check([this] { QVERIFY(click("driverInstall0")); }, "driverCancel0", "Cancel installing the driver");
        QTRY_VERIFY(shown(find("driverInstall0")));
        QCOMPARE(find("driverInstall0")->property("text").toString(), QStringLiteral("Install"));   // not "Try again"
        window->setProperty("page", QStringLiteral("updates"));
        QTRY_VERIFY(find("updatesCancel"));
        check([this] {
            QVERIFY(click("updateButton"));
            QTRY_COMPARE(fp->jobs.size(), 1);
            fp->jobs.last()->finish(true, {});   // the runtimes go first
        }, "updatesCancel", "Cancel updating RoninOS");
        FileInfo steam;
        steam.kind = FileKind::Deb;
        steam.id = "steam-launcher";
        steam.name = "Steam";
        showFile("/d/steam.deb", steam);
        check([this] { QVERIFY(click("fileInstallButton")); }, "fileCancel", "Cancel installing Steam");
        QTRY_VERIFY(shown(find("fileInstallButton")));
        QVERIFY(!hub->file().value("installed").toBool());
    }
    void removing_offers_to_delete_the_apps_data_unchosen()
    {
        open(false);
        const QByteArray before = qgetenv("HOME");
        const auto back = qScopeGuard([&] { qputenv("HOME", before); });
        qputenv("HOME", home->path().toUtf8());
        fp->installedList = {{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"}};
        hub->load();
        showApp("org.kde.krita");
        QVERIFY(click("removeButton"));
        QTRY_VERIFY(shown(find("removeConfirm")));
        QVERIFY(!shown(find("removeData")));   // it kept nothing
        QVERIFY(click("removeCancel"));
        QVERIFY(QDir().mkpath(home->path() + "/.var/app/org.kde.krita"));
        QTRY_VERIFY(!shown(find("removeConfirm")));
        QVERIFY(click("removeButton"));
        QTRY_VERIFY(shown(find("removeData")));
        QVERIFY(!find("removeData")->property("checked").toBool());
        QVERIFY(click("removeData"));
        QVERIFY(find("removeData")->property("checked").toBool());
        QVERIFY(visibleTexts().join('\n').contains("go to the trash"));
        QVERIFY(click("removeCancel"));
        QTRY_VERIFY(!shown(find("removeConfirm")));
        QVERIFY(click("removeButton"));
        QTRY_VERIFY(shown(find("removeData")));
        QVERIFY(!find("removeData")->property("checked").toBool());   // asked each time
    }
    // Review 25 Dec: Esc did nothing in RoninHub's dialogs.
    void esc_closes_every_dialog_and_nothing_behind_it()
    {
        open(false);
        showApp("org.kde.krita");
        QStringList seen;
        for (QObject *popup : window->findChildren<QObject *>()) {
            if (!popup->inherits("QQuickPopup") || !popup->property("modal").toBool())
                continue;
            const QString name = popup->objectName().isEmpty() ? popup->property("contentItem").value<QQuickItem *>()->objectName() : popup->objectName();
            QVERIFY(QMetaObject::invokeMethod(popup, "open"));
            QVERIFY2(QTest::qWaitFor([&] { return popup->property("opened").toBool(); }, 3000), qPrintable(name));
            QTest::keyClick(window, Qt::Key_Escape);
            QVERIFY2(QTest::qWaitFor([&] { return !popup->property("visible").toBool(); }, 3000), qPrintable(name));
            QCOMPARE(window->property("page").toString(), QStringLiteral("app"));   // Esc is the dialog's, not the page's
            seen << name;
        }
        for (const char *dialog : {"removeAsk", "restartAsk", "firmwareAsk", "dependencyAsk", "selectionProblemAsk", "unmountAsk", "startupPicker", "pluginDetails"})
            QVERIFY2(seen.contains(QLatin1String(dialog)), dialog);
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(window->property("page").toString() != QLatin1String("app"));
    }
    void abandoned_apps_are_said_in_library_and_on_their_page()
    {
        open(false);
        fp->installedList = {{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"}};
        fp->endOfLifeList = {{"org.kde.krita", "Renamed", "org.blender.Blender"}};
        hub->load();
        window->setProperty("page", QStringLiteral("library"));
        QVERIFY(!shown(find("abandonedApps")));
        hub->refreshUpdateList();
        QTRY_VERIFY(shown(find("abandonedApps")));
        QVERIFY(visibleTexts().contains("Krita is no longer maintained"));
        showApp("org.kde.krita");
        QVERIFY(shown(find("abandoned")));
        QVERIFY(click("replacementButton"));
        QCOMPARE(window->property("currentApp").toString(), QStringLiteral("org.blender.Blender"));
        QTRY_VERIFY(!shown(find("abandoned")));
    }
    void updates_show_whats_new_and_ask_before_firmware()
    {
        open(false);
        auto *fw = new FakeFirmware;
        hub->setFirmware(fw);
        FirmwareUpdate bios;
        bios.device = "bios";
        bios.name = "System Firmware";
        bios.from = "1.0";
        bios.to = "1.1";
        bios.restart = bios.encryption = true;
        fw->list = {bios};
        InstalledFlatpak u{"org.blender.Blender", "app/org.blender.Blender/x86_64/stable", "flathub", "5.2"};
        u.asks = {"Use the internet"};
        fp->updateList = {u};
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        QVERIFY(done.wait(5000));
        window->setProperty("page", QStringLiteral("updates"));
        QTRY_VERIFY(shown(find("updates-firmware")));
        QCOMPARE(find("updateAsks-flatpak:org.blender.Blender")->property("text").toString(), QStringLiteral("This version can also: use the internet"));
        QVERIFY(!shown(find("updateNews-flatpak:org.blender.Blender")));
        QVERIFY(click("updateNewsButton-flatpak:org.blender.Blender"));
        QTRY_VERIFY(shown(find("updateNews-flatpak:org.blender.Blender")));
        QVERIFY(!shown(find("updateCheck-firmware:bios")));
        QVERIFY(click("firmwareButton-bios"));
        QTRY_VERIFY(shown(find("firmwareWarning")));
        QVERIFY(shown(find("firmwareEncryption")));
        QVERIFY(fw->calls.isEmpty());
        QVERIFY(click("firmwareCancel"));
        QTRY_VERIFY(!shown(find("firmwareWarning")));
        QVERIFY(fw->calls.isEmpty());
        QVERIFY(click("firmwareButton-bios"));
        QTRY_VERIFY(shown(find("firmwareConfirm")));
        QVERIFY(click("firmwareConfirm"));
        QCOMPARE(fw->calls, QStringList{"install bios"});
    }

    void discover_shows_an_empty_state_when_the_catalogue_is_empty()
    {
        open(true);
        QVERIFY(shown(find("emptyState")));
        QVERIFY(visibleTexts().contains("Can't load apps right now."));
        QVERIFY(shown(find("tryAgain")));
        QCOMPARE(find("tryAgain")->property("text").toString(), QStringLiteral("Try again"));
        QVERIFY(visibleTexts().contains("Check your internet connection."));
        // for want of room, it says that instead
        const QByteArray cache = qgetenv("XDG_CACHE_HOME");
        const auto back = qScopeGuard([&] { cache.isNull() ? qunsetenv("XDG_CACHE_HOME") : qputenv("XDG_CACHE_HOME", cache); });
        qputenv("XDG_CACHE_HOME", "/proc/sys/fs");
        hub->load();
        QTRY_VERIFY(visibleTexts().contains("There isn't enough free space. Free up some space and try again."));
        QVERIFY(!visibleTexts().contains("Check your internet connection."));
    }

    void package_type_card_only_for_two_formats()
    {
        open(false);
        showApp("org.blender.Blender");  // Flatpak and .deb
        QVERIFY(shown(find("packageTypeCard")));
        showApp("net.imput.helium");  // .deb only
        QVERIFY(!shown(find("packageTypeCard")));
    }

    // The app page shows the app's screenshots in a strip; a click shows that one large over the window.
    // Apps without screenshots show no strip.
    void app_page_shows_a_screenshot_gallery()
    {
        open(false);
        showApp("org.blender.Blender");
        QQuickItem *gallery = find("screenshotGallery");
        QVERIFY(gallery && shown(gallery));
        const QUrl one("https://dl.flathub.org/media/blender/image-1-1248x702.png"), two("https://dl.flathub.org/media/blender/image-2_orig.png");
        QCOMPARE(find("screenshotThumb0")->property("source").toUrl(), one);
        QQuickItem *second = find("screenshotThumb1");
        QVERIFY(second && shown(second));
        QCOMPARE(second->property("source").toUrl(), two);
        QVERIFY(QMetaObject::invokeMethod(second, "clicked"));
        QTRY_VERIFY(find("screenshotStage"));
        QCOMPARE(find("screenshotStage")->property("source").toUrl(), two);
        QTest::keyClick(window, Qt::Key_Right);   // round to the first
        QTRY_COMPARE(find("screenshotStage")->property("source").toUrl(), one);
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(!find("screenshotStage") || !shown(find("screenshotStage")));
        showApp("org.kde.krita");
        QVERIFY(!shown(find("screenshotGallery")));
    }

    // Owner, 23 Dec: no black around a screenshot. Each one is exactly as wide as its picture, at one height.
    void a_screenshot_has_nothing_around_it()
    {
        open(false);
        showApp("org.blender.Blender");
        QTemporaryDir dir;
        QVariantList shots;
        const QList<QSize> sizes{{1280, 720}, {400, 800}, {3000, 400}};
        for (const QSize &size : sizes) {
            QImage picture(size, QImage::Format_RGB32);
            picture.fill(Qt::darkCyan);
            const QString file = dir.filePath(QString::number(size.width()) + ".png");
            QVERIFY(picture.save(file));
            shots << QVariantMap{{"large", QUrl::fromLocalFile(file).toString()}, {"small", QString()}, {"caption", QString()}};
        }
        // Written over what the page gives it: the hub reads the app again a moment later, and with setProperty() the
        // app's own pictures came back then (29 Dec: up to 1 run in 9 on a busy machine).
        QVERIFY(QQmlProperty::write(find("screenshotGallery"), QStringLiteral("shots"), shots));
        emit hub->revisionChanged();
        QQuickItem *strip = find("screenshotStrip");
        for (int i = 0; i < sizes.size(); ++i) {
            QQuickItem *tile = nullptr;
            QTRY_VERIFY((tile = find("screenshotThumb" + QString::number(i))) && tile->property("ready").toBool());
            QVERIFY2(qAbs(tile->width() / tile->height() - double(sizes[i].width()) / sizes[i].height()) < 0.05, qPrintable(QString::number(i)));
            QVERIFY(tile->width() <= strip->width() && tile->height() <= strip->height());
        }
        // the arrows reach the last one and come back
        QVERIFY(!shown(find("screenshotsBack")) && shown(find("screenshotsForward")));
        for (int i = 0; i < 5 && shown(find("screenshotsForward")); ++i) {
            const qreal from = strip->property("contentX").toReal();
            QVERIFY(QMetaObject::invokeMethod(find("screenshotsForward"), "clicked"));
            QTRY_VERIFY(strip->property("contentX").toReal() > from);
            QTest::qWait(300);
        }
        QVERIFY(!shown(find("screenshotsForward")) && shown(find("screenshotsBack")));
        // with Tab, the one chosen comes into view
        QQuickItem *first = find("screenshotThumb0");
        first->forceActiveFocus(Qt::TabFocusReason);
        QTRY_VERIFY(strip->property("contentX").toReal() <= first->x());
        // the wheel over them moves the page, not them, and opens nothing
        QQuickItem *page = find("appPage");
        window->resize(1280, 500);
        QTRY_VERIFY(page->property("contentHeight").toReal() > page->height());
        QTest::qWait(300);
        const qreal at = strip->property("contentX").toReal();
        const QPointF over = strip->mapToScene(QPointF(80, 60));
        QTest::wheelEvent(window, over, QPoint(0, -120));
        QTRY_VERIFY(page->property("contentY").toReal() > 0);
        QCOMPARE(strip->property("contentX").toReal(), at);
        QVERIFY(!find("screenshotStage") || !shown(find("screenshotStage")));
        // open, then another page: it closes
        QVERIFY(QMetaObject::invokeMethod(first, "clicked"));
        QTRY_VERIFY(find("screenshotStage") && shown(find("screenshotStage")));
        window->setProperty("page", QStringLiteral("library"));
        QTRY_VERIFY(!find("screenshotStage") || !shown(find("screenshotStage")));
        showApp("org.kde.krita");
        QCOMPARE(strip->property("contentX").toReal(), 0.0);
    }

    // Owner, 23 Dec: the chosen screenshot went back to the first by itself, whenever anything RoninHub
    // shows changed (a job's progress). It stays, with the strip it had, until another app is shown.
    void the_chosen_screenshot_stays()
    {
        open(false);
        showApp("org.blender.Blender");
        const QUrl second("https://dl.flathub.org/media/blender/image-2_orig.png");
        QPointer<QQuickItem> thumb = find("screenshotThumb1");
        QVERIFY(thumb);
        QVERIFY(QMetaObject::invokeMethod(thumb.data(), "clicked"));
        QTRY_VERIFY(find("screenshotStage"));
        hub->install("org.kde.krita", "flatpak");   // another app: its progress changes what app() answers
        for (int percent : {10, 20, 30})
            fp->jobs.last()->reportProgress(percent, QStringLiteral("Downloading"));
        QCoreApplication::processEvents();
        QCOMPARE(hub->jobPercent("org.kde.krita"), 30);
        QCOMPARE(find("screenshotStage")->property("source").toUrl(), second);
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        QVERIFY2(thumb, "the screenshots were made again");
        // another app, and back: closed, and from the first
        showApp("org.kde.krita");
        showApp("org.blender.Blender");
        QTRY_VERIFY(!find("screenshotStage") || !shown(find("screenshotStage")));
        QCOMPARE(find("screenshotGallery")->property("current").toInt(), 0);
    }

    // Owner, 2026-12-23 (frames): each app in Discover has its button; it installs without leaving the list.
    void discover_installs_from_the_list()
    {
        open(false);
        window->setProperty("page", QStringLiteral("discover"));
        QCoreApplication::processEvents();
        int rows = 0;
        for (QQuickItem *row : items()) {
            if (row->objectName() != QLatin1String("appTile") || !shown(row))
                continue;
            ++rows;
            QQuickItem *button = findIn(row, "tileButton");
            QVERIFY(button && shown(button));
            QCOMPARE(button->property("text").toString(), QStringLiteral("Install"));
            if (row->property("appId").toString() == "org.kde.krita")
                QVERIFY(QMetaObject::invokeMethod(button, "press"));
        }
        QCOMPARE(rows, 3);
        QCOMPARE(window->property("page").toString(), QStringLiteral("discover"));
        QVERIFY(!hub->app("org.kde.krita").value("status").toString().isEmpty());
        QVERIFY(hub->app("org.blender.Blender").value("status").toString().isEmpty());
    }

    // Two apps across at the default size, one in the smallest window.
    void discover_rows_are_wide()
    {
        open(false);
        window->setProperty("page", QStringLiteral("discover"));
        QCoreApplication::processEvents();
        QQuickItem *grid = find("appGrid");
        QVERIFY(grid);
        QCOMPARE(int(grid->width() / grid->property("cellWidth").toReal()), 2);
        // the categories don't touch the frame below them
        QQuickItem *strip = find("categories"), *frame = find("appFrame");
        QTRY_COMPARE(qRound(frame->mapToScene({}).y() - strip->mapToScene({0, strip->height()}).y()), 16);
        window->resize(720, 560);
        QTRY_COMPARE(int(grid->width() / grid->property("cellWidth").toReal()), 1);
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

    // The categories are one strip: the chosen one is marked, and every one can be reached.
    void categories_are_one_strip()
    {
        open(false);
        window->setProperty("page", QStringLiteral("discover"));
        QCoreApplication::processEvents();
        const QStringList names = QStringList{QStringLiteral("All")} + hub->categories();
        QVERIFY(names.size() >= 5);
        QQuickItem *all = find("category-All");
        QVERIFY(all && all->property("current").toBool());
        for (const QString &n : names) {
            QQuickItem *t = find(QStringLiteral("category-") + n);
            QVERIFY2(t && shown(t), qPrintable(n));
            QCOMPARE(t->mapToScene({}).y(), all->mapToScene({}).y());
        }
        QVERIFY(QMetaObject::invokeMethod(find(QStringLiteral("category-") + names.last()), "clicked"));
        QCOMPARE(hub->category(), names.last());
        QVERIFY(!all->property("current").toBool());
    }

    // Ctrl K: one box for the pages and the apps, by keyboard.
    void search_finds_apps_and_pages()
    {
        open(false);
        QVERIFY(QMetaObject::invokeMethod(find("searchButton"), "clicked"));
        QTRY_VERIFY(find("searchField") && find("searchField")->hasActiveFocus());
        QVERIFY(shown(find("searchPage-disks")));   // empty: the pages
        const auto type = [this](const QString &text) {
            find("searchField")->setProperty("text", text);
            QTest::qWait(300);
        };
        type("krita");
        QTRY_VERIFY(shown(find("searchApp-org.kde.krita")));
        QTest::keyClick(window, Qt::Key_Return);
        QTRY_COMPARE(window->property("page").toString(), QStringLiteral("app"));
        QCOMPARE(window->property("currentApp").toString(), QStringLiteral("org.kde.krita"));

        QVERIFY(QMetaObject::invokeMethod(find("searchButton"), "clicked"));
        QTRY_VERIFY(find("searchField") && find("searchField")->hasActiveFocus());
        type("gpu");   // what a page is known for
        QVERIFY(shown(find("searchPage-drivers")));
        QTest::keyClick(window, Qt::Key_Down);
        QTest::keyClick(window, Qt::Key_Up);
        QTest::keyClick(window, Qt::Key_Return);
        QTRY_COMPARE(window->property("page").toString(), QStringLiteral("drivers"));

        QVERIFY(QMetaObject::invokeMethod(find("searchButton"), "clicked"));
        QTRY_VERIFY(find("searchField") && find("searchField")->hasActiveFocus());
        type("zzzz");
        QVERIFY(shown(find("searchEmpty")));
        QCOMPARE(find("searchEmpty")->property("text").toString(), QStringLiteral("No apps match “zzzz”"));
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(!find("searchField") || !shown(find("searchField")));
        QCOMPARE(window->property("page").toString(), QStringLiteral("drivers"));
    }

    // The mouse left where a result shows up doesn't choose it: Enter opens the first ("steam" opened
    // Rolisteam in the VM). Once it moves, it chooses.
    void a_still_mouse_chooses_nothing_in_search()
    {
        open(false);
        QVERIFY(QMetaObject::invokeMethod(find("searchButton"), "clicked"));
        QTRY_VERIFY(find("searchField") && find("searchField")->hasActiveFocus());
        QObject *palette = window->findChild<QObject *>("searchPalette");
        QVERIFY(palette);
        QTest::qWait(250);
        QQuickItem *third = find("searchPage-updates");
        const QPoint over = third->mapToScene(QPointF(120, 20)).toPoint();
        QTest::mouseMove(window, over - QPoint(6, 0));
        QTest::mouseMove(window, over - QPoint(3, 0));
        QTest::mouseMove(window, over);
        QTRY_COMPARE(palette->property("chosen").toInt(), 2);
        find("searchField")->setProperty("text", QStringLiteral("e"));
        QTest::qWait(400);
        QVERIFY(palette->property("count").toInt() > 2);
        QCOMPARE(palette->property("chosen").toInt(), 0);
        QTest::mouseMove(window, over + QPoint(3, 0));
        QTest::mouseMove(window, over + QPoint(6, 0));
        QTRY_COMPARE(palette->property("chosen").toInt(), 2);
    }

    // Owner, 23 Dec: MangoHud and the like needed a terminal. A game launcher's page lists the add-ons that
    // work with it; driver files and the like, which have no name in the catalogue, are left out.
    void app_page_installs_and_removes_addons()
    {
        withAddons = true;
        open(false);
        fp->installedList << InstalledFlatpak{"net.lutris.Lutris", "app/net.lutris.Lutris/x86_64/stable", "flathub", "0.5"};
        const QString id = "org.freedesktop.Platform.VulkanLayer.MangoHud", ref = "runtime/" + id + "/x86_64/26.08";
        fp->addonList = {{id, ref, "flathub", false, false}, {"org.freedesktop.Platform.GL.x", "runtime/org.freedesktop.Platform.GL.x/x86_64/1.4", "flathub", false, false}};
        hub->load();
        showApp("net.lutris.Lutris");
        QTRY_VERIFY(find("addon-" + id) && shown(find("addon-" + id)));
        QVERIFY(shown(find("addons")));
        QCOMPARE(hub->addons("net.lutris.Lutris").size(), 1);
        QQuickItem *button = findIn(find("addon-" + id), "addonButton");
        QCOMPARE(button->property("text").toString(), QStringLiteral("Install"));
        QVERIFY(QMetaObject::invokeMethod(button, "clicked"));
        QVERIFY2(fp->calls.contains("install " + ref), qPrintable(fp->calls.join(", ")));
        QCoreApplication::processEvents();
        QVERIFY(!shown(button));   // its progress is there instead
        fp->addonList[0].installed = true;
        fp->jobs.last()->finish(true, {});
        QTRY_COMPARE(button->property("text").toString(), QStringLiteral("Remove"));
        QTRY_VERIFY(shown(button));
        QCOMPARE(fp->variables, QStringList("net.lutris.Lutris MANGOHUD=1"));   // on at once: nothing to write anywhere
        // another app on the same platform: there already, so it is only turned on, and stays when one lets go
        fp->installedList << InstalledFlatpak{"org.example.Game", "app/org.example.Game/x86_64/stable", "flathub", "1"};
        fp->setAppVariable("org.example.Game", "MANGOHUD", "1");
        hub->load();
        QVERIFY(QMetaObject::invokeMethod(button, "clicked"));
        QTRY_COMPARE(button->property("text").toString(), QStringLiteral("Install"));
        QVERIFY(!fp->calls.contains("remove " + ref));
        QCOMPARE(fp->variables, QStringList("org.example.Game MANGOHUD=1"));
        const auto installs = fp->calls.count("install " + ref);
        QVERIFY(QMetaObject::invokeMethod(button, "clicked"));
        QTRY_COMPARE(button->property("text").toString(), QStringLiteral("Remove"));
        QCOMPARE(fp->calls.count("install " + ref), installs);
        fp->setAppVariable("org.example.Game", "MANGOHUD", {});
        QVERIFY(QMetaObject::invokeMethod(button, "clicked"));
        QTRY_VERIFY(fp->calls.contains("remove " + ref));
        QCOMPARE(fp->variables, QStringList());
        fp->jobs.last()->finish(true, {});
        // one that comes with the app isn't removed on its own
        fp->addonList[0].automatic = true;
        hub->load();
        QTRY_VERIFY(shownTexts().contains("Included"));
        const auto before = fp->calls.size();
        hub->removeAddon("net.lutris.Lutris", id);
        QCOMPARE(fp->calls.size(), before);
        // an app that isn't installed has none to offer
        fp->installedList.clear();
        hub->load();
        QTRY_VERIFY(!shown(find("addons")));
    }

    // The same section for Steam's .deb: MangoHud is there already, and each one's line for a game can be copied.
    void steams_deb_page_has_addons_with_a_line_to_copy()
    {
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_VENDOR_APPS"); });
        withSteam = true;
        open(false);
        debs->installedList.insert("steam-launcher", "1:1.0.0.87");
        debs->archList = {"mangohud"};
        hub->load();
        showApp("com.valvesoftware.Steam");
        QTRY_VERIFY(find("addon-gamescope") && shown(find("addon-gamescope")));
        const auto button = [this](const char *id) { return findIn(find(QStringLiteral("addon-") + id), "addonButton"); };
        const auto line = [this](const char *id) { return findIn(find(QStringLiteral("addon-") + id), "addonLaunch"); };
        QVERIFY(shownTexts().contains("Included"));
        QVERIFY(!shown(button("mangohud")) && shown(line("mangohud")));
        QVERIFY(shown(button("gamescope")) && !shown(line("gamescope")));
        QVERIFY(shownTexts().contains("With an Nvidia card, some games have problems in it."));
        QVERIFY(QMetaObject::invokeMethod(button("vkbasalt"), "clicked"));
        QCOMPARE(debs->calls, QStringList("install vkbasalt"));
        debs->archList << "vkbasalt" << "vkbasalt:i386" << "gamescope";
        debs->addedList.insert("vkbasalt", {"vkbasalt", "vkbasalt:i386"});
        debs->jobs.last()->finish(true, {});
        QTRY_VERIFY(shown(line("vkbasalt")));
        QCOMPARE(button("vkbasalt")->property("text").toString(), QStringLiteral("Remove"));
        QVERIFY(!shown(button("gamescope")));   // the person's own: not RoninHub's to take
        QVERIFY(QMetaObject::invokeMethod(findIn(line("vkbasalt"), "copyButton"), "clicked"));
        QCOMPARE(QGuiApplication::clipboard()->text(), QStringLiteral("ENABLE_VKBASALT=1 %command%"));
        QCOMPARE(findIn(line("vkbasalt"), "copyButton")->property("text").toString(), QStringLiteral("Copied"));
        QVERIFY(QMetaObject::invokeMethod(findIn(line("gamescope"), "copyButton"), "clicked"));
        const QString copied = QGuiApplication::clipboard()->text();
        QVERIFY2(QRegularExpression("^gamescope -W [1-9]\\d+ -H [1-9]\\d+ -f -- %command%$").match(copied).hasMatch(), qPrintable(copied));
    }

    // Ctrl K opens an app from another app's page: it starts at the top, not where the other was left.
    void another_apps_page_starts_at_the_top()
    {
        withSteam = true;
        open(false);
        showApp("com.valvesoftware.Steam");
        QQuickItem *page = find("appPage");
        QVERIFY(page);
        page->setProperty("contentY", 300);
        QCOMPARE(page->property("contentY").toReal(), 300.0);
        showApp("ai.local.App");
        QTRY_COMPARE(page->property("contentY").toReal(), 0.0);
    }

    // A click on an app's card opens its page and installs nothing; two on its button make one job.
    void a_card_doesnt_install_and_two_clicks_are_one_job()
    {
        open(false);
        window->setProperty("page", QStringLiteral("discover"));
        QCoreApplication::processEvents();
        QQuickItem *card = nullptr;
        for (QQuickItem *row : items())
            if (row->objectName() == QLatin1String("appTile") && shown(row) && row->property("appId").toString() == "org.kde.krita")
                card = row;
        QVERIFY(card);
        QQuickItem *button = findIn(card, "tileButton");
        const auto at = [](QQuickItem *i, qreal x) { return i->mapToScene(QPointF(x, i->height() / 2)).toPoint(); };
        const QPoint install = at(button, button->width() / 2), side = at(card, 24);
        QTest::mouseClick(window, Qt::LeftButton, {}, install);
        QTest::mouseClick(window, Qt::LeftButton, {}, install);
        const int installs = fp->calls.filter("install ").size() + debs->calls.filter("install ").size();
        QCOMPARE(installs, 1);
        QCOMPARE(window->property("page").toString(), QStringLiteral("discover"));
        QTest::mouseClick(window, Qt::LeftButton, {}, side);
        QTRY_VERIFY(window->property("page").toString() != QStringLiteral("discover"));
        QCOMPARE(fp->calls.filter("install ").size() + debs->calls.filter("install ").size(), installs);
    }

    // Its first click turns the button off; the second one went to the row below and opened its page (review 23 Dec).
    void a_double_click_on_a_button_stays_on_it()
    {
        // Open runs flatpak: one of the test's own, as the packages are built where there is none
        QTemporaryDir bin;
        QFile flatpak(bin.filePath("flatpak"));
        QVERIFY(flatpak.open(QIODevice::WriteOnly));
        flatpak.write("#!/bin/sh\n");
        flatpak.close();
        QVERIFY(flatpak.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        const QByteArray path = qgetenv("PATH");
        const auto unset = qScopeGuard([path] { qputenv("PATH", path); });
        qputenv("PATH", QFile::encodeName(bin.path()) + ':' + path);
        open(false);
        fp->installedList = {{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.2"}};
        hub->disksChanged();   // reads what is installed again
        window->setProperty("page", QStringLiteral("discover"));
        const auto middle = [](QQuickItem *i) { return i->mapToScene(QPointF(i->width() / 2, i->height() / 2)).toPoint(); };
        QQuickItem *button = nullptr;
        QTRY_VERIFY(([&] {
            for (QQuickItem *row : items())
                if (row->objectName() == QLatin1String("appTile") && shown(row) && row->property("appId").toString() == "org.kde.krita")
                    button = findIn(row, "tileButton");
            return button && button->property("text").toString() == QLatin1String("Open");
        }()));
        QTest::mouseClick(window, Qt::LeftButton, {}, middle(button));
        QCOMPARE(button->property("text").toString(), QStringLiteral("Opening…"));
        QTest::mouseClick(window, Qt::LeftButton, {}, middle(button));
        QCoreApplication::processEvents();
        QCOMPARE(window->property("page").toString(), QStringLiteral("discover"));

        // a plugin's Install, and another's while that one goes in
        extras->agree();
        window->setProperty("page", QStringLiteral("extras"));
        QTRY_VERIFY(shown(find("plugin-barClock")));
        QTRY_VERIFY(find("plugin-barClock")->width() > 0);
        QTest::qWait(400);   // the page's entrance
        QTest::mouseClick(window, Qt::LeftButton, {}, middle(findIn(find("plugin-barClock"), "pluginInstall")));
        QCOMPARE(extras->working(), QStringLiteral("barClock"));
        for (const char *plugin : {"plugin-barClock", "plugin-cavaDesk"}) {
            QTest::mouseClick(window, Qt::LeftButton, {}, middle(findIn(find(plugin), "pluginInstall")));
            QTest::qWait(50);
            QVERIFY2(!shown(find("pluginDetailsName")), plugin);
        }
        // the rest of the row still opens them
        QTest::mouseClick(window, Qt::LeftButton, {}, find("plugin-cavaDesk")->mapToScene(QPointF(30, 38)).toPoint());
        QTRY_VERIFY(shown(find("pluginDetailsName")));
    }

    // Plugins & Themes: what runs here, a warning before a stranger's plugin, and colours in one click.
    void plugins_and_themes_page()
    {
        open(false);
        QVERIFY(QMetaObject::invokeMethod(find("nav-extras"), "clicked"));
        QTRY_VERIFY(shown(find("plugin-barClock")));
        QVERIFY(!find("plugin-niriOnly"));
        QVERIFY(!shown(find("extrasEmpty")));
        QVERIFY(QMetaObject::invokeMethod(findIn(find("plugin-barClock"), "pluginInstall"), "clicked"));
        QTRY_VERIFY(shown(find("pluginWarning")));
        QVERIFY(shown(find("pluginNeeds")));
        QVERIFY(cmd->calls.filter("plugins install").isEmpty());   // only after reading that
        QVERIFY(!extras->agreed());
        cmd->outputs["dms ipc call plugins enable barClock"] = "PLUGIN_ENABLE_SUCCESS: barClock";
        cmd->leaves["dms plugins install barClock"] = [this] {
            QDir().mkpath(home->path() + "/.config/dms/plugins/barClock");
            QFile manifest(home->path() + "/.config/dms/plugins/barClock/plugin.json");
            QVERIFY(manifest.open(QIODevice::WriteOnly));
            manifest.write("{\"id\":\"barClock\",\"name\":\"Bar Clock\"}");
        };
        QVERIFY(QMetaObject::invokeMethod(find("pluginDetailsAct"), "clicked"));
        QVERIFY(extras->agreed());   // read once: the next one is one click
        // the program it needs first, in RoninHub's queue
        QTRY_VERIFY(debs->calls.contains("install wl-mirror"));
        QVERIFY(cmd->calls.filter("plugins install").isEmpty());
        debs->jobs.last()->finish(true, {});
        QTRY_VERIFY(cmd->calls.contains("dms plugins install barClock"));
        QTRY_VERIFY(shown(findIn(find("plugin-barClock"), "pluginToggle")));
        QVERIFY(shown(find("extrasCategory-installed")));
        // out again, with what it brought: it says so before, and while the password and the program take their time
        brought = {"wl-mirror"};
        const auto unset = qScopeGuard([this] { brought.clear(); });
        extras->refresh();
        QVERIFY(QMetaObject::invokeMethod(find("extrasPage"), "show", Q_ARG(QVariant, "barClock")));
        QTRY_VERIFY(shown(find("pluginTakes")));
        QVERIFY(find("pluginTakes")->property("text").toString().endsWith("wl-mirror"));
        QCOMPARE(find("pluginDetailsAct")->property("text").toString(), QStringLiteral("Remove"));
        QVERIFY(QMetaObject::invokeMethod(find("pluginDetailsAct"), "clicked"));
        QTRY_VERIFY(debs->calls.contains("remove wl-mirror"));
        QVERIFY(QDir(home->path() + "/.config/dms/plugins/barClock").removeRecursively());
        extras->refresh();   // the folder is gone, and the page saw it
        QQuickItem *button = findIn(find("plugin-barClock"), "pluginInstall");
        QTRY_VERIFY(shown(button));
        QCOMPARE(button->property("text").toString(), QStringLiteral("Removing…"));
        QVERIFY(!button->isEnabled());
        QVERIFY(QMetaObject::invokeMethod(find("extrasPage"), "show", Q_ARG(QVariant, "barClock")));
        QTRY_VERIFY(shown(find("pluginDetailsAct")));
        QCOMPARE(find("pluginDetailsAct")->property("text").toString(), QStringLiteral("Removing…"));
        QVERIFY(QMetaObject::invokeMethod(find("pluginDetailsClose"), "clicked"));
        // while the helper is busy it can be taken back
        debs->jobs.last()->reportProgress(0, Job::waitingPhase());
        debs->jobs.last()->setCancelHandler([] {}, true);
        QTRY_VERIFY(shown(findIn(find("plugin-barClock"), "pluginCancel")));
        QCOMPARE(accessibleName(findIn(find("plugin-barClock"), "pluginCancel")), QStringLiteral("Cancel removing Bar Clock"));
        QVERIFY(!shown(findIn(find("plugin-barClock"), "pluginInstall")));
        debs->jobs.last()->setCancelHandler({});
        debs->jobs.last()->reportProgress(0, {});
        QTRY_VERIFY(!shown(findIn(find("plugin-barClock"), "pluginCancel")));
        debs->jobs.last()->finish(true, {});
        QTRY_COMPARE(findIn(find("plugin-barClock"), "pluginInstall")->property("text").toString(), QStringLiteral("Install"));
        QVERIFY(findIn(find("plugin-barClock"), "pluginInstall")->isEnabled());
        // themes
        QVERIFY(QMetaObject::invokeMethod(find("extras-themes"), "clicked"));
        QTRY_VERIFY(shown(find("theme-nightOwl")));
        QVERIFY(QMetaObject::invokeMethod(find("theme-nightOwl"), "clicked"));
        QTRY_VERIFY(shownTexts().contains("Night Owl colours applied"));
        QVERIFY(shownTexts().contains("In use"));
        find("extrasFind")->setProperty("text", "zzz");
        QTRY_COMPARE(find("extrasEmptyText")->property("text").toString(), QStringLiteral("Nothing matches “zzz”"));
        QVERIFY(shown(find("extrasEmptyText")));
    }

    // The hero shows one featured app at a time: its name, its first screenshot (or its icon when it has
    // none) and Install; the dots below switch apps.
    void hero_shows_a_featured_app_and_its_screenshot()
    {
        open(false);
        QScopedPointer<QQuickItem> hero(make("Hero { width: 960; appIds: [\"org.blender.Blender\", \"org.kde.krita\"] }"));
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

    // Other apps, as many as before (the catalogue read again): the banner shows them, not the ones gone.
    void hero_follows_its_apps()
    {
        open(false);
        QScopedPointer<QQuickItem> hero(make("Hero { width: 960; appIds: [\"org.gone.App\", \"org.blender.Blender\"] }"));
        QVERIFY(hero);
        hero->setProperty("appIds", QStringList{"org.kde.krita", "org.blender.Blender"});
        QCoreApplication::processEvents();
        QCOMPARE(hero->property("appId").toString(), QStringLiteral("org.kde.krita"));
        QCOMPARE(findIn(hero.get(), "heroName")->property("text").toString(), QStringLiteral("Krita"));
        hero->setProperty("current", 1);
        hero->setProperty("appIds", QStringList{"org.kde.krita"});
        QCOMPARE(hero->property("appId").toString(), QStringLiteral("org.kde.krita"));
    }

    // One featured app: no dots.
    void hero_with_one_app_has_no_dots()
    {
        open(false);
        QScopedPointer<QQuickItem> hero(make("Hero { width: 960; appIds: [\"org.kde.krita\"] }"));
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

    void a_debs_size_is_shown_before_installing_it()
    {
        open(false);
        debs->sizes["blender"] = {540885846, 1649107968};
        showApp("org.blender.Blender");
        const auto choose = [this](const QString &kind) { return QMetaObject::invokeMethod(find("packageTypeCard"), "choose", Q_ARG(QString, kind)); };
        QVERIFY(choose("deb"));
        QTRY_VERIFY(shown(find("downloadSize")));
        QCOMPARE(find("downloadSize")->property("text").toString(), QStringLiteral("About 541 MB download\n1.6 GB on the disk"));
        QVERIFY(!shown(find("packageNotice")));
        // inside its card, under the button
        QQuickItem *size = find("downloadSize"), *button = find("installButton"), *card = button->parentItem()->parentItem();
        QTRY_VERIFY(size->mapRectToItem(card, size->boundingRect()).bottom() <= card->height() + 20);   // the card's padding
        QTRY_VERIFY(size->mapToItem(card, QPointF(0, 0)).y() >= button->mapToItem(card, QPointF(0, button->height())).y());
        QVERIFY(choose("flatpak"));
        QTRY_VERIFY(!shown(find("downloadSize")));   // not read here
    }
    void what_a_makers_deb_does_is_said_beside_the_choice()
    {
        QTemporaryDir dir;
        QFile f(dir.filePath("v.json"));
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(R"({"apps": [{"app": "com.valvesoftware.Steam", "name": "Steam", "vendor": "Valve", "package": "steam-launcher", "url": "u",
                   "suite": "s", "component": "m", "keyring": "k", "notice": "It starts with the PC."}]})");
        f.close();
        qputenv("RONINHUB_VENDOR_APPS", QFile::encodeName(f.fileName()));
        withSteam = true;
        const auto back = qScopeGuard([this] { qunsetenv("RONINHUB_VENDOR_APPS"); withSteam = false; });
        open(false);
        showApp("com.valvesoftware.Steam");
        QTRY_VERIFY(shown(find("packageNotice")));   // whichever is chosen
        QCOMPARE(find("packageNotice")->property("text").toString(), QStringLiteral("It starts with the PC."));
        QQuickItem *notice = find("packageNotice"), *card = find("packageTypeCard");
        QVERIFY(notice->mapRectToItem(card, notice->boundingRect()).bottom() <= card->height());
        QCOMPARE(card->property("note").toString(), QStringLiteral("You can switch later."));   // they don't work the same way
    }
    // 27 Dec, in the narrowest window: "Installed" went under Open, and a long licence under the size
    void the_labels_stay_clear_of_the_buttons_in_a_narrow_window()
    {
        open(false);
        fp->installedList = {{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"}};
        hub->load();
        for (const int width : {1280, 720}) {
            window->setWidth(width);
            for (const QString &app : {QStringLiteral("org.kde.krita"), QStringLiteral("org.blender.Blender")}) {
                showApp(app);
                QTRY_COMPARE(shown(find("openButton")), app == QLatin1String("org.kde.krita"));
                QQuickItem *chips = find("chips");
                QVERIFY(chips);
                QTRY_VERIFY2(chips->width() > 0 && chips->width() <= chips->parentItem()->width(),
                             qPrintable(QStringLiteral("%1 at %2: %3 of %4").arg(app).arg(width).arg(chips->width()).arg(chips->parentItem()->width())));
                if (width == 1280)
                    QVERIFY(shown(find("licenceChip")) && shown(find("installedChip")) == (app == QLatin1String("org.kde.krita")));
            }
        }
    }
    void no_flathub_text_anywhere()
    {
        open(false);
        for (const char *page : {"discover", "library", "updates", "desktop", "drivers", "disks", "settings", "about", "extras"}) {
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

    // A job waiting behind another one: "Waiting..." on an empty pill, not a sliver of progress.
    void a_waiting_install_shows_no_progress()
    {
        open(false);
        hub->install("org.blender.Blender", "flatpak");  // runs first
        FileInfo steam;
        steam.kind = FileKind::Deb;
        steam.id = "steam-launcher";
        steam.name = "Steam";
        showFile("/d/steam.deb", steam);
        hub->installFile();
        QCoreApplication::processEvents();
        QQuickItem *pill = find("fileProgress");
        QVERIFY(shown(pill));
        QCOMPARE(pill->property("text").toString(), QStringLiteral("Waiting..."));
        QQuickItem *fill = findIn(pill, "progressFill");
        QVERIFY(fill);
        QVERIFY2(!shown(fill) || fill->width() < 1, qPrintable(QString::number(fill->width())));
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

    // Updates like Discover (owner, 2026-12-14): "Applications" then "System Software", a checkbox
    // on every row, all chosen; Select All / Select None at the bottom; the button counts.
    QStringList textsIn(QQuickItem *root) const
    {
        QStringList texts;
        QList<QQuickItem *> todo{root};
        while (!todo.isEmpty()) {
            QQuickItem *i = todo.takeLast();
            todo << i->childItems();
            if (shown(i) && i->property("text").isValid())
                texts << i->property("text").toString();
        }
        return texts;
    }
    QVariant propOf(const QString &name, const char *prop) const
    {
        QQuickItem *i = find(name);
        return i ? i->property(prop) : QVariant(QStringLiteral("<no %1>").arg(name));
    }
    QString updateButtonText() const { return propOf("updateButton", "text").toString(); }
    bool click(const QString &name) const
    {
        QQuickItem *i = find(name);
        return i && QMetaObject::invokeMethod(i, "clicked");
    }

    void updates_show_applications_then_system_software()
    {
        openUpdates();
        QQuickItem *system = find("updates-system"), *apps = find("updates-apps");
        QVERIFY(system && apps && shown(system) && shown(apps));
        QTRY_VERIFY(apps->mapToScene({0, 0}).y() < system->mapToScene({0, 0}).y());
        const QStringList sys = textsIn(system);
        QVERIFY2(sys.contains("System Software") && sys.contains("Installs the next time you restart") && sys.contains("base-files")
                 && sys.contains("13.8 → 13.9") && sys.contains("libfoo1"), qPrintable(sys.join(" | ")));
        QVERIFY2(textsIn(apps).contains("Applications"), qPrintable(textsIn(apps).join(" | ")));
        // a card without rows hides
        fp->updateList.clear();
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->refreshUpdateList();
        QVERIFY(done.wait(5000));
        QCoreApplication::processEvents();
        QVERIFY(!shown(apps));
    }

    void every_update_has_a_checkbox_and_the_button_counts_the_chosen()
    {
        openUpdates();
        QCOMPARE(updateButtonText(), QStringLiteral("Update 3 selected"));
        QVERIFY(propOf("updateButton", "enabled").toBool());
        QQuickItem *box = find("updateCheck-system:libfoo1");
        QVERIFY(box && shown(box));
        QVERIFY(box->property("checked").toBool());
        QVERIFY(QMetaObject::invokeMethod(box, "clicked"));
        QCoreApplication::processEvents();
        QVERIFY(!box->property("checked").toBool());
        QCOMPARE(updateButtonText(), QStringLiteral("Update 2 selected"));
        QQuickItem *krita = find("updateCheck-flatpak:org.kde.krita");
        QVERIFY(krita && shown(krita));
    }

    void select_none_turns_the_button_off_and_select_all_brings_it_back()
    {
        openUpdates();
        QQuickItem *none = find("selectNoneButton"), *all = find("selectAllButton");
        QVERIFY(none && all && shown(none) && shown(all));
        QTRY_VERIFY(find("updates-system") && none->mapToScene({0, 0}).y() > find("updates-system")->mapToScene({0, 0}).y());  // below the lists
        QVERIFY(QMetaObject::invokeMethod(none, "clicked"));
        QCoreApplication::processEvents();
        QVERIFY(!propOf("updateButton", "enabled").toBool());
        QVERIFY(!propOf("updateCheck-system:base-files", "checked").toBool());
        QVERIFY(click("updateButton"));
        QVERIFY(fp->calls.isEmpty() && debs->calls.isEmpty());
        QVERIFY(QMetaObject::invokeMethod(all, "clicked"));
        QCoreApplication::processEvents();
        QCOMPARE(updateButtonText(), QStringLiteral("Update 3 selected"));
        QVERIFY(propOf("updateButton", "enabled").toBool());
    }

    // The button updates only what is chosen.
    void the_button_updates_only_the_chosen()
    {
        openUpdates();
        QVERIFY(click("updateCheck-system:base-files"));
        QVERIFY(click("updateCheck-system:libfoo1"));
        QCoreApplication::processEvents();
        QVERIFY(click("updateButton"));
        QCOMPARE(fp->calls, QStringList{"update app/org.kde.krita/x86_64/stable"});
        QVERIFY(debs->calls.isEmpty());
    }

    // A chosen system update needs one left out: a question names it before anything runs.
    void a_needed_update_is_asked_about_first()
    {
        openUpdates();
        debs->plans.insert("libfoo1", {{"base-files", "13.8", "13.9", 70000}, {"libfoo1", "1.0", "2.0", 5000}});
        QVERIFY(click("updateCheck-system:base-files"));
        QCoreApplication::processEvents();
        QVERIFY(click("updateButton"));
        QTRY_VERIFY(shown(find("dependencyAsk")));
        const QStringList texts = shownTexts();
        QVERIFY2(texts.contains("Update base-files too?") || texts.join(' ').contains("base-files"), qPrintable(texts.join(" | ")));
        QVERIFY(fp->calls.isEmpty());
        QVERIFY(click("dependencyConfirm"));
        QTRY_VERIFY(!shown(find("dependencyAsk")));
        QTRY_COMPARE(fp->calls, QStringList{"update app/org.kde.krita/x86_64/stable"});
        fp->jobs.last()->finish(true, {});
        QTRY_COMPARE(fp->calls.size(), 2);  // the sweep: every app was chosen
        fp->jobs.last()->finish(true, {});
        QTRY_COMPARE(debs->calls.value(0), QStringLiteral("download"));  // both: the whole batch
    }

    void cancelling_the_question_runs_nothing()
    {
        openUpdates();
        debs->plans.insert("libfoo1", {{"base-files", "13.8", "13.9", 70000}, {"libfoo1", "1.0", "2.0", 5000}});
        QVERIFY(click("updateCheck-system:base-files"));
        QCoreApplication::processEvents();
        QVERIFY(click("updateButton"));
        QTRY_VERIFY(shown(find("dependencyAsk")));
        QVERIFY(click("dependencyCancel"));
        QTRY_VERIFY(!shown(find("dependencyAsk")));
        QVERIFY(fp->calls.isEmpty() && debs->calls.isEmpty());
        QVERIFY(propOf("updateButton", "enabled").toBool());
    }

    void a_choice_apt_cannot_do_says_why()
    {
        openUpdates();
        debs->planError = "These system updates can't be installed without the others. Choose all system updates, or none.";
        QVERIFY(click("updateCheck-system:base-files"));
        QCoreApplication::processEvents();
        QVERIFY(click("updateButton"));
        QTRY_VERIFY(shown(find("selectionProblemAsk")));
        QVERIFY(shownTexts().contains(debs->planError));
        QVERIFY(click("selectionProblemOk"));
        QTRY_VERIFY(!shown(find("selectionProblemAsk")));
        QVERIFY(fp->calls.isEmpty() && debs->calls.isEmpty());
    }

    // A long refusal (it names what would be removed) wraps inside the message bar instead of running
    // past the window's edge.
    void a_long_message_wraps_inside_the_bar()
    {
        openUpdates();
        QVERIFY(click("updateButton"));
        QTRY_VERIFY(!fp->jobs.isEmpty());
        for (int i = 0; i < 4 && debs->jobs.isEmpty(); ++i) {
            if (!fp->jobs.isEmpty() && !fp->jobs.last()->isFinished())
                fp->jobs.last()->finish(true);
            QCoreApplication::processEvents();
        }
        QTRY_VERIFY(!debs->jobs.isEmpty());
        const QString text = "These updates would remove solo-tool, other-tool and a-third-tool, so RoninHub won't install "
                             "them on their own. Leave out the update that needs this and try again.";
        debs->jobs.last()->finish(false, text);
        QTRY_VERIFY(shown(find("messageBar")));
        QQuickItem *bar = find("messageBar");
        QQuickItem *msg = find("messageText");
        QVERIFY(bar && msg);
        QCOMPARE(msg->property("text").toString(), text);
        QTRY_VERIFY(msg->property("lineCount").toInt() > 1);
        const QRectF b = bar->mapRectToScene(QRectF(0, 0, bar->width(), bar->height()));
        const QRectF m = msg->mapRectToScene(QRectF(0, 0, msg->width(), msg->height()));
        QVERIFY2(b.contains(m), qPrintable(QString("bar %1,%2 %3x%4 text %5,%6 %7x%8").arg(b.x()).arg(b.y()).arg(b.width()).arg(b.height())
                                               .arg(m.x()).arg(m.y()).arg(m.width()).arg(m.height())));
        QVERIFY(b.left() >= 0 && b.right() <= window->width());
    }

    // First open: the welcome covers the window (logo, title, one line, Continue); nothing else is reachable.
    void the_first_open_shows_the_welcome()
    {
        welcomeFile = welcomeDir.path() + "/" + QTest::currentTestFunction() + "/roninhub/welcome-seen";
        open(false);
        QTRY_VERIFY(shown(find("welcomePage")));
        const QStringList texts = textsIn(find("welcomePage"));
        QVERIFY2(texts.contains("Welcome to RoninOS"), qPrintable(texts.join(" | ")));
        QVERIFY2(texts.contains("With RoninHub you can install apps and keep your system up to date, all in one place."), qPrintable(texts.join(" | ")));
        QVERIFY(shown(find("welcomeLogo")));
        QVERIFY(shown(find("welcomeContinue")));
        QQuickItem *page = find("welcomePage");
        QCOMPARE(page->width(), window->width());
        QVERIFY(page->z() > find("sidebar")->z());
    }

    // audit 2026-12-15: a message (an install that failed, how the restart's update went) shown while
    // the welcome is up was hidden behind it. The message bar sits above the welcome.
    void a_message_shows_above_the_welcome()
    {
        welcomeFile = welcomeDir.path() + "/" + QTest::currentTestFunction() + "/roninhub/welcome-seen";
        open(false);
        QTRY_VERIFY(shown(find("welcomePage")));
        hub->install("org.blender.Blender", "flatpak");
        QTRY_VERIFY(!fp->jobs.isEmpty());
        fp->jobs.last()->finish(false, QStringLiteral("Couldn't install Blender."));
        QTRY_VERIFY(shown(find("messageBar")));
        QQuickItem *bar = find("messageBar"), *welcome = find("welcomePage");
        QCOMPARE(bar->parentItem(), welcome->parentItem());
        QVERIFY2(bar->z() > welcome->z(), qPrintable(QString("bar z %1, welcome z %2").arg(bar->z()).arg(welcome->z())));
    }

    // The restart question can't be answered "Restart now" while RoninHub is working (audit 2026-12-15).
    void restart_now_is_off_while_work_runs()
    {
        open(false);
        hub->install("org.blender.Blender", "flatpak");
        QTRY_VERIFY(!fp->jobs.isEmpty());
        QObject *ask = window->findChild<QObject *>(QStringLiteral("restartAsk"));
        QVERIFY(ask);
        QVERIFY(QMetaObject::invokeMethod(ask, "open"));
        QObject *confirm = nullptr;
        QTRY_VERIFY((confirm = window->findChild<QObject *>(QStringLiteral("restartConfirm"))));
        QTRY_VERIFY(!confirm->property("enabled").toBool());
        fp->jobs.last()->finish(true);
        QTRY_VERIFY(confirm->property("enabled").toBool());
    }

    // audit 2026-12-15: a tooltip took its text as rich text, so a name from outside (an app's own
    // name in "Restart your PC to finish installing ...") could draw markup. Tooltips show plain text.
    void restart_tooltips_show_names_as_plain_text()
    {
        open(false);
        const QString name = QStringLiteral("Restart your PC to finish installing <b>Evil</b> <img src=\"https://x.example/a.png\">");
        const QString file = home->path() + "/restart";
        QFile f(file);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(("boot-1\n" + name + "\n").toUtf8());
        f.close();
        hub->setRestartState(file, "boot-1");
        QCOMPARE(hub->restartReason(), name);
        QCoreApplication::processEvents();
        const QList<QObject *> tips = window->findChildren<QObject *>(QStringLiteral("restartTip"));
        QVERIFY2(tips.size() >= 2, qPrintable(QString::number(tips.size())));   // the sidebar's button and the rail's
        for (QObject *tip : tips) {
            QCOMPARE(tip->property("text").toString(), name);
            QObject *content = tip->property("contentItem").value<QObject *>();
            QVERIFY(content);
            QCOMPARE(content->property("textFormat").toInt(), 0);   // Text.PlainText
            QCOMPARE(content->property("text").toString(), name);
        }
    }

    // Continue opens the normal hub, on the page it was asked for, and is remembered.
    void continue_opens_the_hub()
    {
        welcomeFile = welcomeDir.path() + "/" + QTest::currentTestFunction() + "/roninhub/welcome-seen";
        open(false);
        window->setProperty("page", QStringLiteral("updates"));
        QTRY_VERIFY(shown(find("welcomePage")));
        QCOMPARE(window->property("updatesShown"), QVariant(false));   // under the welcome
        QVERIFY(click("welcomeContinue"));
        QTRY_VERIFY(!shown(find("welcomePage")));
        QCOMPARE(window->property("page").toString(), QStringLiteral("updates"));
        QCOMPARE(window->property("updatesShown"), QVariant(true));    // no "Updates available" over it
        window->setProperty("page", QStringLiteral("library"));
        QCOMPARE(window->property("updatesShown"), QVariant(false));
        QVERIFY(QFile::exists(welcomeFile));
    }

    // Once seen, RoninHub opens straight to the hub.
    void a_later_open_skips_the_welcome()
    {
        welcomeFile = welcomeDir.path() + "/" + QTest::currentTestFunction() + "/roninhub/welcome-seen";
        open(false);
        QVERIFY(click("welcomeContinue"));
        open(false);
        QVERIFY(!shown(find("welcomePage")));
        QVERIFY(shown(find("sidebar")));
    }

    // While it updates, each row says how far it is: Waiting, a percent, then Ready at restart.
    void rows_say_how_far_they_are()
    {
        openUpdates();
        QVERIFY(click("updateButton"));
        QCoreApplication::processEvents();
        QVERIFY(!propOf("updateButton", "enabled").toBool());
        QVERIFY(!shown(find("updateCheck-system:base-files")));
        const QStringList sys = textsIn(find("updates-system") ? find("updates-system") : window->contentItem());
        QVERIFY2(sys.contains("Waiting"), qPrintable(sys.join(" | ")));
        fp->jobs.last()->reportProgress(30, {});
        QCoreApplication::processEvents();
        QVERIFY2(textsIn(find("updates-apps") ? find("updates-apps") : window->contentItem()).contains("30%"), qPrintable(textsIn(find("updates-apps") ? find("updates-apps") : window->contentItem()).join(" | ")));
    }

    // After Update all, Check now works again without restarting RoninHub.
    void check_now_works_after_update_all()
    {
        open(false);
        window->setProperty("page", QStringLiteral("updates"));
        QCoreApplication::processEvents();
        QSignalSpy done(hub, &Hub::updatesRefreshed);
        hub->updateAll();
        QTRY_VERIFY(!fp->jobs.isEmpty());          // the apps' update: fake jobs finish when told
        fp->jobs.last()->finish(true, {});
        QTRY_COMPARE(hub->property("updatesState").toString(), QStringLiteral("done"));
        QCoreApplication::processEvents();
        QQuickItem *check = find("checkButton");
        QVERIFY(check);
        QVERIFY(check->property("enabled").toBool());
    }

    // The Drivers card sits between RoninOS and Apps and shows even with no updates; Install on a
    // recommended driver installs it.
    void drivers_page_shows_the_cards()
    {
        open(false, "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA102 [GeForce RTX 3080] [10de:2206] (rev a1)\n"
                    "\tKernel driver in use: nouveau\n");
        window->setProperty("page", QStringLiteral("drivers"));
        QCoreApplication::processEvents();
        QQuickItem *card = find("drivers-card");
        QVERIFY(card && shown(card));
        const QStringList texts = shownTexts();
        for (const char *t : {"Drivers", "For this PC's graphics card", "NVIDIA driver", "Recommended",
                              "For your GeForce RTX 3080 · better games and video", "In use: nouveau (open source, basic)",
                              "Will install: NVIDIA 1 (open kernel modules)"})
            QVERIFY2(texts.contains(QString::fromUtf8(t)), t);
        // read out by a screen reader as shown
        QQuickItem *willInstall = find("driverWillInstall0");
        QVERIFY(willInstall && shown(willInstall));
        QCOMPARE(accessibleName(willInstall), QStringLiteral("Will install: NVIDIA 1 (open kernel modules)"));
        QQuickItem *inUse = find("driverInUse0");
        QVERIFY(inUse && shown(inUse));
        QCOMPARE(accessibleName(inUse), QStringLiteral("In use: nouveau (open source, basic)"));
        // the two lines stay inside their row, above the next one
        QQuickItem *row = willInstall;
        while (row && row->parentItem() && row->parentItem()->objectName() != "driverRow0")
            row = row->parentItem();
        QVERIFY(row && row->parentItem());
        const QRectF inRow = willInstall->mapRectToItem(row->parentItem(), willInstall->boundingRect());
        QVERIFY2(inRow.bottom() <= row->parentItem()->height(), qPrintable(QString::number(inRow.bottom()) + " > " + QString::number(row->parentItem()->height())));
        QQuickItem *install = find("driverInstall0");
        QVERIFY(install && shown(install));
        QCOMPARE(install->property("text").toString(), QStringLiteral("Install"));
        QVERIFY(QMetaObject::invokeMethod(install, "clicked"));
        QVERIFY(debs->calls.contains("driver nvidia"));
    }
    // The owner's PC 2026-12-19: which driver runs, with its modules, and the other branch the card
    // runs, with a Switch button.
    void drivers_page_offers_the_other_branch()
    {
        open(false);
        debs->candidates["roninos-nvidia"] = "620.70.10+5";
        debs->candidates["roninos-nvidia-legacy"] = "580.196.11+5";
        debs->installedList.insert("roninos-nvidia", "620.70.10+5");
        auto *machine = new FakeMachine;
        machine->lspciText = "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA102 [GeForce RTX 3080] [10de:2206] (rev a1)\n"
                             "\tKernel driver in use: nvidia\n";
        machine->nvidia = "620.70.10";
        hub->setMachine(machine);
        hub->load();
        window->setProperty("page", QStringLiteral("drivers"));
        QCoreApplication::processEvents();
        const QStringList texts = shownTexts();
        for (const char *t : {"In use: NVIDIA 620.70.10 (open kernel modules)", "Drivers for this card",
                              "NVIDIA 620.70.10 (open kernel modules)", "NVIDIA 580.196.11 (proprietary kernel modules)"})
            QVERIFY2(texts.contains(QString::fromUtf8(t)), t);
        // the one in use has no button; the other switches to it
        QQuickItem *current = find("driverSwitch0_nvidia");
        QVERIFY(!current || !shown(current));
        QQuickItem *other = find("driverSwitch0_nvidia-legacy");
        QVERIFY(other && shown(other));
        QCOMPARE(other->property("text").toString(), QStringLiteral("Switch"));
        QVERIFY(QMetaObject::invokeMethod(other, "clicked"));
        QVERIFY2(debs->calls.contains("driver nvidia-legacy"), qPrintable(debs->calls.join(", ")));
        // the list stays inside its frame
        QQuickItem *row = other;
        while (row && row->objectName() != "driverChoices0")
            row = row->parentItem();
        QVERIFY(row);
        const QRectF inRow = other->mapRectToItem(row, other->boundingRect());
        QVERIFY2(inRow.bottom() <= row->height(), qPrintable(QString::number(inRow.bottom()) + " > " + QString::number(row->height())));
    }
    void no_graphics_card_no_drivers_card()
    {
        open(false);
        window->setProperty("page", QStringLiteral("drivers"));
        QCoreApplication::processEvents();
        QQuickItem *card = find("drivers-card");
        QVERIFY(!card || !shown(card));
        QVERIFY(shown(find("driversEmpty")));
    }
    void updates_page_has_no_drivers_card()
    {
        open(false, "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA102 [GeForce RTX 3080] [10de:2206] (rev a1)\n"
                    "\tKernel driver in use: nouveau\n");
        window->setProperty("page", QStringLiteral("updates"));
        QCoreApplication::processEvents();
        QVERIFY(!find("updates-drivers"));
        QVERIFY(!shownTexts().contains("NVIDIA driver"));
    }

    // The This PC pages (spec 2026-12-11-roninhub-desktop-settings).
    void sidebar_has_store_and_this_pc_groups()
    {
        open(false);
        for (const char *n : {"nav-discover", "nav-library", "nav-updates", "nav-desktop", "nav-drivers", "nav-disks", "nav-settings", "nav-about", "nav-extras"})
            QVERIFY2(shown(find(n)), n);
        QVERIFY(shownTexts().contains("This PC"));
        QVERIFY(QMetaObject::invokeMethod(find("nav-settings"), "clicked"));
        QCOMPARE(window->property("page").toString(), QStringLiteral("settings"));
    }
    // Owner, 29 Dec: in KDE, GNOME or with another shell, what is only for RoninOS's desktop isn't offered.
    void another_desktop_has_no_desktop_page_and_no_plugins()
    {
        session = "KDE";
        open(false);
        for (const char *n : {"nav-discover", "nav-library", "nav-updates", "nav-drivers", "nav-disks", "nav-settings", "nav-about"})
            QVERIFY2(shown(find(n)), n);
        for (const char *n : {"nav-desktop", "nav-extras"})
            QVERIFY2(!find(n), n);
        for (const char *page : {"desktop", "extras"}) {   // roninhub --page desktop
            window->setProperty("page", QStringLiteral("library"));
            window->setProperty("page", QString::fromLatin1(page));
            QCOMPARE(window->property("page").toString(), QStringLiteral("discover"));
        }
        QVERIFY(QMetaObject::invokeMethod(find("searchButton"), "clicked"));
        QTRY_VERIFY(find("searchPage-settings"));
        for (const char *word : {"", "desktop", "plugins", "theme", "wallpaper"}) {
            find("searchField")->setProperty("text", QString::fromLatin1(word));
            QCoreApplication::processEvents();
            QVERIFY2(!find("searchPage-desktop") && !find("searchPage-extras"), word);
        }
    }
    void another_desktop_has_no_setting_of_the_shell()
    {
        for (const QByteArray &where : {QByteArray("KDE"), QByteArray("Hyprland")}) {
            session = where;
            open(false);
            window->setProperty("page", QStringLiteral("settings"));
            QTRY_VERIFY(shown(find("switch-autologin")));
            for (const char *n : {"switch-notifyUpdates", "lockTime", "systemSettings"})
                QCOMPARE(shown(find(n)), where == "Hyprland");
            for (const char *t : {"Notify me about updates", "Lock the screen after", "Mouse, keyboard, screens, sound and network are in the Settings app."})
                QCOMPARE(shownTexts().contains(QString::fromUtf8(t)), where == "Hyprland");
        }
    }
    void the_desktop_page_goes_and_comes_with_the_shell()
    {
        open(false);
        window->setProperty("page", QStringLiteral("desktop"));
        QVERIFY(shown(find("nav-desktop")) && shown(find("nav-extras")));
        cmd->exitCode = 1;
        desktop->lookForShell();
        desktop->lookForShell();   // asked twice at once is one silence
        QCOMPARE(window->property("page").toString(), QStringLiteral("desktop"));
        QTRY_COMPARE_WITH_TIMEOUT(window->property("page").toString(), QStringLiteral("discover"), 8000);
        QTRY_VERIFY(!find("nav-desktop") && !find("nav-extras"));
        cmd->exitCode = 0;
        desktop->lookForShell();
        QTRY_VERIFY(shown(find("nav-desktop")) && shown(find("nav-extras")));
    }
    // The shell slow, or starting again, with the person on one of its pages: they stay, and nothing goes from the side.
    // Gone for longer, the options go; they come back by themselves when it answers.
    void a_slow_or_restarting_shell_sends_nobody_away_data()
    {
        QTest::addColumn<QString>("page");
        QTest::newRow("Desktop") << QStringLiteral("desktop");
        QTest::newRow("Plugins & Themes") << QStringLiteral("extras");
    }
    void a_slow_or_restarting_shell_sends_nobody_away()
    {
        QFETCH(QString, page);
        open(false);
        window->setProperty("page", page);
        QSignalSpy moved(window, SIGNAL(pageChanged()));
        QSignalSpy here(desktop, &DesktopSettings::hereChanged);
        const auto stays = [&] { return desktop->here() && moved.isEmpty() && here.isEmpty() && shown(find("nav-desktop")) && shown(find("nav-extras")); };
        cmd->answersIn = 3000;   // slow, and answers
        desktop->lookForShell();
        QTest::qWait(3500);
        QVERIFY(stays());
        cmd->answersIn = 9000;   // one answer too late
        desktop->lookForShell();
        QTest::qWait(5500);
        QVERIFY(stays());
        cmd->answersIn = 0;
        QTest::qWait(5500);      // asked again by itself
        QVERIFY(stays());
        cmd->exitCode = 1;       // starting again: nobody there for 3 s
        desktop->lookForShell();
        QTest::qWait(3000);
        QVERIFY(stays());
        cmd->exitCode = 0;
        QTest::qWait(3500);
        QVERIFY(stays());
        cmd->exitCode = 1;       // gone
        desktop->lookForShell();
        QTRY_COMPARE_WITH_TIMEOUT(window->property("page").toString(), QStringLiteral("discover"), 8000);
        QTRY_VERIFY(!find("nav-desktop") && !find("nav-extras"));
        cmd->exitCode = 0;       // back, and nobody touches the window
        QTRY_VERIFY_WITH_TIMEOUT(shown(find("nav-desktop")) && shown(find("nav-extras")), 13000);
        QCOMPARE(window->property("page").toString(), QStringLiteral("discover"));
    }
    // "About this System": the logo centred on top, then software, then hardware.
    static SystemReading laptop()
    {
        const auto file = [](const QString &path) {
            QFile f(QStringLiteral(FIXTURES "/") + path);
            return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
        };
        SystemReading r;
        r.osRelease = file("os/roninos-os-release");
        r.kernel = "7.4.0-roninos";
        r.hyprctl = file("hyprland/version.txt");
        r.waylandDisplay = "wayland-1";
        r.cpuinfo = file("machines/laptop-hybrid/cpuinfo");
        r.meminfo = file("machines/laptop-hybrid/meminfo");
        r.lspci = file("machines/laptop-hybrid/lspci");
        r.vendor = "To Be Filled By O.E.M.";
        r.product = file("machines/laptop-hybrid/product_name");
        r.productVersion = file("machines/laptop-hybrid/product_version");
        return r;
    }
    void openAbout(int width, int height)
    {
        reading = laptop();
        open(false);
        window->resize(width, height);
        QVERIFY(QMetaObject::invokeMethod(find("nav-about"), "clicked"));
        QCOMPARE(window->property("page").toString(), QStringLiteral("about"));
        QTRY_VERIFY(shownTexts().contains("7.4.0-roninos"));
        QTest::qWait(100);
    }
    void about_shows_the_logo_then_software_then_hardware()
    {
        openAbout(1280, 800);
        const QStringList texts = shownTexts();
        for (const char *t : {"About this System", "Software", "Hardware", "0.1 (experimental)", "0.57.2", "Wayland", "16 GB",
                              "Intel Iris Xe Graphics\nGeForce RTX 3050 Mobile", "Not available"})
            QVERIFY2(texts.contains(QString::fromUtf8(t)), t);
        QQuickItem *page = find("aboutPage"), *logo = find("aboutLogo"), *software = find("aboutSoftware"), *hardware = find("aboutHardware");
        QVERIFY(shown(page) && shown(logo) && shown(software) && shown(hardware));
        const auto rect = [](QQuickItem *i) { return i->mapRectToScene(QRectF(0, 0, i->width(), i->height())); };
        QVERIFY(rect(logo).center().y() + 50 <= rect(software).top());   // 100 px tall as drawn
        QVERIFY(rect(software).bottom() <= rect(hardware).top());
        QVERIFY(qAbs(rect(logo).center().x() - rect(software).center().x()) <= 0.5);
        QVERIFY(qAbs(rect(logo).center().x() - rect(hardware).center().x()) <= 0.5);
    }
    // a PC with one graphics card and short names: all of it in sight at the default size
    void about_fits_the_default_window()
    {
        reading = laptop();
        reading.lspci = reading.lspci.section("\n", 0, 1);
        reading.productVersion = "1.0";
        open(false);
        window->resize(1280, 800);
        window->setProperty("page", QStringLiteral("about"));
        QTRY_VERIFY(shownTexts().contains("7.4.0-roninos"));
        QTest::qWait(100);
        QQuickItem *page = find("aboutPage");
        QVERIFY2(page->property("contentHeight").toReal() <= page->height(),
                 qPrintable(QStringLiteral("%1 > %2").arg(page->property("contentHeight").toReal()).arg(page->height())));
    }
    // long names wrap inside the card, in the narrowest window too
    void about_texts_stay_inside_their_cards()
    {
        for (int width : {1280, 720}) {
            openAbout(width, 560);
            int texts = 0;
            for (const char *name : {"aboutSoftware", "aboutHardware"}) {
                QQuickItem *card = find(name);
                QList<QQuickItem *> todo{card};
                while (!todo.isEmpty()) {
                    QQuickItem *i = todo.takeLast();
                    todo << i->childItems();
                    if (!i->property("text").isValid() || !shown(i))
                        continue;
                    ++texts;
                    const QRectF r = i->mapRectToItem(card, QRectF(0, 0, i->width(), i->height()));
                    QVERIFY2(r.left() >= 16 && r.right() <= card->width() - 16 && r.bottom() <= card->height(), qPrintable(i->property("text").toString()));
                    QVERIFY2(i->property("contentWidth").toReal() <= i->width() + 0.5, qPrintable(i->property("text").toString()));
                    QVERIFY2(!i->property("truncated").toBool(), qPrintable(i->property("text").toString()));
                }
            }
            QCOMPARE(texts, 22);   // with the two titles
        }
    }
    // The looks sit in one horizontal row (the owner's choice), every card whole; only a very
    // narrow window makes the row slide.
    void looks_are_one_horizontal_row()
    {
        open(false);
        window->resize(1280, 800);
        window->setProperty("page", QStringLiteral("desktop"));
        QCoreApplication::processEvents();
        QTest::qWait(100);
        QList<qreal> ys;
        for (QQuickItem *i : items())
            if (i->objectName() == "lookCard" && shown(i)) {
                ys << i->mapToScene(QPointF(0, 0)).y();
                QVERIFY2(i->width() >= 140, qPrintable(QString::number(i->width())));
            }
        QCOMPARE(ys.size(), 6);
        for (qreal y : ys)
            QCOMPARE(y, ys.first());
        QQuickItem *row = find("lookRow");
        QVERIFY(row && shown(row));
        // all of them whole in the width: none cut at the edge
        QVERIFY2(row->property("contentWidth").toReal() <= row->width() + 0.5,
                 qPrintable(QString("%1 > %2").arg(row->property("contentWidth").toReal()).arg(row->width())));
        // only a very narrow window makes the row slide
        window->resize(720, 800);
        QTest::qWait(100);
        QVERIFY(row->property("contentWidth").toReal() > row->width());
    }

    void desktop_page_shows_every_look_folder_and_the_switches()
    {
        open(false);
        window->setProperty("page", QStringLiteral("desktop"));
        QCoreApplication::processEvents();
        int cards = 0;
        for (QQuickItem *i : items())
            if (i->objectName() == "lookCard" && shown(i))
                ++cards;
        QCOMPARE(cards, 6);
        for (const char *n : {"switch-snapAssist", "switch-seeThrough", "switch-animations", "mode-dark",
                              "mode-light", "advancedSettings", "resetDesktop"})
            QVERIFY2(shown(find(n)), n);
        QVERIFY(find("switch-snapAssist")->property("checked").toBool());
        QVERIFY(shown(find("switch-dynamicTiling")));
        QVERIFY(!find("switch-dynamicTiling")->property("checked").toBool());
        const QStringList texts = shownTexts();
        for (const char *t : {"Look", "Mode", "Windows", "Snap Assist", "Dynamic tiling", "See-through windows in the back",
                              "Animations", "Advanced settings", "Back to RoninOS default"})
            QVERIFY2(texts.contains(QString::fromUtf8(t)), t);
        QVERIFY(!find("switch-overview"));  // the Windows key always opens the app launcher
        for (const QString &t : texts)
            QVERIFY2(!t.contains("Overview"), qPrintable(t));
    }
    void clicking_a_look_applies_it()
    {
        open(false);
        window->setProperty("page", QStringLiteral("desktop"));
        QCoreApplication::processEvents();
        QQuickItem *islands = nullptr;
        for (QQuickItem *i : items())
            if (i->objectName() == "lookCard" && i->property("lookId").toString() == "islands")
                islands = i;
        QVERIFY(islands);
        QVERIFY(QMetaObject::invokeMethod(islands, "clicked"));
        QCoreApplication::processEvents();
        islands = nullptr;  // the cards are rebuilt from the new state
        for (QQuickItem *i : items())
            if (i->objectName() == "lookCard" && i->property("lookId").toString() == "islands")
                islands = i;
        QVERIFY(islands && islands->property("current").toBool());
        QVERIFY(QMetaObject::invokeMethod(find("switch-snapAssist"), "clicked"));
        QVERIFY(!desktop->snapAssist());
        QVERIFY(QMetaObject::invokeMethod(find("advancedSettings"), "clicked"));
        QVERIFY(cmd->calls.contains("dms ipc call settings openWith personalization"));
    }
    // audit 2026-12-15: light/dark and "Back to RoninOS default" said they were done even when the
    // change failed. A change that wasn't saved says so, and nothing claims it worked.
    void a_desktop_change_that_fails_never_says_it_worked()
    {
        open(false);
        window->setProperty("page", QStringLiteral("desktop"));
        QCoreApplication::processEvents();
        cmd->exitCode = 1;   // Dux Shell can't be asked
        // and its saved state can't be written: a file stands where its folder goes
        QDir().mkpath(home->path() + "/.local/state");
        QFile blocker(home->path() + "/.local/state/dms");
        QVERIFY(blocker.open(QIODevice::WriteOnly));
        blocker.close();
        QVERIFY(QMetaObject::invokeMethod(find("mode-light"), "clicked"));
        QCoreApplication::processEvents();
        QTRY_VERIFY(shown(find("confirmBar")));
        QCOMPARE(find("confirmText")->property("text").toString(), QStringLiteral("That change couldn't be saved, so your settings are as they were."));
        QVERIFY(!find("confirmBar")->property("ok").toBool());
        QVERIFY(desktop->mode() != QStringLiteral("light"));  // not switched
        QVERIFY(QMetaObject::invokeMethod(find("resetDesktop"), "clicked"));
        QCoreApplication::processEvents();
        const QString after = find("confirmText")->property("text").toString();
        QVERIFY2(after != QStringLiteral("RoninOS's desktop is back"), qPrintable(after));
        QVERIFY(!find("confirmBar")->property("ok").toBool());
    }
    // Under the looks, one row of colour themes; a click applies one and the
    // look stays as it was.
    void clicking_a_colour_theme_applies_it()
    {
        open(false);
        window->setProperty("page", QStringLiteral("desktop"));
        QCoreApplication::processEvents();
        auto card = [this](const QString &id) -> QQuickItem * {
            for (QQuickItem *i : items())
                if (i->objectName() == "themeCard" && i->property("lookId").toString() == id)
                    return i;
            return nullptr;
        };
        QList<QQuickItem *> cards;  // left to right, as shown
        for (QQuickItem *i : items())
            if (i->objectName() == "themeCard")
                cards << i;
        std::sort(cards.begin(), cards.end(), [](QQuickItem *a, QQuickItem *b) { return a->x() < b->x(); });
        QStringList ids;
        for (QQuickItem *i : cards)
            ids << i->property("lookId").toString();
        QCOMPARE(ids, QStringList({"roninos", "void", "adwaita", "neon-dream", "sky"}));
        QVERIFY(shownTexts().contains("Colours"));
        for (const QString &t : shownTexts())
            QVERIFY2(!t.startsWith("Colours from"), qPrintable(t));
        QVERIFY(find("themeRow")->mapToScene({}).y() > find("lookRow")->mapToScene({}).y());
        QVERIFY(card("roninos")->property("current").toBool());
        QVERIFY(QMetaObject::invokeMethod(card("void"), "clicked"));
        QCoreApplication::processEvents();
        QVERIFY(card("void")->property("current").toBool());
        QVERIFY(!card("roninos")->property("current").toBool());
        QVERIFY(desktop->looks().first().toMap().value("current").toBool());  // Ronin look still on
    }
    // While dynamic tiling is on, Snap Assist is off and can't be switched; the user's own choice
    // (snap-assist.off) stays and shows again once tiling goes off.
    void snap_assist_is_off_while_tiling_is_on()
    {
        open(false);
        window->setProperty("page", QStringLiteral("desktop"));
        QCoreApplication::processEvents();
        QQuickItem *snap = find("switch-snapAssist");
        QVERIFY(snap->property("checked").toBool() && snap->property("enabled").toBool());
        QVERIFY(QMetaObject::invokeMethod(find("switch-dynamicTiling"), "clicked"));
        QTRY_VERIFY(desktop->dynamicTiling());
        QTRY_VERIFY(!snap->property("checked").toBool());
        QVERIFY(!snap->property("enabled").toBool());
        QVERIFY(shownTexts().contains("Off while dynamic tiling is on"));
        QVERIFY(desktop->snapAssist());  // the user's choice is untouched
        QVERIFY(QMetaObject::invokeMethod(find("switch-dynamicTiling"), "clicked"));
        QTRY_VERIFY(!desktop->dynamicTiling());
        QTRY_VERIFY(snap->property("checked").toBool() && snap->property("enabled").toBool());
        QVERIFY(!shownTexts().contains("Off while dynamic tiling is on"));
    }
    void settings_page_shows_startup_default_apps_and_login()
    {
        open(false);
        window->setProperty("page", QStringLiteral("settings"));
        QCoreApplication::processEvents();
        for (const char *c : {"browser", "files", "terminal", "text", "documents", "archives", "videos", "images", "music"})
            QVERIFY2(shown(find(QStringLiteral("defaultApp-") + c)), c);
        for (const char *n : {"startup-com.discordapp.Discord", "addStartupApp", "switch-notifyUpdates", "switch-autologin", "lockTime",
                              "systemSettings"})
            QVERIFY2(shown(find(n)), n);
        const QStringList texts = shownTexts();
        for (const char *t : {"Open when the PC starts", "Discord", "Starts hidden in the tray", "Default apps", "Web browser",
                              "Notify me about updates", "Log in without a password", "Lock the screen after"})
            QVERIFY2(texts.contains(QString::fromUtf8(t)), t);
        QVERIFY(QMetaObject::invokeMethod(find("switch-autologin"), "clicked"));
        QCOMPARE(debs->calls, QStringList{"autologin on"});
        QVERIFY(QMetaObject::invokeMethod(find("systemSettings"), "clicked"));
        QVERIFY(cmd->calls.contains("dms ipc call settings open"));
    }
    static QList<Disk> someDisks()
    {
        Disk main, games, windows, locked, away;
        main.uuid = "main"; main.name = "RoninOS"; main.fstype = "btrfs"; main.mountPoint = "/"; main.size = 1000000000000; main.free = 412000000000; main.system = true;
        games.uuid = "games"; games.name = "My Games"; games.fstype = "ext4"; games.mountPoint = "/media/My-Games"; games.size = 2000000000000; games.free = 1600000000000; games.atStart = true;
        windows.uuid = "win"; windows.name = "Windows"; windows.fstype = "ntfs"; windows.size = 500000000000;
        locked.uuid = "lock"; locked.name = "1 TB disk"; locked.fstype = "crypto_LUKS"; locked.size = 1000000000000; locked.encrypted = true;
        away.uuid = "away"; away.name = "Backup"; away.fstype = "ext4"; away.missing = away.atStart = true;
        return {main, games, windows, locked, away};
    }
    void disks_page_mounts_and_sets_what_mounts_at_start()
    {
        disks = someDisks();
        open(false);
        window->setProperty("page", QStringLiteral("disks"));
        QTRY_VERIFY(shown(find("diskButton-win")));
        const QStringList texts = shownTexts();
        for (const char *t : {"RoninOS", "412 GB free of 1 TB · RoninOS uses this disk", "My Games", "1.6 TB free of 2 TB", "500 GB · Not mounted",
                              "1 TB · Encrypted. Unlock it in the Disks app.", "Not connected"})
            QVERIFY2(texts.contains(QString::fromUtf8(t)), t);
        // RoninOS's own disk has no controls; one that isn't connected can only be forgotten
        QVERIFY(!shown(find("diskButton-main")) && !shown(find("diskAtStart-main")));
        QVERIFY(shown(find("diskAtStart-away")) && !shown(find("diskButton-away")));
        QVERIFY(!shown(find("diskAtStart-lock")));
        QCOMPARE(find("diskButton-win")->property("text").toString(), QStringLiteral("Mount"));
        QVERIFY(QMetaObject::invokeMethod(find("diskButton-win"), "clicked"));
        QCOMPARE(diskHelper->calls, QStringList{"mount win"});
        // while it works nothing else can be asked; a failure stays on its row
        QVERIFY(!find("diskButton-games")->isEnabled());
        diskHelper->jobs.last()->finish(false, "Windows didn't shut down fully.");
        QTRY_VERIFY(shown(find("diskProblem-win")));
        QCOMPARE(find("diskButton-win")->property("text").toString(), QStringLiteral("Try again"));
        QVERIFY(QMetaObject::invokeMethod(find("diskAtStart-games"), "clicked"));
        QCOMPARE(diskHelper->calls.last(), QStringLiteral("at-start games off"));
        diskHelper->jobs.last()->finish(false, "no");
        QTRY_VERIFY(find("diskAtStart-games")->isEnabled());
        QVERIFY(find("diskAtStart-games")->property("checked").toBool());
        QVERIFY(QMetaObject::invokeMethod(find("diskButton-games"), "clicked"));
        QCOMPARE(diskHelper->calls.last(), QStringLiteral("unmount games"));
        diskHelper->jobs.last()->finish(true);
        QTRY_VERIFY(find("diskButton-lock")->isEnabled());
        QVERIFY(QMetaObject::invokeMethod(find("diskButton-lock"), "clicked"));
        QVERIFY(cmd->calls.contains("gio launch /usr/share/applications/org.gnome.DiskUtility.desktop"));
        disks.clear();
    }
    void settings_choose_where_new_apps_install()
    {
        disks = someDisks();
        open(false);
        window->setProperty("page", QStringLiteral("settings"));
        QQuickItem *box = find("appsDisk");
        QVERIFY(shown(box));
        QCOMPARE(box->property("displayText").toString(), QStringLiteral("This PC's main disk"));
        QTRY_COMPARE(box->property("count").toInt(), 4);   // not the encrypted one
        auto *popup = box->property("popup").value<QObject *>();
        QVERIFY(QMetaObject::invokeMethod(popup, "open"));
        QTRY_VERIFY(find("option-games"));
        QVERIFY(find("option-games")->isEnabled());
        QVERIFY(!find("option-win")->isEnabled());
        QVERIFY(shownTexts().contains("Can't hold apps: it uses a Windows format"));
        QVERIFY(QMetaObject::invokeMethod(box, "activated", Q_ARG(int, 1)));
        QCOMPARE(diskHelper->calls.size(), 1);
        QVERIFY(diskHelper->calls.first().startsWith("apps "));
        disks.clear();
    }
    // The list is read again every time the page shows: the box went back to its first choice.
    void settings_show_the_chosen_disk_after_reading_the_disks()
    {
        QTemporaryDir state;
        QFile f(state.path() + "/apps-disk");
        QVERIFY(f.open(QIODevice::WriteOnly) && f.write("games\n") > 0);
        f.close();
        const QByteArray before = qgetenv("RONINHUB_STATE_DIR");
        qputenv("RONINHUB_STATE_DIR", QFile::encodeName(state.path()));
        const auto back = qScopeGuard([before, this] { before.isEmpty() ? qunsetenv("RONINHUB_STATE_DIR") : qputenv("RONINHUB_STATE_DIR", before); disks.clear(); });
        disks = someDisks();
        open(false);
        window->setProperty("page", QStringLiteral("settings"));
        QQuickItem *box = find("appsDisk");
        QTRY_COMPARE(box->property("count").toInt(), 4);
        QTRY_COMPARE(box->property("displayText").toString(), QStringLiteral("My Games"));
    }
    // At the lowest window every page stays above the foot, also when it holds Restart, and in the rail too.
    void the_sidebar_fits_the_lowest_window()
    {
        open(false);
        const auto fits = [this] {
            QQuickItem *last = find("nav-about"), *card = find("thisPc");
            return last->mapToScene(QPointF(0, last->height())).y() <= card->mapToScene(QPointF(0, 0)).y();
        };
        window->resize(1100, 560);
        QTRY_COMPARE(find("sidebar")->height(), 560.0);
        QTRY_VERIFY(shown(find("thisPc")) && fits());
        QFile restart(home->path() + "/restart");
        QVERIFY(restart.open(QIODevice::WriteOnly));
        restart.write("boot-1\nRestart your PC to finish");
        restart.close();
        hub->setRestartState(restart.fileName(), "boot-1");
        QTRY_VERIFY(shown(find("restartButton")));
        QTRY_VERIFY(fits());
        window->resize(900, 560);
        QTRY_VERIFY(shown(find("thisPcRail")));
        QTRY_VERIFY(find("nav-about")->mapToScene(QPointF(0, find("nav-about")->height())).y() <= find("thisPcRail")->mapToScene(QPointF(0, 0)).y());
        window->resize(1100, 800);
        QTRY_COMPARE(find("nav-about")->height(), 38.0);
    }
    void sidebar_is_a_rail_below_960()
    {
        open(false);
        window->resize(900, 700);
        QCoreApplication::processEvents();
        QTRY_COMPARE(find("sidebar")->width(), 72.0);
        QVERIFY(!shown(find("navLabel-discover")));
        QVERIFY(shown(find("nav-desktop")));
        window->resize(1280, 800);
        QTRY_COMPARE(find("sidebar")->width(), 248.0);
        QVERIFY(shown(find("navLabel-discover")));
    }
    // No text runs into another or out of the window, on any page, from 720 px to wide.
    // No text is drawn under a button, a switch or a drop-down that is not its own.
    void no_text_under_a_control_from_720_to_1600()
    {
        open(false, "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA102 [GeForce RTX 3080] [10de:2206] (rev a1)\n"
                    "\tKernel driver in use: nouveau\n");
        QStringList problems;
        for (int w : {720, 900, 1100, 1200, 1300, 1600}) {
            window->resize(w, 800);
            for (const char *page : {"discover", "library", "updates", "desktop", "drivers", "disks", "settings", "about", "extras"}) {
                window->setProperty("page", QString::fromLatin1(page));
                QCoreApplication::processEvents();
                QTest::qWait(150);
                auto onScreen = [](QQuickItem *i, QRectF r) {
                    r = i->mapRectToScene(r);
                    for (QQuickItem *a = i->parentItem(); a; a = a->parentItem())
                        if (a->clip())
                            r = r.intersected(a->mapRectToScene(QRectF(0, 0, a->width(), a->height())));
                    return r;
                };
                QList<QQuickItem *> controls;
                for (QQuickItem *i : items())
                    if (shown(i) && (i->inherits("QQuickAbstractButton") || i->inherits("QQuickComboBox")) && i->width() < w * 0.45)
                        controls << i;
                for (QQuickItem *t : items()) {
                    if (!shown(t) || !t->inherits("QQuickText") || t->property("text").toString().isEmpty())
                        continue;
                    // where the letters are: the painted width from the item's left edge
                    const qreal painted = t->property("elide").toInt() == Qt::ElideNone ? t->property("contentWidth").toReal()
                                                                                         : qMin(t->width(), t->property("contentWidth").toReal());
                    const QRectF r = onScreen(t, QRectF(0, 0, painted, t->height()));
                    if (t->property("text").toString().startsWith("A note") && w == 1200)
                        qWarning() << "DBG text" << r << painted << t->width() << t->property("contentWidth") << t->property("elide") << controls.size();
                    if (r.isEmpty())
                        continue;
                    for (QQuickItem *c : std::as_const(controls)) {
                        if (c->objectName() == "switch-notifyUpdates" && w == 1200)
                            qWarning() << "DBG ctl" << onScreen(c, QRectF(0, 0, c->width(), c->height()));
                        bool own = false;
                        for (QQuickItem *a = t; a; a = a->parentItem())
                            own = own || a == c;
                        if (own)
                            continue;
                        const QRectF cr = onScreen(c, QRectF(0, 0, c->width(), c->height()));
                        if (r.adjusted(1, 1, -1, -1).intersects(cr.adjusted(1, 1, -1, -1)))
                            problems << QStringLiteral("%1 @%2: \"%3\" under %4").arg(page).arg(w)
                                            .arg(t->property("text").toString(), c->objectName().isEmpty() ? QString::fromLatin1(c->metaObject()->className()) : c->objectName());
                    }
                }
            }
        }
        problems.removeDuplicates();
        QVERIFY2(problems.isEmpty(), qPrintable(problems.join("\n")));
    }

    void nothing_overlaps_from_720_to_1600()
    {
        open(false, "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA102 [GeForce RTX 3080] [10de:2206] (rev a1)\n"
                    "\tKernel driver in use: nouveau\n");
        QCOMPARE(window->minimumWidth(), 720);
        for (int w : {720, 1100, 1200, 1300, 1600}) {
            window->resize(w, 800);
            for (const char *page : {"discover", "library", "updates", "desktop", "drivers", "disks", "settings", "about", "extras"}) {
                window->setProperty("page", QString::fromLatin1(page));
                QCoreApplication::processEvents();
                QTest::qWait(150);  // layouts and animations settle
                QList<QPair<QRectF, QString>> texts;
                for (QQuickItem *i : items()) {
                    if (!shown(i) || i->width() <= 0 || i->property("text").toString().isEmpty() || !i->inherits("QQuickText"))
                        continue;
                    // The part on screen: cut by every clipping view around it (scrolled-away text is not drawn).
                    QRectF r = i->mapRectToScene(QRectF(0, 0, i->width(), i->height()));
                    for (QQuickItem *a = i->parentItem(); a; a = a->parentItem())
                        if (a->clip())
                            r = r.intersected(a->mapRectToScene(QRectF(0, 0, a->width(), a->height())));
                    if (r.isEmpty())
                        continue;
                    const QString where = QStringLiteral("%1 @%2: %3").arg(page).arg(w).arg(i->property("text").toString());
                    QVERIFY2(r.right() <= w + 0.5, qPrintable(where));
                    if (i->property("elide").toInt() == Qt::ElideNone && i->property("wrapMode").toInt() == 0)
                        QVERIFY2(i->property("implicitWidth").toReal() <= i->width() + 1, qPrintable(where + " (cut)"));
                    for (const auto &other : std::as_const(texts))
                        QVERIFY2(!r.adjusted(1, 1, -1, -1).intersects(other.first.adjusted(1, 1, -1, -1)),
                                 qPrintable(where + " overlaps " + other.second));
                    texts << qMakePair(r, where);
                }
                QVERIFY2(texts.size() >= 3, qPrintable(QStringLiteral("%1 @%2: only %3 texts checked").arg(page).arg(w).arg(texts.size())));
            }
        }
    }
    void restart_card_shows_the_reason()
    {
        open(false);
        QTemporaryDir state;
        QFile f(state.path() + "/restart");
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("b1\nRestart your PC to finish installing the NVIDIA driver\n");
        f.close();
        auto *commands = new FakeCommands;
        hub->setCommands(commands);
        hub->setRestartState(state.path() + "/restart", "b1");
        QCoreApplication::processEvents();
        QQuickItem *button = find("restartButton");
        QVERIFY(button && shown(button));
        QVERIFY(QMetaObject::invokeMethod(button, "clicked"));
        // one click asks first: apps are closed without saving
        QVERIFY(commands->calls.isEmpty());
        QVERIFY(shownTexts().contains("Save your work first. Open apps will close."));
        QVERIFY(!shownTexts().contains("RoninOS installs its update during this restart. Keep the PC plugged in."));
        QQuickItem *yes = find("restartConfirm");
        QVERIFY(yes && shown(yes));
        QVERIFY(QMetaObject::invokeMethod(yes, "clicked"));
        QCOMPARE(commands->calls, (QStringList{"/usr/libexec/roninos/leave reboot --keep org.roninos.Hub", "systemctl reboot"}));
    }

    // An update that needs a restart asks at once, in the app: the reason, Restart now and Later.
    void restart_notice_pops_up_with_restart_now_and_later()
    {
        open(false);
        auto *commands = new FakeCommands;
        hub->setCommands(commands);
        QVERIFY(QMetaObject::invokeMethod(hub, "restartAsked", Q_ARG(QString, QStringLiteral("Restart your PC to finish installing the NVIDIA driver"))));
        QCoreApplication::processEvents();
        QVERIFY(shownTexts().contains("Restart your PC to finish installing the NVIDIA driver"));
        QVERIFY(shownTexts().contains("Save your work first. Open apps will close."));
        QQuickItem *later = find("restartCancel");
        QVERIFY(later && shown(later));
        QCOMPARE(later->property("text").toString(), QStringLiteral("Later"));
        QQuickItem *now = find("restartConfirm");
        QCOMPARE(now->property("text").toString(), QStringLiteral("Restart now"));
        QVERIFY(QMetaObject::invokeMethod(later, "clicked"));
        QCoreApplication::processEvents();
        QVERIFY(!shown(find("restartConfirm")));
        QVERIFY(commands->calls.isEmpty());
        QVERIFY(QMetaObject::invokeMethod(hub, "restartAsked", Q_ARG(QString, QStringLiteral("Restart your PC to finish installing the NVIDIA driver"))));
        QCoreApplication::processEvents();
        QVERIFY(QMetaObject::invokeMethod(find("restartConfirm"), "clicked"));
        QCOMPARE(commands->calls, (QStringList{"/usr/libexec/roninos/leave reboot --keep org.roninos.Hub", "systemctl reboot"}));
    }

    // With a downloaded RoninOS update the restart question says it installs then.
    void restart_question_says_the_update_installs()
    {
        open(false);
        QTemporaryDir state;
        QFile f(state.path() + "/restart");
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("b1\nRestart your PC to finish updating RoninOS\n");
        f.close();
        hub->setCommands(new FakeCommands);
        hub->setRestartState(state.path() + "/restart", "b1");
        debs->stagedFlag = true;
        debs->upgradeList = {{"base-files", "13.8", "13.9", 70000}};
        hub->refreshUpdateList();
        QCoreApplication::processEvents();
        QVERIFY(QMetaObject::invokeMethod(find("restartButton"), "clicked"));
        QTRY_VERIFY(shownTexts().contains("RoninOS installs its update during this restart. Keep the PC plugged in."));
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

    // Open in Library's list says what kind of app it is: inside the button "kind" was the button's own
    // ("secondary"). An app from Flathub was started past run-app, without RoninOS's colours, an AppImage
    // not at all, and one on a disk that isn't connected said nothing.
    void library_open_starts_the_app_as_the_kind_it_is_data()
    {
        QTest::addColumn<QString>("kind");
        QTest::newRow("from Flathub") << "flatpak";
        QTest::newRow("AppImage") << "appimage";
        QTest::newRow("on a disk that isn't connected") << "away";
        QTest::newRow(".deb") << "deb";
    }
    void library_open_starts_the_app_as_the_kind_it_is()
    {
        QFETCH(QString, kind);
        QTemporaryDir bin;
        const QString said = bin.filePath("said");
        for (const char *name : {"flatpak", "Cool-App.AppImage"}) {
            QFile f(bin.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("#!/bin/sh\necho \"${0##*/} $*\" >> '" + QFile::encodeName(said) + "'\n");
            f.close();
            QVERIFY(f.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        }
        const QByteArray path = qgetenv("PATH");
        const auto unset = qScopeGuard([path] { qputenv("PATH", path); });
        qputenv("PATH", QFile::encodeName(bin.path()) + ':' + path);
        const QString launcher = bin.filePath("applications/org.blender.Blender.desktop");   // a .deb's
        QVERIFY(QDir(bin.path()).mkpath("applications"));
        QFile entry(launcher);
        QVERIFY(entry.open(QIODevice::WriteOnly));
        entry.write("[Desktop Entry]\nType=Application\nName=Blender\nExec=true\n");
        entry.close();
        const QByteArray dataDirs = qgetenv("XDG_DATA_DIRS");
        const auto unsetData = qScopeGuard([dataDirs] { dataDirs.isEmpty() ? qunsetenv("XDG_DATA_DIRS") : qputenv("XDG_DATA_DIRS", dataDirs); });
        qputenv("XDG_DATA_DIRS", QFile::encodeName(bin.path()) + ':' + (dataDirs.isEmpty() ? QByteArray("/usr/local/share:/usr/share") : dataDirs));

        open(false);
        auto *commands = new FakeCommands;   // the hub deletes it
        hub->setCommands(commands);
        InstalledFlatpak krita{"org.kde.krita", "app/org.kde.krita/x86_64/stable", "flathub", "5.3"};
        if (kind == "away") {
            krita.disk = "roninhub-games";
            krita.diskName = "My Games";
            krita.available = false;
        }
        if (kind == "appimage")
            files->images = {{"Cool-App", "Cool App", bin.filePath("Cool-App.AppImage"), {}, "2.1", true}};
        else if (kind == "deb")
            debs->installedList.insert("blender", "4.3");
        else
            fp->installedList = {krita};
        hub->load();
        window->setProperty("page", QStringLiteral("library"));
        const QString id = kind == "appimage" ? QStringLiteral("Cool-App") : kind == "deb" ? QStringLiteral("org.blender.Blender") : krita.id;
        QTRY_VERIFY(shown(find("libraryOpen_" + id)));
        QQuickItem *button = find("libraryOpen_" + id);
        QTRY_VERIFY(button->width() > 0 && button->mapToScene(QPointF()).y() > 0);
        QTest::qWait(400);   // the page's entrance
        QTest::mouseClick(window, Qt::LeftButton, {}, button->mapToScene(QPointF(button->width() / 2, button->height() / 2)).toPoint());

        if (kind == "away") {
            QCOMPARE(hub->message(), QStringLiteral("This app is on My Games, which isn't connected. Connect it to open the app."));
            QCOMPARE(hub->opening(), QString());
            QVERIFY(!QFile::exists(said));
            return;
        }
        QCOMPARE(hub->opening(), id);
        if (kind == "deb") {
            QVERIFY2(commands->calls.contains("gio launch " + launcher), qPrintable(commands->calls.join(", ")));
            QVERIFY(!QFile::exists(said));
            return;
        }
        const auto calls = [&said] { QFile f(said); return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString(); };
        QTRY_COMPARE(calls(), kind == "appimage" ? QStringLiteral("Cool-App.AppImage \n") : QStringLiteral("flatpak run org.kde.krita\n"));
    }

    // Remove asks first and says what stays; nothing is removed until the person confirms.
    void library_remove_asks_first()
    {
        open(false);
        fp->installedList << InstalledFlatpak{"org.example.Gone", "app/org.example.Gone/x86_64/stable", "flathub", "1.0"};
        hub->load();
        window->setProperty("page", QStringLiteral("library"));
        QCoreApplication::processEvents();
        QQuickItem *rm = find("libraryRemove");
        QVERIFY(rm && shown(rm));
        QVERIFY(QMetaObject::invokeMethod(rm, "clicked"));
        QCoreApplication::processEvents();
        QVERIFY(fp->calls.filter("remove").isEmpty());
        QTRY_VERIFY(shownTexts().contains("Its settings and files stay in your home folder, so they come back if you install it again."));
        QQuickItem *yes = find("removeConfirm");
        QVERIFY(yes && shown(yes));
        QVERIFY(QMetaObject::invokeMethod(yes, "clicked"));
        QCOMPARE(fp->calls.filter("remove"), QStringList{"remove app/org.example.Gone/x86_64/stable"});
    }

    // A package that is part of RoninOS (RoninHub itself) has no Remove button, only a word that says so.
    void library_keeps_part_of_roninos_without_remove()
    {
        QTemporaryDir dir;
        QFile list(dir.filePath("protected-packages"));
        QVERIFY(list.open(QIODevice::WriteOnly));
        list.write("blender\n");
        list.close();
        qputenv("RONINHUB_PROTECTED_PACKAGES", QFile::encodeName(list.fileName()));
        open(false);
        qunsetenv("RONINHUB_PROTECTED_PACKAGES");
        debs->installedList.insert("blender", "5.0-1");
        hub->load();
        window->setProperty("page", QStringLiteral("library"));
        QCoreApplication::processEvents();
        QTRY_VERIFY(shownTexts().contains("Part of RoninOS"));
        QQuickItem *rm = find("libraryRemove");
        QVERIFY(rm);
        QVERIFY(!shown(rm));
        QQuickItem *label = find("libraryPartOfRoninOS");
        QVERIFY(label && shown(label));
    }

    // audit 20 Dec: RoninHub's own page (a package RoninOS keeps) offered Remove, which did nothing and
    // said nothing. Its page says "Part of RoninOS" instead, as the Library does.
    void app_page_keeps_part_of_roninos_without_remove()
    {
        QTemporaryDir dir;
        QFile list(dir.filePath("protected-packages"));
        QVERIFY(list.open(QIODevice::WriteOnly));
        list.write("blender\n");
        list.close();
        qputenv("RONINHUB_PROTECTED_PACKAGES", QFile::encodeName(list.fileName()));
        open(false);
        qunsetenv("RONINHUB_PROTECTED_PACKAGES");
        debs->installedList.insert("blender", "5.0-1");
        hub->load();
        showApp("org.blender.Blender");
        QTRY_VERIFY(shown(find("openButton")));
        QQuickItem *rm = find("removeButton");
        QVERIFY(rm);
        QVERIFY(!shown(rm));
        QQuickItem *label = find("partOfRoninOS");
        QVERIFY(label && shown(label));
    }

    // audit 20 Dec: "Opening..." on the disabled Open button was 1.8:1 in light mode. A disabled
    // button's label stays readable, 4.5:1 on what it is drawn on, in both modes and every kind.
    void a_disabled_button_stays_readable()
    {
        open(false);
        for (const QString &mode : {QStringLiteral("light"), QStringLiteral("dark")}) {
            desktop->setMode(mode);
            QCoreApplication::processEvents();
            for (const char *kind : {"primary", "secondary", "ghost"}) {
                QQuickItem *b = make(QByteArray("PillButton { kind: \"") + kind + "\"; text: \"Opening\u2026\"; enabled: false }");
                QVERIFY(b);
                QCoreApplication::processEvents();
                QQuickItem *label = findIn(b, "pillLabel");
                auto *bg = qvariant_cast<QQuickItem *>(b->property("background"));
                QVERIFY(label && bg);
                QColor under = bg->property("color").value<QColor>();
                // drawn faded, or not at all: what shows is the window's colour mixed in
                const double a = under.alphaF() * bg->opacity();
                const QColor win = window->color();
                const QColor seen = QColor::fromRgbF(under.redF() * a + win.redF() * (1 - a), under.greenF() * a + win.greenF() * (1 - a),
                                                     under.blueF() * a + win.blueF() * (1 - a));
                const QColor text = label->property("color").value<QColor>();
                QVERIFY2(contrast(text, seen) >= 4.5 && label->opacity() == 1 && b->opacity() == 1,
                         qPrintable(QString("%1 %2: %3 on %4, %5").arg(mode, kind, text.name(), seen.name()).arg(contrast(text, seen))));
                delete b;
            }
        }
        desktop->setMode("dark");
    }

    // Removing Firefox, the browser RoninOS preinstalls, says it is the default web browser.
    void removing_firefox_says_it_is_the_default_browser()
    {
        QTemporaryDir dir;
        QFile list(dir.filePath("removable-apps"));
        QVERIFY(list.open(QIODevice::WriteOnly));
        list.write("firefox\n");
        list.close();
        qputenv("RONINHUB_REMOVABLE_APPS", QFile::encodeName(list.fileName()));
        open(false);
        qunsetenv("RONINHUB_REMOVABLE_APPS");
        debs->installedList.insert("firefox", "146.0-1");
        hub->load();
        window->setProperty("page", QStringLiteral("library"));
        QCoreApplication::processEvents();
        QQuickItem *rm = find("libraryRemove");
        QVERIFY(rm && shown(rm));
        QVERIFY(QMetaObject::invokeMethod(rm, "clicked"));
        QTRY_VERIFY(shownTexts().filter("default web browser").size() == 1);
        QVERIFY(QMetaObject::invokeMethod(find("removeConfirm"), "clicked"));
        QCOMPARE(debs->calls.filter("remove"), QStringList{"remove firefox"});
    }

    // The owner's PC 2026-12-18: RoninHub stayed dark with the desktop in light mode. The palette
    // follows DesktopSettings.mode, live, and stays readable: body text 4.5:1, the red accent 3:1.
    static double luminance(const QColor &c)
    {
        auto ch = [](double x) { return x <= 0.03928 ? x / 12.92 : std::pow((x + 0.055) / 1.055, 2.4); };
        return 0.2126 * ch(c.redF()) + 0.7152 * ch(c.greenF()) + 0.0722 * ch(c.blueF());
    }
    static double contrast(const QColor &a, const QColor &b)
    {
        const double la = luminance(a), lb = luminance(b);
        return (std::max(la, lb) + 0.05) / (std::min(la, lb) + 0.05);
    }
    // Review, 23 Dec: Settings kept what it read when RoninHub was opened, whatever was changed outside.
    void settings_shows_what_was_changed_outside()
    {
        open(false);
        window->setProperty("page", QStringLiteral("settings"));
        QCoreApplication::processEvents();
        window->setProperty("page", QStringLiteral("desktop"));
        QVERIFY(QDir().mkpath(home->path() + "/.config/dms"));
        QFile f(home->path() + "/.config/dms/settings.json");
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write("{\"acLockTimeout\": 900}");
        f.close();
        window->setProperty("page", QStringLiteral("settings"));
        QCoreApplication::processEvents();
        QCOMPARE(find("lockTime")->property("current").toString(), QStringLiteral("15"));
    }
    void light_mode_turns_roninhub_light()
    {
        open(false);
        QQmlComponent c(engine);
        c.setData("import QtQuick\nimport RoninHub\nQtObject {\n"
                  "property color bg: Theme.bg; property color card: Theme.card; property color inner: Theme.inner\n"
                  "property color text: Theme.text; property color muted: Theme.muted; property color meta: Theme.meta\n"
                  "property color accent: Theme.accent; property color accentText: Theme.accentText; property color textOnAccent: Theme.textOnAccent\n"
                  "property color ok: Theme.ok; property color warn: Theme.warn\n"
                  "property color main: Theme.main; property color textOnMain: Theme.textOnMain }", QUrl());
        QScopedPointer<QObject> theme(c.create());
        QVERIFY2(theme, qPrintable(c.errorString()));
        auto color = [&](const char *name) { return theme->property(name).value<QColor>(); };
        QCOMPARE(desktop->mode(), QStringLiteral("dark"));
        QVERIFY(color("bg").lightnessF() < 0.2);
        QVERIFY(color("text").lightnessF() > 0.8);
        const QColor darkBg = color("bg");
        desktop->setMode("light");
        QCoreApplication::processEvents();
        QVERIFY2(color("bg").lightnessF() > 0.9, qPrintable(color("bg").name()));
        QVERIFY2(color("text").lightnessF() < 0.2, qPrintable(color("text").name()));
        QCOMPARE(window->color(), color("bg"));   // the window itself
        for (const char *surface : {"bg", "card", "inner"}) {
            for (const char *fg : {"text", "muted", "meta", "accentText", "ok", "warn"})
                QVERIFY2(contrast(color(fg), color(surface)) >= 4.5,
                         qPrintable(QString("%1 %2 on %3 %4: %5").arg(fg, color(fg).name(), surface, color(surface).name()).arg(contrast(color(fg), color(surface)))));
            QVERIFY2(contrast(color("accent"), color(surface)) >= 3.0, surface);
        }
        QVERIFY2(contrast(color("textOnAccent"), color("accent")) >= 4.5, qPrintable(color("accent").name()));   // a primary button's label
        QVERIFY(contrast(color("textOnMain"), color("main")) >= 4.5);
        desktop->setMode("dark");
        QCoreApplication::processEvents();
        QCOMPARE(color("bg"), darkBg);
        QVERIFY(contrast(color("textOnMain"), color("main")) >= 4.5);
    }
    // Every colour comes from Theme: a literal elsewhere would stay dark in light mode.
    void qml_colours_live_in_the_theme()
    {
        const QDir qml(QStringLiteral(FIXTURES "/../../qml"));
        QVERIFY(qml.exists("Theme.qml"));
        QStringList found;
        const QRegularExpression literal(QStringLiteral("\"#[0-9a-fA-F]{6,8}\""));
        for (const QString &dir : {QStringLiteral("."), QStringLiteral("components")})
            for (const QFileInfo &fi : QDir(qml.filePath(dir)).entryInfoList({"*.qml"}, QDir::Files)) {
                if (fi.fileName() == QLatin1String("Theme.qml"))
                    continue;
                QFile f(fi.filePath());
                QVERIFY(f.open(QIODevice::ReadOnly));
                int n = 0;
                for (const QString &line : QString::fromUtf8(f.readAll()).split('\n')) {
                    ++n;
                    if (literal.match(line).hasMatch())
                        found << QStringLiteral("%1:%2").arg(fi.fileName()).arg(n);
                }
            }
        QVERIFY2(found.isEmpty(), qPrintable(found.join(", ")));
    }

    void no_sources_filter_without_sources()
    {
        open(false);
        window->setProperty("page", QStringLiteral("library"));
        QCoreApplication::processEvents();
        QVERIFY(!shown(find("filter-sources")));
    }
    // The owner's choice: RoninHub's own version, small, at the foot, with no box and no RoninOS
    // version. It is the package's, read here from its changelog.
    void the_sidebar_foot_says_roninhubs_version()
    {
        QFile log(QStringLiteral(FIXTURES "/../../debian/changelog"));
        QVERIFY(log.open(QIODevice::ReadOnly));
        const QString version = QString::fromUtf8(log.readLine()).section('(', 1).section(')', 0, 0);
        QVERIFY(!version.isEmpty());
        open(false);
        window->resize(1280, 800);
        QCoreApplication::processEvents();
        QQuickItem *foot = find("hubVersion");
        QVERIFY(foot && shown(foot));
        QCOMPARE(foot->property("text").toString(), "RoninHub " + version);
        QVERIFY(foot->property("implicitWidth").toReal() <= foot->width());
        const QPointF at = foot->mapToScene(QPointF(0, foot->height()));
        QVERIFY2(at.x() < 40 && at.y() > 770 && at.y() <= 790, qPrintable(QStringLiteral("%1,%2").arg(at.x()).arg(at.y())));
        QVERIFY(!shown(find("restartButton")));
        window->resize(900, 700);   // the rail: the number alone, whole
        QCoreApplication::processEvents();
        QVERIFY(!shown(foot));
        QQuickItem *rail = find("hubVersionRail");
        QVERIFY(rail && shown(rail));
        QCOMPARE(rail->property("text").toString(), version);
        QVERIFY(rail->mapToScene(QPointF(0, 0)).x() >= 0 && rail->mapToScene(QPointF(rail->width(), 0)).x() <= 72);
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
