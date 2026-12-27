#include <QtTest>
#include <cerrno>

#include "dpkgstatus.h"
#include "rules.h"
#include "vendorapps.h"

static QString fixture(const QString &name)
{
    QFile f(QStringLiteral(FIXTURES "/apt/") + name);
    if (!f.open(QIODevice::ReadOnly))
        return {};
    return QString::fromUtf8(f.readAll());
}

class TstHelperRules : public QObject
{
    Q_OBJECT
    const QSet<QString> important{QStringLiteral("coreutils"), QStringLiteral("apt")};
private slots:
    // Copying a downloaded file into the helper's spool: a full disk says so, not "couldn't read".
    void a_full_disk_while_copying_says_so()
    {
        QCOMPARE(copyFailureMessage(ENOSPC), QStringLiteral("There isn't enough free space to install this app."));
        QCOMPARE(copyFailureMessage(EDQUOT), QStringLiteral("There isn't enough free space to install this app."));
        QCOMPARE(copyFailureMessage(EIO), QStringLiteral("RoninHub couldn't read this file."));
    }

    // Why Valve's .deb couldn't be fetched: apt's own words (trixie's 3.0, 23 Dec 2026).
    void a_makers_deb_that_cant_be_fetched_says_why()
    {
        const VendorApp steam{"com.valvesoftware.Steam", "Steam", "Valve", "steam-launcher", "https://repo.steampowered.com/steam", "stable", "steam", "/k.gpg"};
        const QString offline = "Couldn't install Steam. Check your internet connection and try again.";
        const QString down = "Couldn't install Steam: Valve's server isn't answering. Try again later.";
        const QString notTheirs = "Couldn't install Steam: what Valve's server sent isn't signed by Valve, so nothing was installed. Try again later.";
        const QString noFile = "E: Some index files failed to download. They have been ignored, or old ones used instead.\n";
        const QList<QPair<QString, QString>> cases{
            {"E: Failed to fetch https://repo.steampowered.com/steam/dists/stable/InRelease  Could not resolve 'repo.steampowered.com'\n" + noFile, offline},
            {"E: Failed to fetch https://repo.steampowered.com/steam/dists/stable/InRelease  Temporary failure resolving 'repo.steampowered.com'\n" + noFile, offline},
            {"E: Failed to fetch https://repo.steampowered.com/steam/dists/stable/InRelease  Cannot initiate the connection to repo.steampowered.com:443 (::1). - connect (101: Network is unreachable)\n", offline},
            {"E: Failed to fetch http://127.0.0.1:8099/dists/stable/InRelease  Clearsigned file isn't valid, got 'NOSPLIT' (does the network require authentication?)\n"
             "E: The repository 'http://127.0.0.1:8099 stable InRelease' is not signed.\n", offline},
            {"  Could not connect to 127.0.0.1:9 (127.0.0.1). - connect (111: Connection refused)\n"
             "E: Failed to fetch http://127.0.0.1:9/steam/dists/stable/InRelease  Unable to connect to 127.0.0.1:9:\n" + noFile, down},
            {"  Cannot initiate the connection to x:443 (::2). - connect (101: Network is unreachable) Could not connect to x:443 (1.2.3.4), connection timed out\n", down},
            {"E: The repository 'http://127.0.0.1:8099 stable Release' does not have a Release file.\n", down},
            {"E: Failed to fetch https://repo.steampowered.com/x.deb  503  Service Unavailable [IP: 1.2.3.4 443]\n", down},
            {"W: OpenPGP signature verification failed: https://repo.steampowered.com/steam stable InRelease: Sub-process /usr/bin/sqv returned an error code (1), error message is: Missing key BA18\n"
             "E: The repository 'https://repo.steampowered.com/steam stable InRelease' is not signed.\n", notTheirs},
            {"E: The repository 'http://127.0.0.1:8099 stable Release' is not signed.\n", notTheirs},
            {"E: Failed to fetch http://127.0.0.1:8099/pool/steam-launcher_1_all.deb  Hash Sum mismatch\n", notTheirs},
            {"E: Failed to fetch http://127.0.0.1:8099/pool/steam-launcher_1_all.deb  File has unexpected size (642 != 640). Mirror sync in progress?\n", notTheirs},
            {"E: You don't have enough free space in /var/lib/roninhub/vendor/archives/.\n", "There isn't enough free space to install Steam."},
        };
        for (const auto &[output, message] : cases)
            QVERIFY2(vendorFailure(output, steam) == message, qPrintable(output + vendorFailure(output, steam)));
        // apt 3.0 says this of a list cut short, and of a good one when its temporary files don't fit
        const QString notSplit = "W: OpenPGP signature verification failed: https://repo.steampowered.com/steam stable InRelease: Splitting up "
                                 "/var/lib/roninhub/vendor/lists/partial/repo.steampowered.com_steam_dists_stable_InRelease into data and signature failed\n"
                                 "E: The repository 'https://repo.steampowered.com/steam stable InRelease' is not signed.\n";
        QCOMPARE(vendorFailure(notSplit, steam), notTheirs);
        QCOMPARE(vendorFailure(notSplit, steam, true), QStringLiteral("There isn't enough free space to install Steam."));
        QCOMPARE(vendorFailure(cases.first().first, steam, true), offline);
        QVERIFY(noRoomLeft(notSplit, true) && !noRoomLeft(notSplit, false));
        QVERIFY(noRoomLeft("E: Write error - write (28: No space left on device)\n", false));
        QVERIFY(!noRoomLeft(cases.first().first, true));
        QCOMPARE(vendorSourceLine(steam), QStringLiteral("deb [arch=amd64 signed-by=/k.gpg] https://repo.steampowered.com/steam stable steam\n"));
        QVERIFY(vendorSourceFile(steam).endsWith("Suites: stable\nComponents: steam\nArchitectures: amd64\nSigned-By: /k.gpg\n"));
        const VendorApp folder{"io.dbeaver.DBeaverCommunity", "DBeaver Community", "DBeaver", "dbeaver-ce", "https://dbeaver.io/debs/dbeaver-ce", "/", "", "/k.gpg"};
        QCOMPARE(vendorSourceLine(folder), QStringLiteral("deb [arch=amd64 signed-by=/k.gpg] https://dbeaver.io/debs/dbeaver-ce /\n"));
        QVERIFY(vendorSourceFile(folder).endsWith("Suites: /\nArchitectures: amd64\nSigned-By: /k.gpg\n"));
        QVERIFY(signatureRefused("E: The repository 'https://x stable InRelease' is not signed.\n"));
        QVERIFY(!signatureRefused("E: ... got 'NOSPLIT' (does the network require authentication?)\nE: The repository 'x' is not signed.\n"));
        QVERIFY(!signatureRefused("E: Failed to fetch https://x/y  Could not resolve 'x'\n"));
        QVERIFY(vendorPreferences(steam).endsWith("Package: *\nPin: origin \"repo.steampowered.com\"\nPin-Priority: 100\n"));
    }

