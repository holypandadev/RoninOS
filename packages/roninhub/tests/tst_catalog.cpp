#include <QtTest>

#include "catalog.h"
#include "categories.h"

static QStringList ids(const QList<AppEntry> &apps)
{
    QStringList out;
    for (const auto &a : apps)
        out << a.id;
    out.sort();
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
    void addons_are_marked()
    {
        QVERIFY(cat.find("org.localsend.localsend_app")->isAddon);
        QVERIFY(!cat.find("net.imput.helium")->isAddon);
    }
    void deb_app_packages_lists_only_roninos_apps_and_addons()
    {
        QCOMPARE(cat.debAppPackages(), (QSet<QString>{"blender", "krita", "helium", "localsend"}));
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
