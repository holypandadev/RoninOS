#include <QTemporaryDir>
#include <QtEndian>
#include <QtTest>

#include "localfile.h"
#include "storetext.h"
#include "localfiles.h"
#include "boundedrun.h"

class TstLocalFile : public QObject
{
    Q_OBJECT

    static QString write(const QTemporaryDir &dir, const QString &name, const QByteArray &bytes)
    {
        const QString path = dir.filePath(name);
        QFile f(path);
        f.open(QIODevice::WriteOnly);
        f.write(bytes);
        return path;
    }
    static QByteArray elfHeader(bool is64, quint64 shoff, quint16 shentsize, quint16 shnum)
    {
        QByteArray h(64, '\0');
        h.replace(0, 4, "\x7f" "ELF");
        h[4] = is64 ? 2 : 1;  // class
        h[5] = 1;             // little endian
        h[6] = 1;
        if (is64) {
            qToLittleEndian<quint64>(shoff, h.data() + 0x28);
            qToLittleEndian<quint16>(shentsize, h.data() + 0x3A);
            qToLittleEndian<quint16>(shnum, h.data() + 0x3C);
        } else {
            qToLittleEndian<quint32>(quint32(shoff), h.data() + 0x20);
            qToLittleEndian<quint16>(shentsize, h.data() + 0x2E);
            qToLittleEndian<quint16>(shnum, h.data() + 0x30);
        }
        return h;
    }

private slots:
    // audit 2026-12-15: inspecting a downloaded .deb read every program's output whole, waited on its
    // pipes without stopping them, and unpacked its whole control part. A program's output has a cap
    // and a time limit, and one that goes past either is stopped and counts as failed.
    void a_program_that_writes_too_much_is_stopped()
    {
        QElapsedTimer t;
        t.start();
        int rc = 0;
        const QByteArray out = boundedRun(QStringLiteral("sh"), {QStringLiteral("-c"), QStringLiteral("yes | head -c 80000000; sleep 40")},
                                          60000, 1 << 20, &rc);
        QVERIFY2(t.elapsed() < 20000, qPrintable(QString::number(t.elapsed())));
        QCOMPARE(rc, -1);
        QVERIFY(out.size() <= (1 << 20));
    }
    void a_program_that_hangs_is_stopped()
    {
        QElapsedTimer t;
        t.start();
        int rc = 0;
        boundedRun(QStringLiteral("sleep"), {QStringLiteral("40")}, 500, 1 << 20, &rc);
        QVERIFY2(t.elapsed() < 10000, qPrintable(QString::number(t.elapsed())));
        QCOMPARE(rc, -1);
    }
    // audit 2026-12-15: only the program itself was killed; what it started kept running (dpkg-deb runs
    // tar and a decompressor). The whole group goes, in a run and in a pipe alike.
    void what_a_stopped_program_started_is_stopped_too()
    {
        QTemporaryDir dir;
        // running, and not a zombie nobody reaped yet
        auto alive = [](const QString &pidFile) {
            QFile f(pidFile);
            if (!f.open(QIODevice::ReadOnly))
                return false;
            QFile st("/proc/" + f.readAll().trimmed() + "/stat");
            if (!st.open(QIODevice::ReadOnly))
                return false;
            const QByteArray stat = st.readAll();
            return stat.mid(stat.lastIndexOf(')') + 2, 1) != "Z";
        };
        const QString one = dir.path() + "/one", two = dir.path() + "/two";
        int rc = 0;
        // the child goes to the background with stdout closed, so nothing waits on its output
        boundedRun(QStringLiteral("sh"), {QStringLiteral("-c"), QStringLiteral("sleep 60 >/dev/null & echo $! > %1; sleep 60").arg(one)}, 500, 1 << 20, &rc);
        QCOMPARE(rc, -1);
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(one), 2000);
        QTRY_VERIFY2_WITH_TIMEOUT(!alive(one), "the background sleep of a run still runs", 3000);
        boundedPipe(QStringLiteral("sh"), {QStringLiteral("-c"), QStringLiteral("sleep 60 >/dev/null & echo $! > %1; sleep 60").arg(two)},
                    QStringLiteral("cat"), {}, 500, 1 << 20, &rc);
        QCOMPARE(rc, -1);
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(two), 2000);
        QTRY_VERIFY2_WITH_TIMEOUT(!alive(two), "the background sleep of a pipe still runs", 3000);
    }
    void a_program_within_its_limits_gives_all_its_output()
    {
        int rc = 7;
        QCOMPARE(boundedRun(QStringLiteral("printf"), {QStringLiteral("a\\nb")}, 10000, 1 << 20, &rc), QByteArray("a\nb"));
        QCOMPARE(rc, 0);
        boundedRun(QStringLiteral("false"), {}, 10000, 1 << 20, &rc);
        QCOMPARE(rc, 1);
    }
    void a_pipe_that_hangs_is_stopped_both_ends()
    {
        QElapsedTimer t;
        t.start();
        int rc = 0;
        boundedPipe(QStringLiteral("sleep"), {QStringLiteral("40")}, QStringLiteral("cat"), {}, 500, 1 << 20, &rc);
        QVERIFY2(t.elapsed() < 10000, qPrintable(QString::number(t.elapsed())));
        QCOMPARE(rc, -1);
        int ok = -1;
        QCOMPARE(boundedPipe(QStringLiteral("printf"), {QStringLiteral("hello")}, QStringLiteral("tr"), {QStringLiteral("a-z"), QStringLiteral("A-Z")},
                             10000, 1 << 20, &ok), QByteArray("HELLO"));
        QCOMPARE(ok, 0);
    }
    // A .deb whose dpkg-deb never answers (a hostile or broken archive) is given up on in time, at
    // every step: its file list, its launcher, its install scripts.
    void a_deb_that_never_answers_is_given_up_on()
    {
        QTemporaryDir bin;
        const QString fake = bin.filePath("dpkg-deb");
        QFile f(fake);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("#!/bin/sh\n"
                "case \"$1\" in\n"
                "--field) printf 'Package: stuck\\nVersion: 1\\nArchitecture: all\\n' ;;\n"
                "--contents) printf -- '-rw-r--r-- root/root 10 2026-01-01 00:00 ./usr/share/applications/stuck.desktop\\n' ;;\n"
                "*) sleep 40 ;;\n"
                "esac\n");
        f.close();
        f.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        const QByteArray path = qgetenv("PATH");
        qputenv("PATH", QFile::encodeName(bin.path()) + ':' + path);
        QTemporaryDir dir;
        const QString deb = write(dir, "stuck.deb", "!<arch>\n");
        QElapsedTimer t;
        t.start();
        const FileInfo info = inspectDeb(deb, 1000);
        qputenv("PATH", path);
        QVERIFY2(t.elapsed() < 20000, qPrintable(QString::number(t.elapsed())));
        QCOMPARE(info.id, QStringLiteral("stuck"));
    }
    // An icon taken from a downloaded file or from the address in a .flatpakref is kept only if it is
    // a small PNG or a plain SVG; anything else falls back to the app's initial.
    void only_small_png_and_plain_svg_icons_are_kept()
    {
        auto png = [](quint32 w, quint32 h) {
            QByteArray d("\x89PNG\r\n\x1a\n\0\0\0\x0dIHDR", 16);
            for (quint32 v : {w, h})
                for (int s = 24; s >= 0; s -= 8)
                    d.append(char((v >> s) & 0xff));
            return d + QByteArray(40, '\0');
        };
        QCOMPARE(sanitizedIconSuffix(png(256, 256)), QStringLiteral("png"));
        QCOMPARE(sanitizedIconSuffix(png(4096, 4096)), QString());   // too big to draw at 80 px
        QCOMPARE(sanitizedIconSuffix(png(0, 16)), QString());
        QCOMPARE(sanitizedIconSuffix(png(64, 64) + QByteArray(600 * 1024, 'x')), QString());   // over 512 KiB
        QCOMPARE(sanitizedIconSuffix("<?xml version=\"1.0\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\"><rect/></svg>"), QStringLiteral("svg"));
        QCOMPARE(sanitizedIconSuffix("<svg><script>alert(1)</script></svg>"), QString());
        QCOMPARE(sanitizedIconSuffix("<svg><image href=\"https://tracker.example/x.png\"/></svg>"), QString());
        QCOMPARE(sanitizedIconSuffix("<svg><foreignObject/></svg>"), QString());
        QCOMPARE(sanitizedIconSuffix("GIF89a......"), QString());
        QCOMPARE(sanitizedIconSuffix("<html><body>not found</body></html>"), QString());
        QCOMPARE(sanitizedIconSuffix(QByteArray()), QString());
    }
    // Only an https address in a .flatpakref is fetched for its icon.
    void flatpakref_icons_come_only_over_https()
    {
        QVERIFY(refIconUrlAllowed(QStringLiteral("https://dl.flathub.org/repo/appstream/x86_64/icons/128x128/org.gnome.TextEditor.png")));
        QVERIFY(!refIconUrlAllowed(QStringLiteral("http://example.org/icon.png")));
        QVERIFY(!refIconUrlAllowed(QStringLiteral("file:///etc/shadow")));
        QVERIFY(!refIconUrlAllowed(QStringLiteral("https://")));
        QVERIFY(!refIconUrlAllowed(QString()));
    }

    // The icon on a downloaded .deb's page: the one its launcher names, the biggest there is.
    void deb_icon_is_the_launchers_biggest()
    {
        const QStringList hicolor = {"./usr/bin/app", "./usr/share/icons/hicolor/48x48/apps/myapp.png",
                                     "./usr/share/icons/hicolor/256x256/apps/myapp.png", "./usr/share/icons/hicolor/128x128/apps/myapp.png",
                                     "./usr/share/icons/hicolor/512x512/apps/other.png"};
        QCOMPARE(debIconMember(hicolor, "myapp", "myapp"), QStringLiteral("./usr/share/icons/hicolor/256x256/apps/myapp.png"));
        QCOMPARE(debIconMember(hicolor + QStringList{"./usr/share/icons/hicolor/scalable/apps/myapp.svg"}, "myapp", "myapp"),
                 QStringLiteral("./usr/share/icons/hicolor/scalable/apps/myapp.svg"));
        QCOMPARE(debIconMember({"./usr/share/pixmaps/tool.xpm", "./usr/share/pixmaps/tool.png"}, "tool", "tool"), QStringLiteral("./usr/share/pixmaps/tool.png"));
        QCOMPARE(debIconMember({"./opt/vendor/app.png"}, "/opt/vendor/app.png", "app"), QStringLiteral("./opt/vendor/app.png"));
        // Google Chrome: its postinst installs the logos from /opt; the launcher says Icon=google-chrome
        const QStringList chrome = {"./opt/google/chrome/chrome", "./opt/google/chrome/product_logo_16.png", "./opt/google/chrome/product_logo_256.png",
                                    "./opt/google/chrome/product_logo_64.png", "./opt/google/chrome/default_apps/docs.png"};
        QCOMPARE(debIconMember(chrome, "google-chrome", "google-chrome-stable"), QStringLiteral("./opt/google/chrome/product_logo_256.png"));
        // a command-line tool has none: its page shows its initial
        QCOMPARE(debIconMember({"./usr/bin/bat", "./usr/share/doc/bat/README.md"}, "", "bat"), QString());
    }

    void deb_icon_never_picks_a_name_tar_would_read_as_an_option()
    {
        // A file name inside a hostile .deb, made to look like a logo: handed to tar it would run a command.
        const QString hostile = QStringLiteral("--checkpoint-action=exec=sh -c id myapp-logo.png");
        QCOMPARE(debIconMember({hostile}, "", "myapp"), QString());
        QCOMPARE(debIconMember({hostile, "./opt/myapp/myapp-logo.png"}, "", "myapp"), QStringLiteral("./opt/myapp/myapp-logo.png"));
        QCOMPARE(debIconMember({"usr/share/pixmaps/myapp.png"}, "myapp", "myapp"), QString());   // only ./ paths, as dpkg-deb lists them
    }

    void detects_each_kind()
    {
        QTemporaryDir dir;
        QCOMPARE(detectKind(write(dir, "steam.deb", "!<arch>\ndebian-binary   1342940400  0     0     100644  4         `\n2.0\n")), FileKind::Deb);
        QCOMPARE(detectKind(write(dir, "app.flatpakref", "[Flatpak Ref]\nName=org.example.App\nUrl=https://example.org/repo/\n")),
                 FileKind::FlatpakRef);
        QByteArray ai = elfHeader(true, 1000, 64, 10);
        ai[8] = 'A'; ai[9] = 'I'; ai[10] = 2;
        QCOMPARE(detectKind(write(dir, "Cool.AppImage", ai)), FileKind::AppImage);
        ai[10] = 1;
        QCOMPARE(detectKind(write(dir, "Old.AppImage", ai)), FileKind::OldAppImage);
        QCOMPARE(detectKind(write(dir, "x.flatpak", QByteArray("\0\0\0\0flatpak bundle-ish", 22))), FileKind::FlatpakBundle);
        QCOMPARE(detectKind(write(dir, "notes.deb", "hello, I am text")), FileKind::Unknown);
        QCOMPARE(detectKind(write(dir, "plain.elf", elfHeader(true, 1000, 64, 10))), FileKind::Unknown);  // an ELF but not an AppImage
        QCOMPARE(detectKind(dir.filePath("missing.deb")), FileKind::Unknown);
    }

    void apt_source_from_list_file_or_script()
    {
        QVERIFY(addsAptSource({"./usr/bin/steam", "./etc/apt/sources.list.d/steam-stable.list"}, {}));
        QVERIFY(addsAptSource({"./etc/apt/sources.list.d/vendor.sources"}, {}));
        QVERIFY(addsAptSource({"./usr/bin/x"}, {{"postinst", "echo 'deb http://x/ stable main' > /etc/apt/sources.list.d/x.list\n"}}));
        QVERIFY(addsAptSource({}, {{"postinst", "cat >> /etc/apt/sources.list <<EOF\n"}}));
        // Google Chrome: the directory comes from apt-config, the file is written later
        QVERIFY(addsAptSource({}, {{"postinst", "eval $(apt-config shell APT_SOURCESDIR 'Dir::Etc::sourceparts/d')\n"
                                                "SOURCES_FILE=\"$APT_SOURCESDIR/google-chrome.sources\"\n"}}));
        QVERIFY(!addsAptSource({"./usr/bin/steam", "./usr/share/keyrings/steam.gpg"}, {{"postinst", "update-desktop-database\n"}}));
    }

    void simulation_lists_what_gets_pulled_in()
    {
        const QString sim = QStringLiteral(
            "NOTE: This is only a simulation!\n"
            "The following NEW packages will be installed:\n  app-dummy steam-launcher\n"
            "Inst app-dummy (1.0 RoninOS:latest [all])\n"
            "Inst steam-launcher (1:1.0.0.81 local-deb [all])\n"
            "Conf app-dummy (1.0 RoninOS:latest [all])\n"
            "Conf steam-launcher (1:1.0.0.81 local-deb [all])\n");
        QCOMPARE(simulatedInstalls(sim, "steam-launcher"), QStringList{"app-dummy"});
        QVERIFY(missingFromSimulation(sim).isEmpty());
    }

    // Valve's steam_latest.deb on the owner's PC, 23 Dec: it takes the place of steam-devices, which
    // RoninOS installs. RoninHub called that "removing other software".
    void a_package_the_file_takes_the_place_of_is_not_lost()
    {
        const QString sim = QStringLiteral(
            "The following packages will be REMOVED:\n  steam-devices\n"
            "0 upgraded, 14 newly installed, 1 to remove and 0 not upgraded.\n"
            "Remv steam-devices [1:1.0.0.83~ds-3] [roninos-desktop:amd64 ]\n"
            "Inst steam-launcher (1:1.0.0.87 local-deb [amd64])\n");
        QHash<QString, QString> steam{{"Package", "steam-launcher"},
                                      {"Conflicts", "steam-devices, steam-installer"},
                                      {"Replaces", "steam, steam-devices, steam-installer, steam64"},
                                      {"Provides", "steam, steam-devices, steam-installer"}};
        QCOMPARE(simulatedRemovals(sim), QStringList{"steam-devices"});
        QVERIFY(lostWith(simulatedRemovals(sim), steam, {}).isEmpty());
        // another package goes with it: that one is lost
        QCOMPARE(lostWith(simulatedRemovals(sim + "Remv roninos-desktop [0.7]\nPurg libfoo:i386 [1]\n"), steam, {}), (QStringList{"roninos-desktop", "libfoo"}));
        // versions and alternatives in the fields
        steam["Replaces"] = "steam-devices (<< 2)";
        steam["Provides"] = "other, steam-devices (= 1:1.0.0.87)";
        QVERIFY(lostWith({"steam-devices"}, steam, {}).isEmpty());
        // it says it replaces it, not that it does its work; and the other way round
        steam["Provides"] = "steam";
        QCOMPARE(lostWith({"steam-devices"}, steam, {}), QStringList{"steam-devices"});
        steam["Provides"] = "steam-devices";
        steam["Replaces"] = "steam";
        QCOMPARE(lostWith({"steam-devices"}, steam, {}), QStringList{"steam-devices"});
        // a file can't take the place of RoninOS's own, whatever it says of itself
        const QHash<QString, QString> bad{{"Provides", "dms, roninos-session, linux-image-6.12, steam-devices"},
                                          {"Replaces", "dms, roninos-session, linux-image-6.12, steam-devices"}};
        QCOMPARE(lostWith({"dms", "roninos-session", "linux-image-6.12", "steam-devices"}, bad, {"dms"}),
                 (QStringList{"dms", "roninos-session", "linux-image-6.12"}));
    }

    // An older .deb than the one installed: apt would downgrade it, and the page says why it
    // can't be installed instead of failing at the end.
    void older_deb_than_the_installed_one_is_found()
    {
        const QString sim = QStringLiteral(
            "Reading package lists...\n"
            "The following packages will be DOWNGRADED:\n"
            "  bat\n"
            "0 upgraded, 0 newly installed, 1 downgraded, 0 to remove and 4 not upgraded.\n"
            "Inst bat [0.24.0] (0.23.0 /home/ronin/t/bat_0.23.0_amd64.deb)\n"
            "Conf bat (0.23.0 /home/ronin/t/bat_0.23.0_amd64.deb)\n");
        QCOMPARE(downgradedFrom(sim, "bat"), QStringLiteral("0.24.0"));
        QCOMPARE(downgradedFrom(sim, "batcat"), QString());
        const QString upgrade = QStringLiteral(
            "The following packages will be upgraded:\n  bat\n"
            "Inst bat [0.23.0] (0.24.0 /home/ronin/t/bat_0.24.0_amd64.deb)\n");
        QCOMPARE(downgradedFrom(upgrade, "bat"), QString());
    }

    void missing_dependency_is_named()
    {
        const QString sim = QStringLiteral(
            "Some packages could not be installed.\n"
            "The following packages have unmet dependencies:\n"
            " steam-launcher : Depends: libfoo1 (>= 2) but it is not installable\n"
            "                  PreDepends: libbar but it is not going to be installed\n"
            "E: Unable to correct problems, you have held broken packages.\n");
        QCOMPARE(missingFromSimulation(sim), (QStringList{"libfoo1 (>= 2)", "libbar"}));
        QVERIFY(simulatedInstalls(sim, "steam-launcher").isEmpty());
    }

    // Review 25 Dec: an app with only one of these read "Nothing beyond its own sandbox", and an update that began to
    // ask for one said nothing.
    void no_permission_is_passed_over_data()
    {
        QTest::addColumn<QByteArray>("asks");
        QTest::addColumn<QString>("says");
        const auto session = [](const char *line) { return QByteArray("[Session Bus Policy]\n") + line + "\n"; };
        const auto system = [](const char *line) { return QByteArray("[System Bus Policy]\n") + line + "\n"; };
        const auto context = [](const char *line) { return QByteArray("[Context]\n") + line + "\n"; };
        const QString passwords = "Use the passwords saved on this PC", outside = "Run programs outside its sandbox",
                      desktop = "Talk to other apps and the desktop", services = "Talk to other system services", rest = "Use other parts of this PC";
        QTest::newRow("passwords") << session("org.freedesktop.secrets=talk") << passwords;
        QTest::newRow("passwords, own") << session("org.freedesktop.secrets=own") << passwords;
        QTest::newRow("kwallet") << session("org.kde.kwalletd6=talk") << passwords;
        QTest::newRow("outside, own") << session("org.freedesktop.Flatpak=own") << outside;
        QTest::newRow("systemd") << session("org.freedesktop.systemd1=talk") << outside;
        QTest::newRow("other apps' permissions") << session("org.freedesktop.impl.portal.PermissionStore=talk") << "Change what other apps are allowed to do";
        QTest::newRow("dconf") << session("ca.desrt.dconf=talk") << "Change the desktop's settings";
        QTest::newRow("another name") << session("org.freedesktop.Notifications=talk") << desktop;
        QTest::newRow("a name of its own") << session("org.mpris.MediaPlayer2.example=own") << desktop;
        QTest::newRow("disks") << system("org.freedesktop.UDisks2=talk") << "Manage the PC's disks";
        QTest::newRow("network connections") << system("org.freedesktop.NetworkManager=talk") << "See and change the network connections";
        QTest::newRow("bluetooth") << system("org.bluez=talk") << "Use Bluetooth";
        QTest::newRow("bluetooth itself") << context("features=bluetooth;") << "Use Bluetooth";
        QTest::newRow("another service") << system("org.freedesktop.UPower=talk") << services;
        QTest::newRow("a service of its own") << system("org.example.Service=own") << services;
        QTest::newRow("gpg") << context("sockets=wayland;gpg-agent;") << "Use your GPG keys";
        QTest::newRow("usb") << context("devices=usb;") << "Use USB devices";
        QTest::newRow("usb at times") << context("devices=if:usb:!has-usb-portal;") << "Use USB devices";
        QTest::newRow("usb, asking") << QByteArray("[USB Devices]\nenumerable-devices=vnd:1050;\n") << "Ask to use some USB devices";
        QTest::newRow("shared memory") << context("devices=shm;") << rest;
        QTest::newRow("ipc alone") << context("shared=ipc;\nsockets=wayland;") << rest;
        QTest::newRow("debugging") << context("features=devel;") << rest;
        QTest::newRow("one not known yet") << context("sockets=wayland;something-new;") << rest;
    }
    void no_permission_is_passed_over()
    {
        QFETCH(QByteArray, asks);
        QFETCH(QString, says);
        QCOMPARE(plainPermissions(asks), QStringList{says});
        // an update that begins to ask for it, of an app that can already read every file
        const QByteArray before = "[Context]\nshared=network;ipc;\nsockets=x11;\nfilesystems=host;\n";
        const QStringList had = plainPermissions(before);
        const QByteArray after = asks.startsWith("[Context]\n") ? QByteArray(asks).insert(10, "filesystems=host;\n") : before + "\n" + asks;
        QCOMPARE(newPermissions(had, plainPermissions(after)), QStringList{says});
        QCOMPARE(newPermissions(plainPermissions(after), plainPermissions(after)), QStringList{});
    }
    void a_wildcard_reaches_what_it_covers()
    {
        const QStringList all = plainPermissions("[Session Bus Policy]\norg.freedesktop.*=talk\n");
        QVERIFY(all.contains("Use the passwords saved on this PC"));
        QVERIFY(all.contains("Run programs outside its sandbox"));
        QVERIFY(all.contains("Talk to other apps and the desktop"));
        QVERIFY(!plainPermissions("[Session Bus Policy]\norg.freedesktop.secretsx.*=talk\n").contains("Use the passwords saved on this PC"));
    }
    void nothing_is_said_only_when_there_is_nothing()
    {
        for (const char *none : {"[Context]\nshared=ipc;\nsockets=wayland;fallback-x11;\n", "[Context]\nsockets=!x11;!gpg-agent;\ndevices=!all;\nshared=!network;\n",
                                 "[Session Bus Policy]\norg.freedesktop.secrets=none\norg.example.Other=see\n", "[Context]\nfeatures=multiarch;\npersistent=.app;\n"})
            QVERIFY2(plainPermissions(none).isEmpty(), qPrintable(plainPermissions(none).join(" | ")));
    }

    void permissions_in_plain_words()
    {
        const QStringList p = plainPermissions(
            "[Application]\nname=org.example.App\n\n[Context]\nshared=network;ipc;\nsockets=x11;wayland;pulseaudio;\n"
            "devices=all;\nfilesystems=host:ro;xdg-download;\n\n[Session Bus Policy]\norg.freedesktop.Flatpak=talk\n");
        QVERIFY(p.contains("Use the internet"));
        QVERIFY(p.contains("Show windows with X11, which lets it see other apps' windows"));
        QVERIFY(p.contains("Play and record sound"));
        QVERIFY(p.contains("Use all devices, such as cameras and game controllers"));
        QVERIFY(p.contains("Read all files on this computer"));
        QVERIFY(p.contains("Read and change your Downloads folder"));
        QVERIFY(p.contains("Run programs outside its sandbox"));
        QVERIFY(plainPermissions("[Application]\nname=org.example.Quiet\n").isEmpty());
        QCOMPARE(plainPermissions("[Context]\nfilesystems=home;\n"), QStringList{"Read and change all your files"});
        // what store apps ask for most, never as flatpak's own names
        QCOMPARE(plainPermissions("[Context]\nfilesystems=xdg-config/kdeglobals:ro;xdg-run/gvfs;xdg-config/MangoHud:ro;xdg-run/app/com.example.Chat;xdg-data/Steam;\n"),
                 (QStringList{"Read the desktop's colours and fonts", "Read and change files on network drives and phones", "Read the folder ~/.config/MangoHud",
                              "Read and change what other programs share in app/com.example.Chat", "Read and change the folder ~/.local/share/Steam"}));
    }

    void elf_end_finds_the_squashfs()
    {
        QCOMPARE(elfEnd(elfHeader(true, 186920, 64, 30)), qint64(186920 + 64 * 30));
        QCOMPARE(elfEnd(elfHeader(false, 9000, 40, 25)), qint64(9000 + 40 * 25));
        QCOMPARE(elfEnd("not an elf at all, just some longer text to pass sixty-four bytes......"), qint64(0));
        QCOMPARE(elfEnd("\x7f" "ELF"), qint64(0));  // too short
    }

    void launcher_quotes_and_field_codes()
    {
        const QString embedded = QStringLiteral(
            "[Desktop Entry]\nType=Application\nName=Cool App\nName[es]=App Genial\nComment=Does things\n"
            "Exec=AppRun --flag %U\nIcon=coolapp\nCategories=Utility;\nTerminal=false\nX-AppImage-Version=2.1\nActions=New;\n\n"
            "[Desktop Action New]\nName=New\nExec=AppRun --new\n");
        const QString l = makeLauncher(embedded, "/home/ronin/Applications/Cool App $x%.AppImage", "/icons/cool.png");
        const QStringList lines = l.split('\n');
        QVERIFY2(lines.contains(R"(Exec="/home/ronin/Applications/Cool App \\$x%%.AppImage" --flag %U)"), qPrintable(l));
        QVERIFY(lines.contains("TryExec=/home/ronin/Applications/Cool App $x%.AppImage"));
        QVERIFY(lines.contains("X-RoninHub-AppImage=/home/ronin/Applications/Cool App $x%.AppImage"));
        QVERIFY(lines.contains("Name=Cool App"));
        QVERIFY(lines.contains("Name[es]=App Genial"));
        QVERIFY(lines.contains("Icon=/icons/cool.png"));
        QVERIFY(lines.contains("X-AppImage-Version=2.1"));
        QCOMPARE(lines.first(), QStringLiteral("[Desktop Entry]"));
        QVERIFY(!l.contains("Desktop Action"));
        QVERIFY(!l.contains("Actions="));
        QVERIFY(!l.contains("AppRun"));
        QCOMPARE(quoteExecArg("/a/b"), QStringLiteral("\"/a/b\""));
        QCOMPARE(quoteExecArg(R"(/a/"q"`b`\c)"), QStringLiteral(R"("/a/\\"q\\"\\`b\\`\\\\c")"));
        // no Exec inside: the AppImage itself, no icon: a generic one
        const QString bare = makeLauncher("[Desktop Entry]\nName=Bare\n", "/A/bare.AppImage", QString());
        QVERIFY(bare.split('\n').contains("Exec=\"/A/bare.AppImage\""));
        QVERIFY(bare.split('\n').contains("Icon=application-x-executable"));
        QVERIFY(bare.split('\n').contains("Type=Application"));
    }

    void launcher_has_no_mime_types()
    {
        const QString l = makeLauncher("[Desktop Entry]\nName=X\nExec=AppRun %F\nMimeType=text/plain;image/png;\n", "/A/x.AppImage", "/i.png");
        QVERIFY(!l.contains("MimeType"));
    }

    void slug_is_safe()
    {
        QCOMPARE(appImageSlug("Cool App-2.1-x86_64.AppImage"), QStringLiteral("Cool-App-2.1-x86_64"));
        QCOMPARE(appImageSlug("../../evil name$.appimage"), QStringLiteral("evil-name"));
        QCOMPARE(appImageSlug(".AppImage"), QStringLiteral("app"));
        QCOMPARE(appImageSlug("Krita"), QStringLiteral("Krita"));
    }

    // A 64-bit ELF with a .upd_info section holding text, as appimagetool writes it.
    static QByteArray elfWithUpdateInfo(const QByteArray &text)
    {
        const QByteArray names("\0.upd_info\0.shstrtab\0", 21);
        QByteArray upd = text;
        upd.resize(1024, '\0');
        const quint64 updOff = 64, strOff = updOff + upd.size(), shOff = strOff + names.size();
        QByteArray h = elfHeader(true, shOff, 64, 3);
        qToLittleEndian<quint16>(2, h.data() + 0x3E);  // e_shstrndx
        QByteArray sh(64 * 3, '\0');
        auto put = [&](int i, quint32 name, quint32 type, quint64 off, quint64 size) {
            char *d = sh.data() + 64 * i;
            qToLittleEndian<quint32>(name, d);
            qToLittleEndian<quint32>(type, d + 4);
            qToLittleEndian<quint64>(off, d + 24);
            qToLittleEndian<quint64>(size, d + 32);
        };
        put(1, 1, 1, updOff, upd.size());            // .upd_info, PROGBITS
        put(2, 11, 3, strOff, names.size());         // .shstrtab, STRTAB
        return h + upd + names + sh;
    }

    void update_info_is_read_from_the_elf_section()
    {
        const QByteArray elf = elfWithUpdateInfo("zsync|https://example.org/Cool-latest.AppImage.zsync");
        QCOMPARE(elfEnd(elf), qint64(elf.size()));
        QCOMPARE(appImageUpdateInfo(elf), QStringLiteral("zsync|https://example.org/Cool-latest.AppImage.zsync"));
        QCOMPARE(appImageUpdateInfo(elfWithUpdateInfo("")), QString());
        QCOMPARE(appImageUpdateInfo(elfHeader(true, 64, 64, 0)), QString());  // no sections
        QCOMPARE(appImageUpdateInfo("garbage"), QString());
        QByteArray truncated = elfWithUpdateInfo("zsync|x");
        truncated.chop(100);  // section headers cut off
        QCOMPARE(appImageUpdateInfo(truncated), QString());
    }

    void update_info_forms()
    {
        UpdateSource u = parseUpdateInfo("zsync|https://example.org/Cool-latest.AppImage.zsync");
        QCOMPARE(u.kind, UpdateSource::Zsync);
        QCOMPARE(u.url, QStringLiteral("https://example.org/Cool-latest.AppImage.zsync"));
        u = parseUpdateInfo("gh-releases-zsync|probonopd|Etcher|latest|Etcher-*x86_64.AppImage.zsync");
        QCOMPARE(u.kind, UpdateSource::GitHubZsync);
        QCOMPARE(u.owner, QStringLiteral("probonopd"));
        QCOMPARE(u.repo, QStringLiteral("Etcher"));
        QCOMPARE(u.tag, QStringLiteral("latest"));
        QCOMPARE(u.glob, QStringLiteral("Etcher-*x86_64.AppImage.zsync"));
        QCOMPARE(parseUpdateInfo("pling-v1-zsync|1234567|Cool-*.AppImage").kind, UpdateSource::Unsupported);
        QCOMPARE(parseUpdateInfo("").kind, UpdateSource::None);
        QCOMPARE(parseUpdateInfo("zsync|ftp://x/y.zsync").kind, UpdateSource::Unsupported);   // http(s) only
        // over plain http anyone on the network could swap the file and its checksum together
        QCOMPARE(parseUpdateInfo("zsync|http://example.org/Cool.AppImage.zsync").kind, UpdateSource::Unsupported);
        QCOMPARE(parseUpdateInfo("zsync|http://127.0.0.1:8770/Cool.AppImage.zsync").kind, UpdateSource::Zsync);  // this machine
        QVERIFY(updateUrlAllowed(QUrl("https://example.org/a.zsync")));
        QVERIFY(updateUrlAllowed(QUrl("http://localhost:8000/a.zsync")));
        QVERIFY(!updateUrlAllowed(QUrl("http://example.org/a.zsync")));
        QVERIFY(!updateUrlAllowed(QUrl("http://127.0.0.1.example.org/a.zsync")));
        QVERIFY(!updateUrlAllowed(QUrl("ftp://example.org/a.zsync")));
        QCOMPARE(parseUpdateInfo("gh-releases-zsync|a|b").kind, UpdateSource::Unsupported);   // too few fields
    }

    // Section headers "at" an offset that wraps round past 2^64 to inside the file.
    void hostile_elf_headers_are_refused_without_reading_outside_the_file()
    {
        QByteArray elf(64 + 512, '\0');
        elf.replace(0, 4, "\x7f" "ELF");
        elf[4] = 2;  // 64-bit
        elf[5] = 1;  // little-endian
        const quint64 shoff = quint64(0) - 64 * 65535 + 256;  // shoff + 64 * 65535 == 256
        qToLittleEndian<quint64>(shoff, elf.data() + 0x28);
        qToLittleEndian<quint16>(64, elf.data() + 0x3A);
        qToLittleEndian<quint16>(65535, elf.data() + 0x3C);
        qToLittleEndian<quint16>(0, elf.data() + 0x3E);
        QCOMPARE(elfEnd(elf), qint64(0));
        QCOMPARE(appImageUpdateInfo(elf), QString());
    }

    void zsync_header_is_read()
    {
        const QByteArray z = "zsync: 0.6.2\nFilename: Cool-2.2-x86_64.AppImage\nMTime: Tue, 08 Dec 2026 10:00:00 +0000\n"
                             "Blocksize: 2048\nLength: 123456\nHash-Lengths: 2,2,5\nURL: Cool-2.2-x86_64.AppImage\n"
                             "SHA-1: 0123456789abcdef0123456789abcdef01234567\n\n\x01\x02binary";
        const ZsyncHeader h = parseZsyncHeader(z);
        QVERIFY(h.valid());
        QCOMPARE(h.filename, QStringLiteral("Cool-2.2-x86_64.AppImage"));
        QCOMPARE(h.url, QStringLiteral("Cool-2.2-x86_64.AppImage"));
        QCOMPARE(h.length, qint64(123456));
        QCOMPARE(h.sha1, QStringLiteral("0123456789abcdef0123456789abcdef01234567"));
        QVERIFY(!parseZsyncHeader("<html>not found</html>").valid());
    }

    void release_asset_is_picked_by_name()
    {
        const QByteArray json =
            "{\"tag_name\":\"v2.2\",\"assets\":["
            "{\"name\":\"Cool-2.2-aarch64.AppImage.zsync\",\"browser_download_url\":\"https://github.com/o/r/releases/download/v2.2/Cool-2.2-aarch64.AppImage.zsync\"},"
            "{\"name\":\"Cool-2.2-x86_64.AppImage.zsync\",\"browser_download_url\":\"https://github.com/o/r/releases/download/v2.2/Cool-2.2-x86_64.AppImage.zsync\"}]}";
        QCOMPARE(releaseAssetUrl(json, "Cool-*x86_64.AppImage.zsync"),
                 QStringLiteral("https://github.com/o/r/releases/download/v2.2/Cool-2.2-x86_64.AppImage.zsync"));
        QCOMPARE(releaseAssetUrl(json, "Other-*.zsync"), QString());
        QCOMPARE(releaseAssetUrl("not json", "*"), QString());
    }

    void control_fields_are_parsed()
    {
        const auto f = parseControl("Package: steam-launcher\nVersion: 1:1.0.0.81\nDescription: Launcher for the Steam platform\n "
                                    "Steam is a software distribution service.\nMaintainer: Valve Corporation <linux@steampowered.com>\n");
        QCOMPARE(f.value("Package"), QStringLiteral("steam-launcher"));
        QCOMPARE(f.value("Version"), QStringLiteral("1:1.0.0.81"));
        QCOMPARE(f.value("Description").section('\n', 0, 0), QStringLiteral("Launcher for the Steam platform"));
        QCOMPARE(f.value("Maintainer"), QStringLiteral("Valve Corporation <linux@steampowered.com>"));
    }
};

QTEST_GUILESS_MAIN(TstLocalFile)
#include "tst_localfile.moc"