    // Makers publish their key as text or as it is; several blocks in one file are all of them.
    void a_makers_key_is_read_as_it_publishes_it()
    {
        const QByteArray one = QByteArray::fromHex("99010d04") + QByteArray(80, 'a'), two = QByteArray::fromHex("c60102") + QByteArray(10, 'b');
        const auto armoured = [](const QByteArray &key, const char *head = "") {
            QByteArray text = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n" + QByteArray(head) + "\n";
            const QByteArray b = key.toBase64();
            for (qsizetype i = 0; i < b.size(); i += 64)
                text += b.mid(i, 64) + "\n";
            return text + "=AbCd\n-----END PGP PUBLIC KEY BLOCK-----\n";
        };
        QCOMPARE(publicKeys(one), one);
        QCOMPARE(publicKeys("a note first\n" + armoured(one, "Version: BSN Pgp v1.1.0.0\n") + armoured(two)), one + two);
        QCOMPARE(publicKeys(armoured(one).replace("\n", "\r\n")), one);
        QVERIFY(publicKeys("<html>Sign in to the network</html>").isEmpty());
        QVERIFY(publicKeys(armoured("not a key")).isEmpty());
        QVERIFY(publicKeys(armoured(QByteArray::fromHex("9501"))).isEmpty());   // a secret key
        QVERIFY(publicKeys({}).isEmpty());
        QCOMPARE(publicKeys(armouredKeys(one)), one);
        QVERIFY(armouredKeys("123456789").contains("\n=Ic8C\n"));   // CRC-24's published check value, 21cf02
        for (const QFileInfo &f : QDir(QStringLiteral(SHIPPED_DATA "/keys")).entryInfoList({"*.gpg"})) {
            QFile file(f.filePath());
            QVERIFY(file.open(QIODevice::ReadOnly));
            const QByteArray key = file.readAll();
            QVERIFY2(!key.isEmpty() && publicKeys(key) == key, qPrintable(f.fileName()));
        }
    }

    void greetd_autologin_on_adds_initial_session_for_the_user()
    {
        const QString config = "[terminal]\nvt = 7\n\n[default_session]\ncommand = \"greeter\"\nuser = \"_greetd\"\n";
        const QString on = greetdWithAutologin(config, "ana", true);
        QVERIFY(on.startsWith(config));
        QVERIFY2(on.contains("\n[initial_session]\ncommand = \"/usr/bin/roninos-session\"\nuser = \"ana\"\n"), qPrintable(on));
        QCOMPARE(greetdWithAutologin(on, "ana", true), on);  // twice: one section
        QVERIFY(greetdWithAutologin(on, "ben", true).contains("user = \"ben\""));
        QVERIFY(!greetdWithAutologin(on, "ben", true).contains("user = \"ana\""));
    }

