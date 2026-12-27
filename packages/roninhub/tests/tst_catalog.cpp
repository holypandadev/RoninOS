#include <QProcess>
#include <QtTest>

#include "catalog.h"
#include "sources.h"
#include "categories.h"

#include <csignal>
#include <sys/resource.h>

static QStringList ids(const QList<AppEntry> &apps)
{
    QStringList out;
    for (const auto &a : apps)
        out << a.id;
    out.sort();
    return out;
}
static QStringList ordered(const QList<AppEntry> &apps)
{
    QStringList out;
    for (const auto &a : apps)
        out << a.id;
    return out;
}
// Everything a card or an app page shows, to compare two loads.
static QStringList dump(const Catalog &c)
{
    QStringList out;
    for (const auto &a : c.apps()) {
        QStringList f{a.id, a.name, a.summary, a.description, a.developer, a.license, a.iconPath, a.desktopId,
                      a.storeCategories.join(','), a.keywords.join(','), a.isAddon ? "addon" : "app",
                      a.verified ? "verified" : "", a.makerSite, a.news, a.newsVersion, QString::number(a.newsDate)};
        for (const auto &p : a.packages)
            f << QString("%1 %2 %3 %4 %5").arg(int(p.kind)).arg(p.ref, p.remote, p.version).arg(p.downloadSize);
        for (const auto &s : a.screenshots)
            f << s.large + ' ' + s.small + ' ' + s.caption;
        out << f.join('|');
    }
    return out;
}

class TstCatalog : public QObject
{
    Q_OBJECT
    Catalog cat;
    QTemporaryDir home;
private slots:
    void initTestCase()
    {
        qputenv("HOME", home.path().toUtf8());
        qputenv("XDG_CACHE_HOME", (home.path() + "/cache").toUtf8());
        QVERIFY2(cat.load({QStringLiteral(FIXTURES "/catalog/flatpak")}, {QStringLiteral(FIXTURES "/catalog/roninos")}), qPrintable(cat.error()));
    }
    void descriptions_keep_only_appstream_markup()
    {
        // Shown as styled text: no pictures or links from the store's data, only AppStream's own markup.
        const QString in = QStringLiteral("<p onclick=\"x\">Fast <em>and</em> small</p><img src=\"https://tracker.example/p.png\">"
                                          "<ul><li>one</li><li><a href=\"https://evil.example\">two</a></li></ul><script>bad()</script>");
        QCOMPARE(safeDescription(in), QStringLiteral("<p>Fast <em>and</em> small</p><ul><li>one</li><li>two</li></ul>bad()"));
    }

    void says_who_publishes_an_app_and_what_is_new()
    {
        const AppEntry *b = cat.find("org.blender.Blender");
        QVERIFY(b->verified);
        QCOMPARE(b->makerSite, QStringLiteral("blender.org"));
        QCOMPARE(b->news, QStringLiteral("<p>Faster sculpting.</p>"));   // the newest version's, without its links
        QCOMPARE(b->newsVersion, QStringLiteral("5.1"));
        QCOMPARE(b->newsDate, qint64(1764000000));
        const AppEntry *k = cat.find("org.kde.krita");
        QVERIFY(!k->verified);
        QVERIFY(k->news.isEmpty());
    }

