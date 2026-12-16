#include <QImage>
#include <QtTest>

#include "catalog.h"
#include "dpkgstatus.h"
#include "sources.h"

static void write(const QString &path, const QByteArray &data)
{
    QDir().mkpath(QFileInfo(path).path());
    QFile f(path);
    QVERIFY(f.open(QIODevice::WriteOnly));
    f.write(data);
}

static QByteArray read(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly))
        return {};
    return f.readAll();
}

class TstSources : public QObject
{
    Q_OBJECT
    QTemporaryDir tmp;
    QString lists, inst, cache;
private slots:
    void initTestCase()
    {
        qputenv("XDG_CACHE_HOME", (tmp.path() + "/xdg").toUtf8());
        // RoninOS's lists are the ones signed with RoninOS's key, not the ones whose Release says
        // "Origin: RoninOS" (anyone can write that); test keys, see fixtures/signed
        qputenv("RONINHUB_RONINOS_KEYRING", FIXTURES "/signed/roninos-test.pgp");
        lists = tmp.path() + "/lists";
        const QByteArray roninos = read(FIXTURES "/catalog/roninos/yaml/roninos.yml");
        write(lists + "/example.org_roninos_latest_InRelease", read(FIXTURES "/signed/roninos_InRelease"));
        // a third party's source that says it is RoninOS, signed with its own key
        write(lists + "/evil.example_repo_InRelease", read(FIXTURES "/signed/other_InRelease"));
        write(lists + "/evil.example_repo_Components-amd64.yml", roninos);
        write(lists + "/evil.example_repo_icons-64x64.tar.gz", "x");
        write(lists + "/example.org_roninos_latest_Components-amd64.yml", roninos);
        write(lists + "/example.org_roninos_latest_Packages", "");
        write(lists + "/deb.debian.org_debian_dists_trixie_InRelease", "Origin: Debian\nLabel: Debian\n");
        write(lists + "/deb.debian.org_debian_dists_trixie_main_dep11_Components-amd64.yml", read(FIXTURES "/catalog/debian/yaml/debian.yml"));

        inst = tmp.path() + "/flatpak";
        QByteArray xml = read(FIXTURES "/catalog/flatpak/xml/flathub.xml");
        xml.replace("origin=\"flathub\"", "origin=\"flatpak\"");
        xml.replace("<name>Blender</name>", "<name>Blender</name><icon type=\"cached\" width=\"64\" height=\"64\">org.blender.Blender.png</icon>");
        write(inst + "/appstream/flathub/x86_64/active/appstream.xml", xml);
        QDir().mkpath(inst + "/appstream/flathub/x86_64/active/icons/64x64");
        QImage img(64, 64, QImage::Format_ARGB32);
        img.fill(Qt::red);
        QVERIFY(img.save(inst + "/appstream/flathub/x86_64/active/icons/64x64/org.blender.Blender.png"));
        QDir().mkpath(inst + "/appstream/emptyremote/x86_64"); // no active dir: skipped
        cache = tmp.path() + "/cache";
    }
    void roninos_lists_only()
    {
        QCOMPARE(roninosComponentFiles(lists), QStringList{lists + "/example.org_roninos_latest_Components-amd64.yml"});
    }
    void roninos_xml_catalogue_is_picked_up()
    {
        // What apt keeps from a RoninOS batch: the XML catalogue, compressed.
        const QString l = tmp.path() + "/lists-xml";
        write(l + "/example.org_roninos_latest_InRelease", read(FIXTURES "/signed/roninos_InRelease"));
        write(l + "/example.org_roninos_latest_Components-amd64.xml.gz", "x");
        write(l + "/example.org_roninos_latest_icons-64x64.tar.gz", "x");
        QCOMPARE(roninosComponentFiles(l), QStringList{l + "/example.org_roninos_latest_Components-amd64.xml.gz"});
    }
    // independent audit of main 2026-12-16: "Origin: RoninOS" is text anyone can write; a source
    // counts as RoninOS's only when its Release is signed with RoninOS's key
    void a_source_that_only_says_it_is_roninos_is_not()
    {
        const QStringList got = roninosComponentFiles(lists);
        QVERIFY2(!got.join(' ').contains("evil.example"), qPrintable(got.join(' ')));
        // signed apart (Release and Release.gpg), and an unsigned one that says it is RoninOS
        const QString l = tmp.path() + "/lists-detached";
        write(l + "/a.example_r_Release", read(FIXTURES "/signed/roninos_Release"));
        write(l + "/a.example_r_Release.gpg", read(FIXTURES "/signed/roninos_Release.gpg"));
        write(l + "/a.example_r_Components-amd64.yml", "x");
        write(l + "/b.example_r_Release", "Origin: RoninOS\n");
        write(l + "/b.example_r_Components-amd64.yml", "x");
        QCOMPARE(roninosComponentFiles(l), QStringList{l + "/a.example_r_Components-amd64.yml"});
    }
    void missing_lists_dir_gives_empty_list()
    {
        QVERIFY(roninosComponentFiles(tmp.path() + "/nope").isEmpty());
    }
    void flatpak_dirs_for_each_remote()
    {
        const auto dirs = flatpakAppstreamDirs(inst, "x86_64");
        QCOMPARE(dirs.keys(), QStringList{"flathub"});
        QCOMPARE(dirs.value("flathub"), inst + "/appstream/flathub/x86_64/active");
    }
    void catalog_dir_holds_only_links_to_given_files()
    {
        const QString d = prepareCatalogDir(cache + "/one", roninosComponentFiles(lists), {}, {});
        const auto entries = QDir(d + "/yaml").entryInfoList(QDir::Files | QDir::System);
        QCOMPARE(entries.size(), 1);
        QVERIFY(entries.first().isSymLink());
        QCOMPARE(entries.first().symLinkTarget(), lists + "/example.org_roninos_latest_Components-amd64.yml");
        // preparing again replaces, never piles up
        prepareCatalogDir(cache + "/one", {}, {}, {});
        QVERIFY(QDir(d + "/yaml").entryList(QDir::Files | QDir::System).isEmpty());
    }
    void prepared_catalogue_loads_with_icons_and_the_remote_name()
    {
        const CatalogDirs dirs = prepareCatalog(cache, lists, {}, inst, "x86_64");
        Catalog cat;
        QVERIFY2(cat.load(dirs.flatpak, dirs.roninos), qPrintable(cat.error()));
        const AppEntry *b = cat.find("org.blender.Blender");
        QVERIFY(b);
        QCOMPARE(b->packages.size(), 2);
        QCOMPARE(b->package(AppPackage::Flatpak)->remote, QStringLiteral("flathub"));
        QVERIFY2(QFileInfo::exists(b->iconPath), qPrintable(b->iconPath));
        QVERIFY(!cat.find("org.gimp.GIMP")); // Debian's own apps never enter the store
    }
    void dpkg_status_lists_installed_only()
    {
        const auto debs = installedDebs(FIXTURES "/dpkg/status");
        QCOMPARE(debs.size(), 4);  // helium, localsend, coreutils, apt; not removed or half-installed ones
        QCOMPARE(debs.value("helium"), QStringLiteral("140.0-1"));
        QCOMPARE(debs.value("localsend"), QStringLiteral("1.17.0-1"));
        QVERIFY(installedDebs(tmp.path() + "/no-status").isEmpty());
    }
};

QTEST_GUILESS_MAIN(TstSources)
#include "tst_sources.moc"