    void greetd_autologin_off_removes_only_initial_session()
    {
        const QString config = "[default_session]\ncommand = \"greeter\"\nuser = \"_greetd\"\n\n"
                               "[initial_session]\ncommand = \"/usr/bin/roninos-session\"\nuser = \"ana\"\n\n"
                               "[terminal]\nvt = 7\n";
        const QString off = greetdWithAutologin(config, "ana", false);
        QVERIFY(!off.contains("initial_session"));
        QVERIFY(!off.contains("user = \"ana\""));
        QVERIFY(off.contains("[default_session]\ncommand = \"greeter\"\nuser = \"_greetd\""));
        QVERIFY(off.contains("[terminal]\nvt = 7"));
    }

    void greetd_autologin_refuses_odd_user_names()
    {
        QVERIFY(greetdWithAutologin("", "ana\"\ncommand = \"x", true).isNull());
        QVERIFY(greetdWithAutologin("", "ana\n", true).isNull());  // '$' alone allowed a last newline
    }

    // lines of a real `apt-get -s install --install-recommends` of Valve's Steam (23 Dec)
    void only_a_failed_download_is_tried_again()
    {
        QVERIFY(downloadFailed("Err:1 http://x y\nE: Failed to fetch http://x/a.deb  404  Not Found\nE: Unable to fetch some archives, maybe run apt-get update?\n"));
        QVERIFY(!downloadFailed("E: Sub-process /usr/bin/dpkg returned an error code (1)\n"));
        QVERIFY(!downloadFailed(""));
    }
    void what_a_simulation_installs()
    {
        const QString sim = "NOTE: This is only a simulation!\n"
                            "Inst steam-launcher (1:1.0.0.87 Steam launcher:repo.steampowered.com [all])\n"
                            "Inst libgpg-error-l10n (1.51-4 Debian:13.8/stable [all])\n"
                            "Inst libegl-mesa0:i386 (26.1.6-1~bpo13+1 Debian Backports:stable-backports, RoninOS:trixie [i386])\n"
                            "Inst steam-libs-i386:i386 [1:1.0.0.83~ds-3] (1:1.0.0.87 Steam launcher:repo.steampowered.com [i386])\n"
                            "Inst steam-libs-amd64 (1:1.0.0.87 Steam launcher:repo.steampowered.com [amd64]) []\n"
                            "Conf steam-libs-amd64 (1:1.0.0.87 Steam launcher:repo.steampowered.com [amd64])\n";
        QCOMPARE(simulatedVersions(sim, "steam-launcher"),
                 (QStringList{"libgpg-error-l10n=1.51-4", "libegl-mesa0:i386=26.1.6-1~bpo13+1", "steam-libs-i386:i386=1:1.0.0.87",
                              "steam-libs-amd64:amd64=1:1.0.0.87"}));
    }