    void merges_same_app_from_both_formats()
    {
        const AppEntry *b = cat.find("org.blender.Blender");
        QVERIFY(b);
        QCOMPARE(b->packages.size(), 2);
        QCOMPARE(cat.find("org.kde.krita")->packages.size(), 2); // via <provides><id>
        QCOMPARE(ids(cat.apps()), (QStringList{"net.imput.helium", "org.blender.Blender", "org.kde.krita", "org.localsend.localsend_app"}));
    }
    void packages_carry_their_refs_and_versions()
    {
        const AppEntry *b = cat.find("org.blender.Blender");
        const AppPackage *fp = b->package(AppPackage::Flatpak);
        const AppPackage *deb = b->package(AppPackage::Deb);
        QVERIFY(fp && deb);
        QCOMPARE(fp->ref, QStringLiteral("app/org.blender.Blender/x86_64/stable"));
        QCOMPARE(fp->remote, QStringLiteral("flathub"));
        QCOMPARE(fp->version, QStringLiteral("5.1"));
        QCOMPARE(deb->ref, QStringLiteral("blender"));
        QCOMPARE(deb->version, QStringLiteral("5.0"));
        QCOMPARE(b->developer, QStringLiteral("Blender Foundation"));
    }
    // Screenshots for the app page: images only, in order, each in a size fit for the big view
    // (at least 1000 px wide, the smallest such) and for its thumbnail (at least 300 px wide).
    void screenshots_come_in_order_with_fitting_sizes()
    {
        const AppEntry *b = cat.find("org.blender.Blender");
        QCOMPARE(b->screenshots.size(), 2);
        QCOMPARE(b->screenshots[0].large, QStringLiteral("https://dl.flathub.org/media/blender/image-1-1248x702.png"));
        QCOMPARE(b->screenshots[0].small, QStringLiteral("https://dl.flathub.org/media/blender/image-1-752x423.png"));
        QCOMPARE(b->screenshots[0].caption, QStringLiteral("Modelling a scene"));
        // only a small source image: it is used for both
        QCOMPARE(b->screenshots[1].large, QStringLiteral("https://dl.flathub.org/media/blender/image-2_orig.png"));
        QCOMPARE(b->screenshots[1].small, QStringLiteral("https://dl.flathub.org/media/blender/image-2_orig.png"));
        QVERIFY(cat.find("org.kde.krita")->screenshots.isEmpty());
    }

    // Search puts the best match first: the app called that, then names that start with it,
    // then names with it as a word, then apps that only mention it.
    void search_puts_the_best_match_first()
    {
        Catalog c;
        QVERIFY(c.load({QStringLiteral(FIXTURES "/catalog/search")}, {}));
        QCOMPARE(ordered(c.search("steam")), (QStringList{"com.valvesoftware.Steam", "com.steamgriddb.SteamROMManager",
                                                          "io.example.FullSteamAhead", "net.lutris.Lutris"}));
        QCOMPARE(ordered(c.search("Steam")).value(0), QStringLiteral("com.valvesoftware.Steam"));
    }
    void search_matches_every_word_in_any_order()
    {
        Catalog c;
        QVERIFY(c.load({QStringLiteral(FIXTURES "/catalog/search")}, {}));
        QCOMPARE(ordered(c.search("rom manager")), QStringList{"com.steamgriddb.SteamROMManager"});
        QCOMPARE(ordered(c.search("manager steam")), QStringList{"com.steamgriddb.SteamROMManager"});
        QCOMPARE(ordered(c.search("music streaming")), QStringList{"com.spotify.Client"});
    }
    // The words together in a summary count more than one of them in a name plus a passing
    // mention in a description.
    void search_prefers_the_whole_phrase_over_scattered_words()
    {
        Catalog c;
        QVERIFY(c.load({QStringLiteral(FIXTURES "/catalog/search")}, {}));
        QCOMPARE(ordered(c.search("video editor")), (QStringList{"org.kde.kdenlive", "org.example.PowerTabEditor"}));
    }
    void search_forgives_a_typo()
    {
        Catalog c;
        QVERIFY(c.load({QStringLiteral(FIXTURES "/catalog/search")}, {}));
        QCOMPARE(ordered(c.search("spotfy")), QStringList{"com.spotify.Client"});
        QCOMPARE(ordered(c.search("steem")).value(0), QStringLiteral("com.valvesoftware.Steam"));
    }

