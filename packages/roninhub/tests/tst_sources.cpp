#include <QImage>
#include <QScopeGuard>
#include <QTcpServer>
#include <QtConcurrent/QtConcurrentRun>
#include <QtTest>

#include "vendorapps.h"
#include "catalog.h"
#include "dpkgstatus.h"
#include "packagesize.h"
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
    // The list RoninHub ships: over https, a real package name, and its key beside it.
    void the_makers_list_is_complete()
    {
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_VENDOR_APPS"); });
        const QList<VendorApp> apps = vendorApps();
        QCOMPARE(apps.size(), 17);
        QCOMPARE(apps[0].package, QStringLiteral("steam-launcher"));
        QCOMPARE(apps[0].name, QStringLiteral("Steam"));
        QStringList needing, withPage, withoutKeyUrl, noticed;
        QSet<QString> ids, packages;
        for (const VendorApp &v : apps) {
            ids << v.app;
            packages << v.package;
            if (!v.notice.isEmpty())
                noticed << v.package;
            if (!v.needs.isEmpty())
                needing << v.package + QLatin1Char(' ') + v.needs.join(QLatin1Char(' '));
            QVERIFY(v.url.startsWith("https://"));
            if (v.keyUrl.isEmpty())
                withoutKeyUrl << v.package;
            else
                QVERIFY2(v.keyUrl.startsWith("https://"), qPrintable(v.package));   // it says who the maker is
            if (!v.page.summary.isEmpty()) {
                withPage << v.package;
                QVERIFY(!v.page.description.isEmpty() && !v.page.license.isEmpty() && !v.page.categories.isEmpty() && v.page.desktopId.endsWith(".desktop"));
                QVERIFY2(v.page.icon.startsWith(QStringLiteral(SHIPPED_DATA "/pages/")) && QFileInfo(v.page.icon).size() > 0, qPrintable(v.page.icon));
            }
            QVERIFY(!v.app.isEmpty() && !v.vendor.isEmpty() && !v.suite.isEmpty());
            QCOMPARE(v.component.isEmpty(), v.suite.endsWith('/'));
            QVERIFY2(v.keyring.startsWith(QStringLiteral(SHIPPED_DATA "/keys/")) && QFileInfo(v.keyring).size() > 0, qPrintable(v.keyring));
        }
        QCOMPARE(apps[0].keyring, QStringLiteral(SHIPPED_DATA "/keys/steam.gpg"));
        QCOMPARE(ids.size(), apps.size());
        QCOMPARE(packages.size(), apps.size());
        QCOMPARE(needing, (QStringList{"steam-launcher steam-libs-amd64", "brave-browser brave-keyring", "element-desktop element-io-archive-keyring"}));
        QCOMPARE(noticed, QStringList{"anydesk"});   // its service starts with the PC
        QCOMPARE(withPage, (QStringList{"chatgpt", "claude-desktop", "mullvad-vpn"}));
        QCOMPARE(withoutKeyUrl, QStringList{"chatgpt"});   // OpenAI gives no address for it, and it never expires
    }
    // What a .deb takes: the newest version for this kind of PC, wherever it is in the maker's list.
    void a_makers_list_says_what_its_deb_takes()
    {
        const QByteArray list = "Package: maker-app\nVersion: 1.9\nArchitecture: amd64\nInstalled-Size: 10\nSize: 100\n\n"
                                "Package: maker-app\nVersion: 1.10\nArchitecture: amd64\nInstalled-Size: 2000\nDescription: x\n Size: 7\nSize: 540885846\n\n"
                                "Package: maker-app\nVersion: 3\nArchitecture: arm64\nInstalled-Size: 30\nSize: 300\n\n"
                                "Package: maker-app-beta\nVersion: 4\nArchitecture: amd64\nInstalled-Size: 40\nSize: 400\n\n"
                                "Package: maker-app\nVersion: 1.2\nArchitecture: amd64\nInstalled-Size: 50\nSize: 500\n";
        QCOMPARE(newestInList(list, "maker-app").download, qint64(540885846));
        QCOMPARE(newestInList(list, "maker-app").disk, qint64(2000) * 1024);
        QCOMPARE(newestInList(list, "maker").download, qint64(0));
        QCOMPARE(newestInList({}, "maker-app").download, qint64(0));

        // read from where apt would read it, for both shapes of source
        QTemporaryDir dir;
        const QString url = QUrl::fromLocalFile(dir.path()).toString();
        const VendorApp dists{"a.b.C", "C", "V", "maker-app", url + "/", "stable", "main", "k"}, folder{"a.b.C", "C", "V", "maker-app", url, "apt/stable/", "", "k"},
            root{"a.b.C", "C", "V", "maker-app", url, "/", "", "k"};
        QCOMPARE(makersListUrl(dists), url + "/dists/stable/main/binary-amd64/Packages");
        QCOMPARE(makersListUrl(folder), url + "/apt/stable/Packages");
        QCOMPARE(makersListUrl(root), url + "/Packages");
        std::atomic<bool> stop{false};
        for (const VendorApp &v : {dists, folder, root}) {
            QCOMPARE(sizeFromMaker(v, stop).download, qint64(0));   // nothing there
            write(QUrl(makersListUrl(v)).toLocalFile(), list);
            QCOMPARE(sizeFromMaker(v, stop).download, qint64(540885846));
        }
    }
    // A server that takes the call and never answers: closing RoninHub doesn't wait for it.
    void a_silent_server_is_left_at_once()
    {
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost));
        const VendorApp v{"a.b.C", "C", "V", "maker-app", QStringLiteral("http://127.0.0.1:%1").arg(server.serverPort()), "stable", "main", "k"};
        std::atomic<bool> stop{false};
        QElapsedTimer t;
        t.start();
        QFuture<PackageSize> asked = QtConcurrent::run([&] { return sizeFromMaker(v, stop); });
        const bool called = server.waitForNewConnection(5000);
        QTest::qWait(200);
        const bool waiting = !asked.isFinished();
        stop = true;
        asked.waitForFinished();
        QVERIFY(called && waiting);
        QVERIFY2(t.elapsed() < 6000, qPrintable(QString::number(t.elapsed())));
        QCOMPARE(asked.result().download, qint64(0));
    }
    void apt_says_what_a_deb_takes_with_all_it_brings()
    {
        const QHash<QString, qint64> d = downloadsIn("'http://deb.debian.org/debian/pool/k/krita_5.2.9_amd64.deb' krita_1%3a5.2.9_amd64.deb 1000 SHA256:aa\n"
                                                     "'http://deb.debian.org/debian/pool/k/krita-data_5.2.9_all.deb' krita-data_1%3a5.2.9_all.deb 200 \n"
                                                     "'http://deb.debian.org/debian/pool/l/libx_1_i386.deb' libx_1_i386.deb 30 MD5Sum:bb\nW: something\n");
        QCOMPARE(d, (QHash<QString, qint64>{{"krita", 1000}, {"krita-data", 200}, {"libx:i386", 30}}));
        QVERIFY(downloadsIn({}).isEmpty());
        QCOMPARE(diskIn("Package: krita\nInstalled-Size: 10\nSize: 1\n\nPackage: krita-data\nInstalled-Size: 5\n"), qint64(15 * 1024));
    }
    // An entry without all it needs is left out: apt must never run with half a source.
    void a_broken_entry_in_the_makers_list_is_left_out()
    {
        QTemporaryDir dir;
        QFile f(dir.filePath("v.json"));
        QVERIFY(f.open(QIODevice::WriteOnly));
        QByteArray list = "{'apps': [{'app': 'a.b.C', 'name': 'C', 'vendor': 'V', 'package': 'cc', 'url': 'u', 'suite': 's', 'component': 'm'},"
                          " {'app': 'a.b.D', 'name': 'D', 'vendor': 'V', 'package': '-o=x', 'url': 'u', 'suite': 's', 'component': 'm', 'keyring': 'k'},"
                          " {'app': 'a.b.F', 'name': 'F', 'vendor': 'V', 'package': 'ff', 'url': 'u', 'suite': 's', 'component': 'm', 'keyring': 'k', 'needs': ['-o=x']},"
                          " {'app': 'a.b.G', 'name': 'G', 'vendor': 'V', 'package': 'gg', 'url': 'u', 'suite': 's', 'keyring': 'k'},"
                          " {'app': 'a.b.H', 'name': 'H', 'vendor': 'V', 'package': 'hh', 'url': 'u', 'suite': 'x/', 'component': 'm', 'keyring': 'k'},"
                          " {'app': 'a.b.I', 'name': 'I', 'vendor': 'V', 'package': 'ii', 'url': 'u', 'suite': 'x/', 'keyring': 'k'},"
                          " {'app': 'a.b.E', 'name': 'E', 'vendor': 'V', 'package': 'ee', 'url': 'u', 'suite': 's', 'component': 'm', 'keyring': 'k'}]}";
        f.write(list.replace('\'', '"'));
        f.close();
        qputenv("RONINHUB_VENDOR_APPS", QFile::encodeName(f.fileName()));
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_VENDOR_APPS"); });
        QCOMPARE(vendorApps().size(), 2);
        QCOMPARE(vendorApps().first().package, QStringLiteral("ii"));   // a folder has no components
        QCOMPARE(vendorApps().last().package, QStringLiteral("ee"));
    }
    void sources_a_package_ships_as_its_configuration()
    {
        QTemporaryDir dir;
        const auto put = [&dir](const char *name, const QByteArray &text) {
            QVERIFY(QDir().mkpath(QFileInfo(dir.filePath(name)).path()));
            QFile f(dir.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly) && f.write(text) == text.size());
        };
        put("vendor-apps.json", R"({"apps": [{"app": "a", "name": "n", "vendor": "v", "package": "steam-launcher", "url": "u", "suite": "s",
                                             "component": "c", "keyring": "k"}]})");
        qputenv("RONINHUB_VENDOR_APPS", QFile::encodeName(dir.filePath("vendor-apps.json")));
        qputenv("RONINHUB_DPKG_INFO", QFile::encodeName(dir.path()));
        qputenv("RONINHUB_ROOT", QFile::encodeName(dir.path()));
        const auto unset = qScopeGuard([] { for (const char *v : {"RONINHUB_VENDOR_APPS", "RONINHUB_DPKG_INFO", "RONINHUB_ROOT"}) qunsetenv(v); });
        // a maker's of RoninHub's list is purged: all of its sources, the commented-out one too
        put("steam-launcher.conffiles", "/etc/apt/sources.list.d/steam-beta.list\n/etc/apt/sources.list.d/steam-stable.list\n/etc/steam.conf\n");
        QCOMPARE(sourcesGoneWith("steam-launcher"),
                 (QStringList{"/etc/apt/sources.list.d/steam-beta.list", "/etc/apt/sources.list.d/steam-stable.list"}));
        // any other: only a source whose key goes with the package's files
        put("etc/apt/sources.list.d/gone.list", "deb [signed-by=/usr/share/keyrings/x.gpg] https://x.example stable main\n");
        put("etc/apt/sources.list.d/kept.list", "deb [signed-by=/etc/apt/keyrings/x.gpg] https://x.example stable main\n");
        put("etc/apt/sources.list.d/other.list", "deb [signed-by=/usr/share/keyrings/another.gpg] https://x.example stable main\n");
        put("x.conffiles", "/etc/apt/sources.list.d/gone.list\n/etc/apt/sources.list.d/kept.list\n/etc/apt/sources.list.d/other.list\n/etc/apt/keyrings/x.gpg\n");
        put("x.list", "/usr/share/keyrings/x.gpg\n/etc/apt/keyrings/x.gpg\n/etc/apt/sources.list.d/gone.list\n");
        QCOMPARE(sourcesGoneWith("x"), QStringList{"/etc/apt/sources.list.d/gone.list"});
        QVERIFY(sourcesGoneWith("google-chrome-stable").isEmpty());
    }
    // 1Password's scripts write its source and key, and leave both behind when it is purged.
    void what_a_makers_scripts_wrote_goes_with_its_app()
    {
        QTemporaryDir dir;
        const auto put = [&dir](const QString &name, const QByteArray &text) {
            QVERIFY(QDir().mkpath(QFileInfo(dir.filePath(name)).path()));
            QFile f(dir.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly) && f.write(text) == text.size());
        };
        put("vendor-apps.json", R"({"apps": [{"app": "a", "name": "n", "vendor": "v", "package": "maker", "suite": "s", "component": "c",)"
                                " \"keyring\": \"k\", \"url\": \"https://m.example/deb\"}]}");   // moc takes the // in a raw string of several lines for a comment
        qputenv("RONINHUB_VENDOR_APPS", QFile::encodeName(dir.filePath("vendor-apps.json")));
        qputenv("RONINHUB_DPKG_INFO", QFile::encodeName(dir.path()));
        qputenv("RONINHUB_ROOT", QFile::encodeName(dir.path()));
        const auto unset = qScopeGuard([] { for (const char *v : {"RONINHUB_VENDOR_APPS", "RONINHUB_DPKG_INFO", "RONINHUB_ROOT"}) qunsetenv(v); });
        const QString src = "etc/apt/sources.list.d/", keys = "usr/share/keyrings/";
        put(src + "maker.sources", "Types: deb\nURIs: https://m.example/deb/\nSuites: s\nComponents: c\nSigned-By: /usr/share/keyrings/maker.gpg\n");
        put(src + "maker-two.list", "deb [signed-by=/usr/share/keyrings/shared.gpg] https://m.example/deb s c\n");
        put(src + "mixed.list", "deb https://m.example/deb s c\ndeb https://mine.example/deb s c\n");
        put(src + "longer.list", "deb [signed-by=/usr/share/keyrings/shared.gpg] https://m.example/deb-two s c\n");
        put(src + "owned.list", "deb [signed-by=/usr/share/keyrings/owned.gpg] https://m.example/deb s c\n");
        for (const char *k : {"maker", "shared", "owned"})
            put(keys + k + ".gpg", k);
        put("other.list", "/usr/share/keyrings/owned.gpg\n");
        const QStringList gone = sourcesGoneWith("maker");
        QCOMPARE(gone, (QStringList{"/" + src + "maker-two.list", "/" + src + "maker.sources", "/" + src + "owned.list"}));
        QCOMPARE(keysGoneWith("maker", gone), QStringList{"/" + keys + "maker.gpg"});
        // the person had it before the app: theirs, and its key too
        qputenv("RONINHUB_STATE_DIR", QFile::encodeName(dir.path()));
        const auto back = qScopeGuard([] { qunsetenv("RONINHUB_STATE_DIR"); });
        put("sources-from-before/maker", QByteArray("/" + src.toUtf8() + "maker.sources\n"));
        const QStringList rest = sourcesGoneWith("maker");
        QCOMPARE(rest, (QStringList{"/" + src + "maker-two.list", "/" + src + "owned.list"}));
        QVERIFY(keysGoneWith("maker", rest).isEmpty());
        // another installed package is updated from there (1password-cli): nothing of it goes
        QVERIFY(QFile::remove(dir.filePath("sources-from-before/maker")));
        put("lists/m.example_deb_dists_s_c_binary-amd64_Packages", "Package: maker\nVersion: 1\n\nPackage: maker-cli\nVersion: 1\n");
        put("status", "Package: maker\nStatus: install ok installed\nArchitecture: amd64\nVersion: 1\n\n"
                      "Package: maker-cli\nStatus: install ok installed\nArchitecture: amd64\nVersion: 1\n\n");
        qputenv("RONINHUB_APT_LISTS", QFile::encodeName(dir.filePath("lists")));
        qputenv("RONINHUB_DPKG_STATUS", QFile::encodeName(dir.filePath("status")));
        const auto lists = qScopeGuard([] { qunsetenv("RONINHUB_APT_LISTS"); qunsetenv("RONINHUB_DPKG_STATUS"); });
        QVERIFY(makersSourceIsShared("maker"));
        QVERIFY(sourcesGoneWith("maker").isEmpty());
        // what the app needs from there goes with it when apt brought it for it, and stays when the person installed it
        put("vendor-apps.json", R"({"apps": [{"app": "a", "name": "n", "vendor": "v", "package": "maker", "suite": "s", "component": "c",)"
                                " \"needs\": [\"maker-cli\"], \"keyring\": \"k\", \"url\": \"https://m.example/deb\"}]}");
        qputenv("RONINHUB_APT_STATES", QFile::encodeName(dir.filePath("extended_states")));
        const auto states = qScopeGuard([] { qunsetenv("RONINHUB_APT_STATES"); });
        put("extended_states", "Package: maker-cli\nArchitecture: amd64\nAuto-Installed: 1\n\n");
        QVERIFY(!makersSourceIsShared("maker"));
        QVERIFY(makersSourceIsShared("maker", true));   // something else keeps it
        QCOMPARE(sourcesGoneWith("maker"), gone);
        QVERIFY(sourcesGoneWith("maker", true).isEmpty());
        put("extended_states", "Package: maker-cli\nArchitecture: amd64\nAuto-Installed: 0\n\n");
        QVERIFY(makersSourceIsShared("maker"));
        QVERIFY(sourcesGoneWith("maker").isEmpty());
        // apt keeps its lists compressed when told to (Acquire::GzipIndexes); read as _apt when root
        QVERIFY(QFile::setPermissions(dir.path(), QFile::permissions(dir.path()) | QFileDevice::ReadOther | QFileDevice::ExeOther));
        QCOMPARE(QProcess::execute("gzip", {dir.filePath("lists/m.example_deb_dists_s_c_binary-amd64_Packages")}), 0);
        QVERIFY(makersSourceIsShared("maker"));
        QVERIFY(sourcesGoneWith("maker").isEmpty());
        // only the maker's app is in the list: nobody else needs the source...
        QVERIFY(QFile::remove(dir.filePath("lists/m.example_deb_dists_s_c_binary-amd64_Packages.gz")));
        put("lists/m.example_deb_dists_s_c_binary-amd64_Packages", "Package: maker\nVersion: 1\n");
        put("lists/m.example_deb_dists_s_c_binary-all_Packages", "");
        for (const char *arch : {"amd64", "all"})
            QCOMPARE(QProcess::execute("gzip", {dir.filePath(QStringLiteral("lists/m.example_deb_dists_s_c_binary-%1_Packages").arg(arch))}), 0);
        QVERIFY(!makersSourceIsShared("maker"));
        // ...but it stays when the list can't be read
        qputenv("RONINHUB_APT_HELPER", "/bin/false");
        const auto helper = qScopeGuard([] { qunsetenv("RONINHUB_APT_HELPER"); });
        QVERIFY(makersSourceIsShared("maker"));
        QVERIFY(sourcesGoneWith("maker").isEmpty());
        // one that isn't on the list: nothing its scripts wrote is taken for its own
        QVERIFY(sourcesGoneWith("other").isEmpty());
        QVERIFY(keysGoneWith("other", gone).isEmpty());
    }
    void initTestCase()
    {
        // as root (the container's tests) sqv runs as _apt, as apt does: it must be able to read the
        // lists here, as it reads /var/lib/apt/lists
        QFile::setPermissions(tmp.path(), QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner | QFileDevice::ReadGroup
                                              | QFileDevice::ExeGroup | QFileDevice::ReadOther | QFileDevice::ExeOther);
        qputenv("XDG_CACHE_HOME", (tmp.path() + "/xdg").toUtf8());
        // RoninOS's lists are the ones signed with RoninOS's key, not the ones whose Release says
        // "Origin: RoninOS" (anyone can write that); test keys, see fixtures/signed
        // (copied here: the package build's tree is not readable by _apt)
        write(tmp.path() + "/roninos-test.pgp", read(FIXTURES "/signed/roninos-test.pgp"));
        qputenv("RONINHUB_RONINOS_KEYRING", (tmp.path() + "/roninos-test.pgp").toUtf8());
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
    // review of lab/roninhub-audit8: a RoninOS app is installed in the version RoninOS's signed lists
    // have, never a newer one from another source; the same version elsewhere is named, since apt
    // could take either
    void a_roninos_app_comes_in_the_version_roninos_lists_have()
    {
        const QString l = tmp.path() + "/lists-candidate";
        write(l + "/a.example_r_InRelease", read(FIXTURES "/signed/roninos_InRelease"));
        write(l + "/a.example_r_._Packages", "Package: app-dummy\nVersion: 1.0\nArchitecture: all\n\n"
                                              "Package: app-dummy\nVersion: 1.0+1\nArchitecture: all\n\n"
                                              "Package: other\nVersion: 9\n\n");
        write(l + "/evil.example%3a8080_r_InRelease", read(FIXTURES "/signed/other_InRelease"));
        write(l + "/evil.example%3a8080_r_._Packages", "Package: app-dummy\nVersion: 2.0\nArchitecture: all\n\n");
        StoreCandidate c = roninosCandidate(l, "app-dummy");
        QCOMPARE(c.version, QStringLiteral("1.0+1"));
        QCOMPARE(c.otherSource, QString());
        QVERIFY(roninosCandidate(l, "nothing-here").version.isEmpty());
        QVERIFY(roninosCandidate(tmp.path() + "/nope", "app-dummy").version.isEmpty());
        // the same version from both
        write(l + "/evil.example%3a8080_r_._Packages", "Package: app-dummy\nVersion: 1.0+1\nArchitecture: all\n\n");
        c = roninosCandidate(l, "app-dummy");
        QCOMPARE(c.version, QStringLiteral("1.0+1"));
        QCOMPARE(c.otherSource, QStringLiteral("evil.example:8080"));
        // second review: a description's lines are never fields, and a source with no host
        // (file:/srv/repo) is named by its list
        write(l + "/evil.example%3a8080_r_._Packages", "Package: other-thing\nVersion: 3\nDescription: x\n"
                                                        " Package: app-dummy\n Version: 1.0+1\n\n");
        QCOMPARE(roninosCandidate(l, "app-dummy").otherSource, QString());
        write(l + "/_srv_repo_._Packages", "Package: app-dummy\nVersion: 1.0+1\n\n");
        QCOMPARE(roninosCandidate(l, "app-dummy").otherSource, QStringLiteral("_srv_repo_._Packages"));
        // lists apt keeps compressed (Acquire::GzipIndexes, as Debian's container images set it)
        QVERIFY(QFile::remove(l + "/_srv_repo_._Packages"));
        write(l + "/evil.example%3a8080_r_._Packages", "Package: app-dummy\nVersion: 1.0+1\n\n");
        QCOMPARE(QProcess::execute("gzip", {l + "/a.example_r_._Packages", l + "/evil.example%3a8080_r_._Packages"}), 0);
        write(l + "/a.example_r_._Packages.diff_Index", "Package: app-dummy\nVersion: 7\n\n");   // never a list
        c = roninosCandidate(l, "app-dummy");
        QCOMPARE(c.version, QStringLiteral("1.0+1"));
        QCOMPARE(c.otherSource, QStringLiteral("evil.example:8080"));
    }
    // review of #52: with /tmp full sqv can't write the text it checks, and RoninOS's own source
    // passed for someone else's
    void a_full_tmp_never_makes_roninos_source_someone_elses()
    {
        const QByteArray before = qgetenv("TMPDIR");
        const auto back = qScopeGuard([before] { before.isNull() ? qunsetenv("TMPDIR") : qputenv("TMPDIR", before); });
        qputenv("TMPDIR", "/nonexistent");
        QCOMPARE(roninosComponentFiles(lists), QStringList{lists + "/example.org_roninos_latest_Components-amd64.yml"});
        // there is room for the folder, not for the text (/dev/full: every write says the disk is full)
        const QString sqv = tmp.path() + "/sqv-full";
        write(sqv, "#!/bin/sh\ncase \"$*\" in *'" + tmp.path().toUtf8() + "/full/'*) echo x > /dev/full; exit 1;; esac\nexec /usr/bin/sqv \"$@\"\n");
        QFile::setPermissions(sqv, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner | QFile::ReadOther | QFile::ExeOther);
        QDir().mkpath(tmp.path() + "/full");
        qputenv("TMPDIR", QFile::encodeName(tmp.path() + "/full"));
        qputenv("RONINHUB_SQV", QFile::encodeName(sqv));
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_SQV"); });
        QFile::setPermissions(tmp.path(), QFile::permissions(tmp.path()) | QFile::ReadOther | QFile::ExeOther);
        QCOMPARE(roninosComponentFiles(lists), QStringList{lists + "/example.org_roninos_latest_Components-amd64.yml"});
        // the helper keeps its temporary files on the disk: with that full, /tmp is what is left
        write(sqv, "#!/bin/sh\ncase \"$*\" in *' /var/tmp/'*) echo x > /dev/full; exit 1;; esac\nexec /usr/bin/sqv \"$@\"\n");
        qputenv("TMPDIR", "/var/tmp");
        QCOMPARE(roninosComponentFiles(lists), QStringList{lists + "/example.org_roninos_latest_Components-amd64.yml"});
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
    void dpkg_status_tells_roninos_packages_and_a_packages_fields()
    {
        const QString file = tmp.path() + "/status-fields";
        QFile f(file);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("Package: decibels\nStatus: install ok installed\nMaintainer: holypanda.dev <x>\n\n"
                "Package: gone\nStatus: deinstall ok config-files\nMaintainer: holypanda.dev <x>\n\n"
                "Package: steam-launcher\nStatus: install ok installed\nMaintainer: Valve <v>\nProvides: steam,\n steam-devices\nVersion: 1\n");
        f.close();
        QCOMPARE(roninosPackages(file), QSet<QString>{"decibels"});
        QCOMPARE(installedFields(file, "steam-launcher").value("Provides"), QStringLiteral("steam, steam-devices"));
        QVERIFY(installedFields(file, "gone").isEmpty());
    }
    // dpkg's first word is what the person wants of it, the last two what it is: `apt-mark hold` says "hold ok installed",
    // and the app went from Library, was offered again, and a maker's source it is updated from went with another app.
    void a_package_kept_at_its_version_is_installed()
    {
        const QString file = tmp.path() + "/status-hold";
        QFile f(file);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("Package: code\nStatus: install ok installed\nArchitecture: amd64\nVersion: 1\n\n"
                "Package: code-insiders\nStatus: hold ok installed\nArchitecture: amd64\nVersion: 2\n\n"
                "Package: broken\nStatus: hold reinstreq half-installed\nArchitecture: amd64\nVersion: 3\n\n"
                "Package: gone\nStatus: deinstall ok config-files\nArchitecture: amd64\nVersion: 4\n");
        f.close();
        QCOMPARE(installedDebs(file).value("code-insiders"), QStringLiteral("2"));
        QCOMPARE(installedDebs(file).size(), 2);
        QCOMPARE(installedByArch(file), (QSet<QString>{"code", "code-insiders"}));
        QCOMPARE(heldByArch(file), QSet<QString>{"code-insiders"});
        // both of Microsoft's address: removing one leaves the source the other is updated from
        QTemporaryDir lists;
        QFile list(lists.filePath("packages.microsoft.com_repos_code_dists_stable_main_binary-amd64_Packages"));
        QVERIFY(list.open(QIODevice::WriteOnly));
        list.write("Package: code\nVersion: 1\n\nPackage: code-insiders\nVersion: 2\n");
        list.close();
        qputenv("RONINHUB_VENDOR_APPS", SHIPPED_DATA "/vendor-apps.json");
        qputenv("RONINHUB_DPKG_STATUS", QFile::encodeName(file));
        qputenv("RONINHUB_APT_LISTS", QFile::encodeName(lists.path()));
        const auto unset = qScopeGuard([] {
            for (const char *v : {"RONINHUB_VENDOR_APPS", "RONINHUB_DPKG_STATUS", "RONINHUB_APT_LISTS"})
                qunsetenv(v);
        });
        QVERIFY(makersSourceIsShared("code"));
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