    void rejects_hostile_names()
    {
        for (const QString &n : {QStringLiteral("-o=APT::x"), QStringLiteral("foo;rm"), QStringLiteral("../x"), QStringLiteral("Foo"),
                                 QStringLiteral(""), QString(300, QLatin1Char('a')), QStringLiteral("foo bar"), QStringLiteral("foo\nbar"),
                                 QStringLiteral("foo/bar"), QStringLiteral("foo=1.0"), QStringLiteral("bash\n")})
            QVERIFY2(!validPackageName(n), qPrintable(n));
    }
    void accepts_debian_names()
    {
        for (const QString &n : {QStringLiteral("g++"), QStringLiteral("libqt6core6t64"), QStringLiteral("localsend"), QStringLiteral("0ad"),
                                 QStringLiteral("python3.13")})
            QVERIFY2(validPackageName(n), qPrintable(n));
    }
    // apt lists a package of the second architecture as name:arch ("libc6:i386"); a chosen update
    // can be one of those, and nothing else may ride on the colon (audit 2026-12-15).
    void accepts_an_update_of_the_other_architecture()
    {
        for (const QString &n : {QStringLiteral("libc6:i386"), QStringLiteral("libgl1-mesa-dri:i386"), QStringLiteral("foo"),
                                 QStringLiteral("libqt6core6t64:amd64")})
            QVERIFY2(validUpgradeName(n), qPrintable(n));
        for (const QString &n : {QStringLiteral("foo:"), QStringLiteral(":i386"), QStringLiteral("foo:i386:amd64"), QStringLiteral("foo:I386"),
                                 QStringLiteral("foo:-o"), QStringLiteral("-o:i386"), QStringLiteral("foo:i386 bar"), QStringLiteral("foo:i386\n"),
                                 QStringLiteral("foo:") + QString(40, QLatin1Char('a'))})
            QVERIFY2(!validUpgradeName(n), qPrintable(n));
    }
    void refuses_removal_that_drags_the_desktop()
    {
        const auto v = checkRemoval(fixture("remove-drags-desktop.txt"), protectedPackages(), important);
        QVERIFY(!v.allowed);
        QCOMPARE(v.message, QStringLiteral("Removing this would also remove parts of RoninOS."));
    }
    // review of lab/roninhub-audit8: a purge's simulation says "Purg", not "Remv" (real trixie apt,
    // fixtures/apt/purge-ninja.txt): it removes the package all the same
    void a_purge_simulation_removes_too()
    {
        QVERIFY(checkRemoval(fixture("purge-ninja.txt"), protectedPackages(), important).allowed);
        QVERIFY(!checkRemoval("Purg systemd [257]\n", protectedPackages(), important).allowed);
        QVERIFY(!checkRemoval("Purg linux-image-6.12.57+deb13-amd64 [6.12.57-1]\n", protectedPackages(), important).allowed);
    }
    void refuses_kernel_and_important()
    {
        QVERIFY(!checkRemoval(fixture("remove-kernel.txt"), protectedPackages(), important).allowed);
        QVERIFY(!checkRemoval(fixture("remove-important.txt"), protectedPackages(), important).allowed);
    }
    void allows_plain_app_removal()
    {
        const auto v = checkRemoval(fixture("remove-plain.txt"), protectedPackages(), important);
        QVERIFY(v.allowed);
    }
    void removal_of_nothing_is_not_allowed()
    {
        QVERIFY(!checkRemoval(fixture("remove-nothing.txt"), protectedPackages(), important).allowed);
        QCOMPARE(checkRemoval(fixture("remove-nothing.txt"), protectedPackages(), important).message, QStringLiteral("This app isn't installed."));
        const auto full = checkRemoval("Reading package lists...\nE: Write error - write (28: No space left on device)\n"
                                       "E: The package lists or status file could not be parsed or opened.\n", protectedPackages(), important);
        QVERIFY(!full.allowed);
        QCOMPARE(full.message, QStringLiteral("There isn't enough free space to remove this app. Free up some space and try again."));
    }
    void protected_list_names_the_system()
    {
        for (const char *p : {"roninos-desktop", "roninos-session", "dms", "roninhub", "roninos-branding", "roninos-archive-keyring", "systemd", "apt", "dpkg"})
            QVERIFY(protectedPackages().contains(QLatin1String(p)));
        // independent audit of main 2026-12-16: the login screen is the system's too, and the list
        // is the file the boot repair reads, without its comments
        QVERIFY(protectedPackages().contains(QStringLiteral("greetd")));
        QVERIFY(!protectedPackages().contains(QString()));
        for (const QString &p : protectedPackages())
            QVERIFY2(validPackageName(p), qPrintable(p));
    }
    // The apps RoninOS preinstalls that Library lets you keep or remove: none of them is on the
    // protected list (data/removable-apps as it is, comments left out), and the file manager and
    // the terminal are not among them.
    void removable_apps_are_never_protected()
    {
        QSet<QString> listed;
        for (const QString &line : QString::fromUtf8(removableAppsList()).split(QLatin1Char('\n')))
            if (!line.trimmed().isEmpty() && !line.trimmed().startsWith(QLatin1Char('#')))
                listed.insert(line.trimmed());
        for (const char *p : {"firefox", "zed", "showtime", "loupe", "decibels", "papers", "flatseal", "gnome-disk-utility", "peazip"})
            QVERIFY2(listed.contains(QLatin1String(p)) && removableApps().contains(QLatin1String(p)), p);
        for (const char *p : {"nautilus", "gnome-terminal"})
            QVERIFY2(!listed.contains(QLatin1String(p)) && !removableApps().contains(QLatin1String(p)), p);
        QSet<QString> both = listed;
        both.intersect(protectedPackages());
        QVERIFY2(both.isEmpty(), qPrintable(QStringList(both.values()).join(' ')));
        QCOMPARE(removableApps(), listed);
        for (const QString &p : listed)
            QVERIFY2(validPackageName(p), qPrintable(p));
    }
    // The graphics drivers RoninHub may install, by fixed name only.
    void driver_names_map_to_roninos_packages()
    {
        // The other branch's meta packages (and the 580 pin) go in a run of their own: installs never
        // remove packages, and the pin must be gone before apt can pick 620 (audit 2026-12-12). apt
        // picks 580 only once its pin is in: pin first. Before anything is removed, the new branch is
        // downloaded (audit 2026-12-15); for 620 that run plans without the 580 pin.
        using Steps = QList<QStringList>;
        // the kernel module's package is put in again even when it is in (review 20 Dec): "Install it
        // again" for a driver that didn't start rebuilds its module, it does not change nothing
        // without what they recommend, which the system's apt now takes: this plan is the one tried on real
        // drivers, and one more package could mix the two branches (owner 25 Dec)
        QCOMPARE(driverSteps("nvidia", "/s/prefs"), (Steps{
            {"-y", "--no-install-recommends", "-d", "-o", "Dir::Etc::PreferencesParts=/s/prefs", "install", "--reinstall", "--", "roninos-nvidia", "nvidia-kernel-open-dkms"},
            {"-y", "--no-install-recommends", "purge", "--", "roninos-nvidia-legacy", "roninos-nvidia-legacy-pin", "nvidia-kernel-dkms"},
            {"-y", "--no-install-recommends", "install", "--no-remove", "--reinstall", "--", "roninos-nvidia", "nvidia-kernel-open-dkms"}}));
        QCOMPARE(driverSteps("nvidia-legacy", "/s/prefs"), (Steps{
            {"-y", "--no-install-recommends", "install", "--no-remove", "--", "roninos-nvidia-legacy-pin"},
            {"-y", "--no-install-recommends", "-d", "install", "--allow-downgrades", "--reinstall", "--", "roninos-nvidia-legacy", "nvidia-kernel-dkms"},
            // with the pin in, removing 620 makes apt take its 580 packages back down (CI 2026-12-15)
            {"-y", "--no-install-recommends", "purge", "--allow-downgrades", "--", "roninos-nvidia", "nvidia-kernel-open-dkms", "nvidia-powerd", "libnvidia-tileiras"},
            {"-y", "--no-install-recommends", "install", "--no-remove", "--allow-downgrades", "--reinstall", "--", "roninos-nvidia-legacy", "nvidia-kernel-dkms"}}));
        QCOMPARE(driverSteps("roninos-nvidia", "/s/prefs"), Steps());
        QCOMPARE(driverSteps("", "/s/prefs"), Steps());
    }
    // audit 2026-12-16 (sixth): the kernels DKMS 3.2.2 itself builds a newly installed module for
    // (dkms_common.postinst): the running kernel, if installed, and the newest one /boot has a
    // config for; each only with headers (build/include). A kernel the PC is not running and is not
    // the newest keeps no module after a kernel update, and that is not a failed build.
    // A kernel that isn't installed here (a container's): every kernel with headers.
    void nvidia_modules_are_checked_where_dkms_builds_them()
    {
        QTemporaryDir root, boot, conf;   // conf: /etc/dkms without autoinstall_all_kernels
        auto kernel = [&](const QString &k, bool headers, bool built, bool config = true) {
            QDir().mkpath(root.path() + "/" + k + "/updates/dkms");
            if (headers)
                QDir().mkpath(root.path() + "/" + k + "/build/include");
            else
                QDir(root.path() + "/" + k + "/build").removeRecursively();
            QFile c(boot.path() + "/config-" + k);
            if (config)
                QVERIFY(c.open(QIODevice::WriteOnly));
            else
                c.remove();
            for (const char *m : {"nvidia", "nvidia-modeset", "nvidia-drm", "nvidia-uvm"}) {
                QFile f(root.path() + "/" + k + "/updates/dkms/" + m + ".ko.xz");
                if (built)
                    QVERIFY(f.open(QIODevice::WriteOnly));
                else
                    f.remove();
            }
        };
        auto built = [&](const QString &running) { return nvidiaModulesBuilt(root.path(), running, boot.path(), conf.path()); };
        QVERIFY(!built("6.12.57+deb13-amd64"));                // no kernel at all
        // after a kernel update: running the new one, the old one keeps its headers and no module
        kernel("6.12.48+deb13-amd64", true, false);
        kernel("6.12.57+deb13-amd64", true, true);
        QVERIFY(built("6.12.57+deb13-amd64"));
        // running the old one, the new one waits: DKMS builds both, so the new one needs it too
        QVERIFY(!built("6.12.48+deb13-amd64"));
        kernel("6.12.48+deb13-amd64", true, true);
        kernel("6.12.57+deb13-amd64", true, false);
        QVERIFY(!built("6.12.48+deb13-amd64"));
        kernel("6.12.57+deb13-amd64", true, true);
        QVERIFY(built("6.12.48+deb13-amd64"));
        // newest by version, not by name: 6.16 is newer than 6.9
        kernel("6.9.1+deb13-amd64", true, true);
        kernel("6.16.3+deb13-amd64", true, false);
        QVERIFY(!built("6.9.1+deb13-amd64"));
        kernel("6.16.3+deb13-amd64", true, true);
        QVERIFY(built("6.9.1+deb13-amd64"));
        // the ABI counts too, as in DKMS: 6.1.0-28 is newer than 6.1.0-27
        kernel("6.1.0-27-amd64", true, true);
        QVERIFY(built("6.1.0-27-amd64"));
        QDir(root.path()).removeRecursively();
        QDir(boot.path()).removeRecursively();
        QDir().mkpath(root.path());
        QDir().mkpath(boot.path());
        kernel("6.1.0-27-amd64", true, true);
        kernel("6.1.0-28-amd64", true, false);
        QVERIFY(!built("6.1.0-27-amd64"));
        // a newer kernel without headers, or with no config in /boot, gets nothing from DKMS
        // (DKMS 3.2.2 picks the newest from /boot/config-*)
        kernel("6.1.0-28-amd64", false, false);
        QVERIFY(built("6.1.0-27-amd64"));
        kernel("6.1.0-29-amd64", true, false, false);
        QVERIFY(built("6.1.0-27-amd64"));
        // running a kernel without headers, no newer one: DKMS built nothing, no driver
        kernel("6.1.0-29-amd64", false, false, false);
        QVERIFY(!built("6.1.0-28-amd64"));
        // a container: its kernel isn't installed here, so DKMS builds for every kernel with headers
        QVERIFY(built("7.0.0-48-generic"));                   // only 6.1.0-27 has headers, and its module
        kernel("6.1.0-29-amd64", true, false, false);
        QVERIFY(!built("7.0.0-48-generic"));
        kernel("6.1.0-29-amd64", true, true, false);
        QVERIFY(built("7.0.0-48-generic"));
    }
    // review of audit 2026-12-16 (sixth): Debian's dkms (since 3.1.5, trixie's 3.2.2 included) ships
    // /etc/dkms/framework.conf.d/autoinstall_all_kernels.conf, autoinstall_all_kernels="yes": then
    // DKMS builds for every kernel with headers, and every one of them needs the modules. Without it
    // (an admin took it out, or set it empty after), the running kernel and the newest.
    void nvidia_modules_follow_dkms_autoinstall_all_kernels()
    {
        QTemporaryDir root, boot, conf;
        auto kernel = [&](const QString &k, bool built) {
            QDir().mkpath(root.path() + "/" + k + "/build/include");
            QDir().mkpath(root.path() + "/" + k + "/updates/dkms");
            QFile c(boot.path() + "/config-" + k);
            QVERIFY(c.open(QIODevice::WriteOnly));
            for (const char *m : {"nvidia", "nvidia-modeset", "nvidia-drm", "nvidia-uvm"}) {
                QFile f(root.path() + "/" + k + "/updates/dkms/" + m + ".ko.xz");
                if (built)
                    QVERIFY(f.open(QIODevice::WriteOnly));
                else
                    f.remove();
            }
        };
        auto write = [&](const QString &file, const QByteArray &text) {
            QDir().mkpath(QFileInfo(conf.path() + "/" + file).absolutePath());
            QFile f(conf.path() + "/" + file);
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(text);
        };
        auto built = [&] { return nvidiaModulesBuilt(root.path(), "6.12.57+deb13-amd64", boot.path(), conf.path()); };
        kernel("6.12.48+deb13-amd64", false);   // older, with headers, no module
        kernel("6.12.57+deb13-amd64", true);    // running and newest
        QVERIFY(built());                        // no configuration: running and newest only
        write("framework.conf.d/autoinstall_all_kernels.conf", "autoinstall_all_kernels=\"yes\"\n");
        QVERIFY(!built());                       // Debian's default: every kernel with headers
        kernel("6.12.48+deb13-amd64", true);
        QVERIFY(built());
        kernel("6.12.48+deb13-amd64", false);
        write("framework.conf.d/zz-local.conf", "# taken back\nautoinstall_all_kernels=\n");
        QVERIFY(built());                        // a later file sets it empty: off again
        write("framework.conf", "autoinstall_all_kernels='yes'\n");
        QVERIFY(built());                        // framework.conf is read first, the .d files after it
        QFile::remove(conf.path() + "/framework.conf.d/zz-local.conf");
        QVERIFY(!built());
        // DKMS tests it with [ -z "$autoinstall_all_kernels" ]: any non-empty value turns it on,
        // "no" too; empty or unset turns it off
        write("framework.conf.d/zz-local.conf", "autoinstall_all_kernels=no\n");
        QVERIFY(!built());
        write("framework.conf.d/zz-local.conf", "autoinstall_all_kernels=\"\"   # off\n");
        QVERIFY(built());
        write("framework.conf.d/zz-local.conf", "unset autoinstall_all_kernels\n");
        QVERIFY(built());
        write("framework.conf.d/zz-local.conf", "# autoinstall_all_kernels=\"\"\n");   // a comment changes nothing
        QVERIFY(!built());
    }
    // second audit of main 2026-12-16: with /etc/dkms/no-autoinstall, DKMS 3.2.2's postinst builds
    // nothing (dkms_common.postinst.in lines 113-116: "autoinstall for dkms modules has been
    // disabled.", exit 0), so no kernel is expected to have the modules: that is no failed build.
    void nothing_is_expected_when_dkms_autoinstall_is_disabled()
    {
        QTemporaryDir root, boot, conf;
        QDir().mkpath(root.path() + "/6.12.57+deb13-amd64/build/include");
        QFile c(boot.path() + "/config-6.12.57+deb13-amd64");
        QVERIFY(c.open(QIODevice::WriteOnly));
        c.close();
        auto built = [&] { return nvidiaModulesBuilt(root.path(), "6.12.57+deb13-amd64", boot.path(), conf.path()); };
        QVERIFY(!built());   // a kernel with headers and no module: failed
        QFile off(conf.path() + "/no-autoinstall");
        QVERIFY(off.open(QIODevice::WriteOnly));
        off.close();
        QVERIFY(built());    // DKMS was told to build nothing
    }