    // The parsed catalogue is kept in a cache file: the next start reads it instead of the
    // AppStream data (Flathub's is 50 MB of XML), until that data changes.
    void second_load_comes_from_the_cache_and_matches()
    {
        QTemporaryDir dir;
        const QString cache = dir.filePath("apps.cache");
        Catalog first;
        QVERIFY(first.load({QStringLiteral(FIXTURES "/catalog/flatpak")}, {QStringLiteral(FIXTURES "/catalog/roninos")}, cache));
        QVERIFY(!first.loadedFromCache());
        QVERIFY(QFileInfo::exists(cache));
        Catalog second;
        QVERIFY(second.load({QStringLiteral(FIXTURES "/catalog/flatpak")}, {QStringLiteral(FIXTURES "/catalog/roninos")}, cache));
        QVERIFY(second.loadedFromCache());
        QCOMPARE(dump(second), dump(first));
        QVERIFY(second.find("org.kde.krita"));
        QCOMPARE(second.find("org.kde.krita")->packages.size(), 2);
    }
    void changed_data_is_read_again()
    {
        QTemporaryDir dir;
        QVERIFY(QDir().mkpath(dir.filePath("flathub/xml")));
        const QString xml = dir.filePath("flathub/xml/flathub.xml");
        QVERIFY(QFile::copy(FIXTURES "/catalog/search/xml/flathub.xml", xml));
        const QString cache = dir.filePath("apps.cache");
        Catalog c;
        QVERIFY(c.load({dir.filePath("flathub")}, {}, cache));
        QFile f(xml);
        QVERIFY(f.open(QIODevice::ReadWrite));
        QVERIFY(f.setFileTime(QDateTime::currentDateTime().addSecs(60), QFileDevice::FileModificationTime));
        f.close();
        Catalog again;
        QVERIFY(again.load({dir.filePath("flathub")}, {}, cache));
        QVERIFY(!again.loadedFromCache());
        QCOMPARE(again.apps().size(), 7);
    }
    // Owner's PC, 23 Dec: RoninHub and NVIDIA X Server Settings showed a letter for good. The first
    // catalogue was kept from before RoninOS's icons were unpacked, and nothing noticed them come.
    void icons_that_come_later_are_seen()
    {
        QTemporaryDir dir;
        auto write = [&](const QString &name, const QByteArray &data) {
            QDir().mkpath(QFileInfo(dir.filePath(name)).path());
            QFile f(dir.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(data);
        };
        write("Components-amd64.xml", "<components version=\"1.0\" origin=\"roninos\"><component type=\"desktop-application\">"
                                      "<id>org.example.App</id><pkgname>example</pkgname><name>Example</name><summary>An example</summary>"
                                      "<icon type=\"cached\" width=\"64\" height=\"64\">org.example.App.png</icon>"
                                      "</component></components>");
        const QString cache = dir.filePath("apps.cache");
        // as each load does: the folder is made again, which also renews AppStream's own cache of it
        auto prepare = [&] {
            return prepareCatalogDir(dir.filePath("roninos"), {dir.filePath("Components-amd64.xml")}, "roninos", dir.filePath("icons"));
        };
        Catalog c;
        QVERIFY(c.load({}, {prepare()}, cache));
        QVERIFY(c.find("org.example.App"));
        QCOMPARE(c.find("org.example.App")->iconPath, QString());
        QTest::qWait(1100);   // AppStream counts whole seconds
        QFile png(QStringLiteral(FIXTURES "/icons/hicolor/48x48/apps/com.discordapp.Discord.png"));
        QVERIFY(png.open(QIODevice::ReadOnly));
        write("icons/64x64/org.example.App.png", png.readAll());
        Catalog again;
        QVERIFY(again.load({}, {prepare()}, cache));
        QCOMPARE(QFileInfo(again.find("org.example.App")->iconPath).fileName(), QStringLiteral("org.example.App.png"));
        Catalog kept;   // nothing else changed: read from the cache
        QVERIFY(kept.load({}, {prepare()}, cache));
        QVERIFY(kept.loadedFromCache());
        QVERIFY(QFileInfo::exists(kept.find("org.example.App")->iconPath));
    }
    // The kept names are in the language they were read in: a PC put in another one reads them again.
    void another_language_is_read_again_data()
    {
        QTest::addColumn<QByteArray>("name");
        QTest::addColumn<QByteArray>("value");
        QTest::newRow("LANG") << QByteArray("LANG") << QByteArray("en_US.UTF-8");
        QTest::newRow("LC_MESSAGES") << QByteArray("LC_MESSAGES") << QByteArray("en_US.UTF-8");
        QTest::newRow("LC_ALL") << QByteArray("LC_ALL") << QByteArray("en_US.UTF-8");
        QTest::newRow("LANGUAGE") << QByteArray("LANGUAGE") << QByteArray("en_US:es");
    }
    void another_language_is_read_again()
    {
        QFETCH(QByteArray, name);
        QFETCH(QByteArray, value);
        QList<std::pair<const char *, QByteArray>> before;
        for (const char *v : {"LANG", "LC_MESSAGES", "LC_ALL", "LANGUAGE"}) {
            before.append({v, qgetenv(v)});
            qunsetenv(v);
        }
        const auto back = qScopeGuard([&before] {
            for (const auto &[v, was] : before)
                was.isNull() ? qunsetenv(v) : qputenv(v, was);
        });
        QTemporaryDir dir;
        QVERIFY(QDir().mkpath(dir.filePath("flathub/xml")));
        QFile f(dir.filePath("flathub/xml/flathub.xml"));
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("<components version=\"1.0\" origin=\"flathub\"><component type=\"desktop-application\"><id>org.example.Player</id>"
                "<name>Audio Player</name><name xml:lang=\"es\">Reproductor de sonido</name><summary>Plays music</summary>"
                "<bundle type=\"flatpak\">app/org.example.Player/x86_64/stable</bundle></component></components>");
        f.close();
        const QString cache = dir.filePath("apps.cache");
        const auto load = [&](Catalog &c) { return c.load({dir.filePath("flathub")}, {}, cache) && c.find("org.example.Player"); };

        qputenv("LANG", "es_ES.UTF-8");
        Catalog spanish;
        QVERIFY(load(spanish));
        QCOMPARE(spanish.find("org.example.Player")->name, QStringLiteral("Reproductor de sonido"));
        Catalog sameLanguage;
        QVERIFY(load(sameLanguage));
        QVERIFY(sameLanguage.loadedFromCache());
        QCOMPARE(sameLanguage.find("org.example.Player")->name, QStringLiteral("Reproductor de sonido"));

        qputenv(name.constData(), value);
        Catalog english;
        QVERIFY(load(english));
        QCOMPARE(english.find("org.example.Player")->name, QStringLiteral("Audio Player"));
        QVERIFY(!english.loadedFromCache());
        Catalog kept;
        QVERIFY(load(kept));
        QVERIFY(kept.loadedFromCache());
        QCOMPARE(kept.find("org.example.Player")->name, QStringLiteral("Audio Player"));

        // and back to the first one: nothing of the other stays
        qunsetenv(name.constData());
        qputenv("LANG", "es_ES.UTF-8");
        Catalog spanishAgain;
        QVERIFY(load(spanishAgain));
        QCOMPARE(spanishAgain.find("org.example.Player")->name, QStringLiteral("Reproductor de sonido"));
        QVERIFY(!spanishAgain.loadedFromCache());
        QCOMPARE(dump(spanishAgain), dump(spanish));
    }
    void a_damaged_cache_is_ignored()
    {
        QTemporaryDir dir;
        const QString cache = dir.filePath("apps.cache");
        QFile f(cache);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("not a cache at all");
        f.close();
        Catalog c;
        QVERIFY(c.load({QStringLiteral(FIXTURES "/catalog/search")}, {}, cache));
        QVERIFY(!c.loadedFromCache());
        QCOMPARE(c.apps().size(), 7);
        Catalog again;
        QVERIFY(again.load({QStringLiteral(FIXTURES "/catalog/search")}, {}, cache));
        QVERIFY(again.loadedFromCache());
    }
    void flatpak_is_preferred_when_nothing_is_installed()
    {
        QCOMPARE(cat.find("org.blender.Blender")->preferred()->kind, AppPackage::Flatpak);
    }
    void installed_package_is_preferred()
    {
        AppEntry b = *cat.find("org.blender.Blender");
        for (auto &p : b.packages)
            p.installed = (p.kind == AppPackage::Deb);
        QCOMPARE(b.preferred()->kind, AppPackage::Deb);
    }
    void search_matches_name_summary_and_keywords_case_insensitively()
    {
        QCOMPARE(ids(cat.search("3d")), QStringList{"org.blender.Blender"});
        QCOMPARE(ids(cat.search("BROWSER")), QStringList{"net.imput.helium"});
        QCOMPARE(ids(cat.search("kri")), QStringList{"org.kde.krita"});
        QCOMPARE(cat.search("   ").size(), 0);
    }
    void categories_follow_the_store_table()
    {
        QCOMPARE(storeCategoriesFor({"Graphics", "3DGraphics"}), QStringList{"Create & Design"});
        QCOMPARE(storeCategoriesFor({"Network", "Chat"}), QStringList{"Chat & Social"});
        QCOMPARE(storeCategoriesFor({"Game", "Utility"}), (QStringList{"Games", "Utilities"}));
        QCOMPARE(ids(cat.inCategory("Create & Design")), (QStringList{"org.blender.Blender", "org.kde.krita"}));
    }
    // Owner, 23 Dec: Steam from Discover is Valve's own .deb, in one click; Flathub's is the other choice.
    void the_makers_own_deb_is_offered_beside_flathubs_and_preferred()
    {
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_VENDOR_APPS"); });
        QTemporaryDir dir;
        const QString cache = dir.filePath("apps.cache");
        for (int round = 0; round < 2; ++round) {   // parsed, then from the cache
            Catalog c;
            QVERIFY(c.load({QStringLiteral(FIXTURES "/catalog/search")}, {}, cache));
            QCOMPARE(c.loadedFromCache(), round == 1);
            const AppEntry *s = c.find("com.valvesoftware.Steam");
            QVERIFY(s);
            QCOMPARE(s->packages.size(), 2);
            QCOMPARE(s->preferred()->kind, AppPackage::Deb);
            QCOMPARE(s->preferred()->ref, QStringLiteral("steam-launcher"));
            QCOMPARE(s->preferred()->vendor, QStringLiteral("Valve"));
            // whoever has the Flatpak keeps it
            c.markInstalled({s->package(AppPackage::Flatpak)->ref}, {});
            QCOMPARE(c.find("com.valvesoftware.Steam")->preferred()->kind, AppPackage::Flatpak);
        }
        // a cache written without the list, or with an older one, holds nothing back
        qputenv("RONINHUB_VENDOR_APPS", "/nonexistent");
        Catalog without;
        QVERIFY(without.load({QStringLiteral(FIXTURES "/catalog/search")}, {}, cache));
        QCOMPARE(without.find("com.valvesoftware.Steam")->packages.size(), 1);
    }
    void no_flathub_no_app_from_the_makers_list()
    {
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_VENDOR_APPS"); });
        Catalog c;
        QVERIFY(c.load({}, {QStringLiteral(FIXTURES "/catalog/roninos")}));
        QVERIFY(!c.find("com.valvesoftware.Steam"));
        QVERIFY(!c.debAppPackages().contains("steam-launcher"));
    }
    // An app Flathub doesn't have: the list says what its page says.
    void an_app_flathub_doesnt_have_has_a_page_from_the_makers_list()
    {
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_VENDOR_APPS"); });
        QTemporaryDir dir;
        for (int round = 0; round < 2; ++round) {   // parsed, then from the cache
            Catalog c;
            QVERIFY(c.load({QStringLiteral(FIXTURES "/catalog/search")}, {}, dir.filePath("apps.cache")));
            QCOMPARE(c.loadedFromCache(), round == 1);
            const AppEntry *e = c.find("com.openai.chatgpt");
            QVERIFY(e);
            QCOMPARE(e->name, QStringLiteral("ChatGPT"));
            QCOMPARE(e->developer, QStringLiteral("OpenAI"));
            QVERIFY(!e->summary.isEmpty() && e->description.startsWith("<p>") && QFileInfo::exists(e->iconPath));
            QCOMPARE(e->storeCategories, (QStringList{"Develop", "Utilities"}));
            QCOMPARE(e->packages.size(), 1);
            QCOMPARE(e->preferred()->kind, AppPackage::Deb);
            QCOMPARE(e->preferred()->ref, QStringLiteral("chatgpt"));
            QVERIFY(c.debAppPackages().contains("chatgpt"));
            QVERIFY(!c.roninosDebs().contains("chatgpt"));   // or the helper looks for it in RoninOS's source
            QCOMPARE(c.search("chatgpt").value(0).id, QStringLiteral("com.openai.chatgpt"));
            c.markInstalled({}, {"chatgpt"});
            QVERIFY(c.find("com.openai.chatgpt")->preferred()->installed);
        }
        // no catalogue at all: these two alone don't pass for the store
        Catalog none;
        QVERIFY(none.load({}, {}));
        QCOMPARE(none.apps().size(), 0);
    }
    void addons_are_marked()
    {
        QVERIFY(cat.find("org.localsend.localsend_app")->isAddon);
        QVERIFY(!cat.find("net.imput.helium")->isAddon);
    }
    void deb_app_packages_lists_only_roninos_apps_and_addons()
    {
        QCOMPARE(cat.debAppPackages(), (QSet<QString>{"blender", "krita", "helium", "localsend"}));
        QCOMPARE(cat.roninosDebs(), cat.debAppPackages());
    }
    // AppStream keeps its own copy of what it reads: where that can't be written, the apps are still there
    void a_full_disk_still_gives_the_apps()
    {
        QTemporaryDir fresh;   // folders AppStream has no copy of yet
        QCOMPARE(QProcess::execute("cp", {"-r", QStringLiteral(FIXTURES "/catalog/flatpak"), QStringLiteral(FIXTURES "/catalog/roninos"), fresh.path()}), 0);
        struct rlimit before {};
        QCOMPARE(getrlimit(RLIMIT_FSIZE, &before), 0);
        const auto handler = signal(SIGXFSZ, SIG_IGN);   // a write past the limit fails, as on a full disk
        const struct rlimit none{64, before.rlim_max};
        QCOMPARE(setrlimit(RLIMIT_FSIZE, &none), 0);
        Catalog c;
        const bool ok = c.load({fresh.filePath("flatpak")}, {fresh.filePath("roninos")});
        QFile big(fresh.filePath("big"));
        const bool wrote = big.open(QIODevice::WriteOnly | QIODevice::Unbuffered) && big.write(QByteArray(4096, 'x')) == 4096;
        setrlimit(RLIMIT_FSIZE, &before);
        signal(SIGXFSZ, handler);
        QVERIFY(!wrote);
        QVERIFY2(ok, qPrintable(c.error()));
        QCOMPARE(ids(c.apps()), ids(cat.apps()));
        QCOMPARE(c.roninosDebs(), cat.roninosDebs());
    }
    void empty_dirs_give_an_empty_catalogue_not_an_error()
    {
        Catalog c;
        QVERIFY(c.load({}, {}));
        QCOMPARE(c.apps().size(), 0);
    }
};

QTEST_GUILESS_MAIN(TstCatalog)
#include "tst_catalog.moc"