    // review of audit 2026-12-16 (sixth): only the NVIDIA DKMS package failing to configure (its
    // build) is a failed build; a removal that fails, or another module's build, is not.
    void a_failed_build_is_only_the_nvidia_dkms_package_failing_to_configure()
    {
        QVERIFY(nvidiaBuildFailed("dpkg: error processing package nvidia-kernel-open-dkms (--configure):\n"));
        QVERIFY(nvidiaBuildFailed("dpkg: error processing package nvidia-kernel-dkms (--configure):\n"));
        QVERIFY(nvidiaBuildFailed("dpkg: error processing package nvidia-kernel-dkms:amd64 (--configure):\n"));
        QVERIFY(!nvidiaBuildFailed("dpkg: error processing package nvidia-kernel-dkms (--remove):\n"));
        QVERIFY(!nvidiaBuildFailed("Error! Bad return status for module build on kernel: 6.12.57+deb13-amd64 (x86_64)\n"));
        QVERIFY(!nvidiaBuildFailed("dpkg: error processing package v4l2loopback-dkms (--configure):\n"));
        QVERIFY(!nvidiaBuildFailed("E: Failed to fetch http://deb.debian.org/debian/pool/x.deb\n"));
    }
    // apt's preference files without the 580 pin, for the run that plans 620 while 580 is still in.
    void preferences_without_the_580_pin()
    {
        QTemporaryDir etc, out;
        for (const char *f : {"roninos", "roninos-nvidia-legacy.pref", "backports"}) {
            QFile file(etc.path() + "/" + f);
            QVERIFY(file.open(QIODevice::WriteOnly));
            file.write("Package: x\nPin: version 1\nPin-Priority: 500\n");
        }
        QVERIFY(preferencesWithout580Pin(etc.path(), out.path() + "/p"));
        QStringList names = QDir(out.path() + "/p").entryList(QDir::Files | QDir::System, QDir::Name);
        QCOMPARE(names, QStringList({"backports", "roninos"}));
        QCOMPARE(QFile(out.path() + "/p/roninos").size(), QFile(etc.path() + "/roninos").size());
        // made again from scratch: a file gone from apt's folder is gone here too
        QFile::remove(etc.path() + "/backports");
        QVERIFY(preferencesWithout580Pin(etc.path(), out.path() + "/p"));
        QCOMPARE(QDir(out.path() + "/p").entryList(QDir::Files | QDir::System, QDir::Name), QStringList({"roninos"}));
    }
    void important_packages_come_from_dpkg_status()
    {
        QCOMPARE(importantInstalledPackages(FIXTURES "/dpkg/status"), (QSet<QString>{"coreutils", "apt"}));
    }
    void install_never_removes_packages()
    {
        // A catalogue package that conflicts with a system package must fail, not take it away.
        QCOMPARE(aptInstallArgs({"helium"}, true), (QStringList{"-y", "install", "--no-remove", "--install-recommends", "--", "helium"}));
        QCOMPARE(aptInstallArgs({"a", "b:i386"}, false), (QStringList{"-y", "install", "--no-remove", "--no-install-recommends", "--", "a", "b:i386"}));
    }
    void job_ids_are_unique_across_helper_restarts()
    {
        // The helper exits when idle; a new one must not hand out "1" again.
        QVERIFY(jobId("aaaa", 1) != jobId("bbbb", 1));
        QVERIFY(jobId("aaaa", 1) != jobId("aaaa", 2));
        QVERIFY(helperInstance().size() >= 8);
        QCOMPARE(helperInstance(), helperInstance());
    }
    void upgrade_stamp_changes_only_with_lists_or_status()
    {
        QTemporaryDir d;
        QDir().mkpath(d.path() + "/lists");
        QFile s(d.path() + "/status");
        QVERIFY(s.open(QIODevice::WriteOnly));
        s.write("x");
        s.close();
        const QString a = upgradesStamp(d.path() + "/lists", d.path() + "/status");
        QCOMPARE(upgradesStamp(d.path() + "/lists", d.path() + "/status"), a);
        QVERIFY(s.open(QIODevice::ReadWrite));
        QVERIFY(s.setFileTime(QDateTime::currentDateTime().addSecs(60), QFileDevice::FileModificationTime));
        s.close();
        QVERIFY(upgradesStamp(d.path() + "/lists", d.path() + "/status") != a);
    }
    void downloaded_deb_is_accepted()
    {
        const FileVerdict v = checkDebFile({{"Package", "steam-launcher"}, {"Architecture", "all"}}, {"amd64", "i386"}, protectedPackages(), {"bash"});
        QVERIFY(v.ok);
        QCOMPARE(v.package, QStringLiteral("steam-launcher"));
        QVERIFY(checkDebFile({{"Package", "foo"}, {"Architecture", "i386"}}, {"amd64", "i386"}, {}, {}).ok);
    }

    void wrong_architecture_is_refused()
    {
        const FileVerdict v = checkDebFile({{"Package", "foo"}, {"Architecture", "arm64"}}, {"amd64"}, {}, {});
        QVERIFY(!v.ok);
        QCOMPARE(v.error, QStringLiteral("WrongArch"));
        QCOMPARE(v.message, QStringLiteral("This package is for another kind of computer (arm64)."));
    }

    void file_that_replaces_the_system_is_refused()
    {
        for (const char *name : {"roninos-desktop", "bash", "linux-image-6.12.0-1-amd64"}) {
            const FileVerdict v = checkDebFile({{"Package", name}, {"Architecture", "amd64"}}, {"amd64"}, protectedPackages(), {"bash"});
            QVERIFY2(!v.ok, name);
            QCOMPARE(v.error, QStringLiteral("ReplacesSystem"));
            QCOMPARE(v.message, QStringLiteral("This file would replace part of RoninOS."));
        }
    }

    void bad_name_is_refused()
    {
        for (const auto &fields : QList<QHash<QString, QString>>{{}, {{"Package", "--force-all"}, {"Architecture", "all"}},
                                                                 {{"Package", "ok-name"}}}) {
            const FileVerdict v = checkDebFile(fields, {"amd64"}, {}, {});
            QVERIFY(!v.ok);
            QCOMPARE(v.error, QStringLiteral("InvalidFile"));
            QCOMPARE(v.message, QStringLiteral("This file isn't a valid package."));
        }
    }

    void foreign_file_not_readable_by_everyone_is_refused()
    {
        QCOMPARE(checkCallerFile({true, 0600, 1000, 4096}, 1000), QString());  // the caller's own
        QCOMPARE(checkCallerFile({true, 0644, 0, 4096}, 1000), QString());     // anyone may read it
        QCOMPARE(checkCallerFile({true, 0600, 0, 4096}, 1000), QStringLiteral("You can't read this file."));
        QCOMPARE(checkCallerFile({true, 0640, 1001, 4096}, 1000), QStringLiteral("You can't read this file."));
        QCOMPARE(checkCallerFile({false, 0644, 1000, 0}, 1000), QStringLiteral("This isn't a file RoninHub can install."));
        QCOMPARE(checkCallerFile({true, 0644, 1000, qint64(3) << 30}, 1000), QStringLiteral("This file is too big to be a package."));
        QCOMPARE(checkCallerFile({true, 0600, 0, 4096}, 0), QString());  // root may read anything
    }

    void parses_download_and_install_status()
    {
        auto d = parseAptStatus("dlstatus:1:40.0:Retrieving file 1 of 3", AptMode::Install);
        QVERIFY(d);
        QCOMPARE(d->percent, 20);
        QCOMPARE(d->phase, QStringLiteral("Downloading"));
        auto i = parseAptStatus("pmstatus:helium:60.0:Installing helium (amd64)", AptMode::Install);
        QVERIFY(i);
        QCOMPARE(i->percent, 80);
        QCOMPARE(i->phase, QStringLiteral("Installing"));
        auto r = parseAptStatus("pmstatus:helium:50.0:Removing helium (amd64)", AptMode::Remove);
        QCOMPARE(r->percent, 50);
        QCOMPARE(r->phase, QStringLiteral("Removing"));
        auto only = parseAptStatus("dlstatus:2:40.0:Retrieving file 2 of 3", AptMode::DownloadOnly);
        QCOMPARE(only->percent, 40);
        QVERIFY(!parseAptStatus("garbage", AptMode::Install));
        QVERIFY(!parseAptStatus("pmstatus:x:notanumber:y", AptMode::Install));
    }
};

QTEST_GUILESS_MAIN(TstHelperRules)
#include "tst_helperrules.moc"
