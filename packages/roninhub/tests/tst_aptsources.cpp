#include <QtTest>

#include "aptsources.h"

class TstAptSources : public QObject
{
    Q_OBJECT
    static QString aptOutput(const char *name)
    {
        QFile f(QStringLiteral(FIXTURES "/apt-update/") + QLatin1String(name) + QStringLiteral(".txt"));
        return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
    }
private slots:
    // second audit of main 2026-12-16: NetworkManager without its connectivity check calls a captive
    // portal or a provider outage "online". apt itself says when a refresh failed for want of a
    // network: every index it couldn't fetch failed on name resolution, a connection, or a reply
    // that wasn't apt's (a captive portal). Outputs from trixie's apt (tests/fixtures/apt-update).
    // 21 Dec: a package batch published since the list was read; apt's download was a 404, and RoninHub
    // said to check the internet connection. The lines as apt prints them (the install log of PR 76's ISO,
    // and python's http server in the tests).
    void a_download_its_server_no_longer_has_is_told_from_a_network_failure()
    {
        QVERIFY(downloadGoneFromServer(QStringLiteral(
            "Fetched 424 MB in 19s (22.3 MB/s)\n"
            "E: Failed to fetch https://github.com/holypandadev/RoninOS/releases/download/batch-20261221-002654/roninos-nvidia_620.70.10+5_all.deb  404  Not Found [IP: 140.82.114.3 443]\n"
            "E: Some files failed to download\n")));
        QVERIFY(downloadGoneFromServer(QStringLiteral(
            "E: Failed to fetch http://127.0.0.1:8772/latest/./roninos-nvidia_1_all.deb  404  File not found [IP: 127.0.0.1 8772]\n")));
        QVERIFY(!downloadGoneFromServer(QStringLiteral(
            "E: Failed to fetch http://deb.debian.org/debian/pool/main/b/bash/bash_5.3_amd64.deb  Could not resolve 'deb.debian.org'\n")));
        QVERIFY(!downloadGoneFromServer(QStringLiteral(
            "E: Failed to fetch http://x/y_4040_all.deb  Connection failed\n")));
        QVERIFY(!downloadGoneFromServer({}));
        QVERIFY(!kPackagesChanged.contains(QStringLiteral("internet")));
    }

    void a_refresh_failed_for_want_of_a_network_only_when_apt_says_so()
    {
        QVERIFY(!aptOutput("nonet").isEmpty());
        QVERIFY(refreshFailedForNetwork(aptOutput("nonet")));      // no DNS: no network at all
        QVERIFY(refreshFailedForNetwork(aptOutput("refused")));    // the server can't be reached
        QVERIFY(refreshFailedForNetwork(aptOutput("portal")));     // a hotel's sign-in page answered
        QVERIFY(!refreshFailedForNetwork(aptOutput("badkey")));    // a signature: a real failure
        QVERIFY(!refreshFailedForNetwork({}));
        QVERIFY(refreshFailedForNetwork(
            "W: Failed to fetch http://deb.debian.org/debian/dists/trixie/InRelease  Could not connect to deb.debian.org:80 (151.101.2.132), connection timed out\n"));
        QVERIFY(refreshFailedForNetwork(
            "W: Failed to fetch https://deb.debian.org/debian/dists/trixie/InRelease  Network is unreachable\n"));
        // one index failing for another reason: a real failure, never hidden as offline
        QVERIFY(!refreshFailedForNetwork(aptOutput("nonet")
                                         + "E: Failed to fetch http://deb.debian.org/debian/dists/trixie/main/binary-amd64/Packages.xz  Hash Sum mismatch\n"));
        QVERIFY(!refreshFailedForNetwork(aptOutput("portal").replace("Clearsigned file isn't valid, got 'NOSPLIT' (does the network require authentication?)",
                                                                     "Clearsigned file isn't valid, got 'NOSPLIT'")));
        // review of the offline change (2026-12-16), with what apt really prints:
        // - a portal that also takes HTTPS: Debian's http source gets the sign-in page and says so;
        //   apt prints no "Failed to fetch" for RoninOS's https source (only an "Err:" detail)
        QVERIFY(refreshFailedForNetwork(aptOutput("portal-https")));
        // - only an https source, its certificate refused: a portal can't be told from someone in
        //   the middle (or a clock before NTP), so it is a real failure
        QVERIFY(!refreshFailedForNetwork(aptOutput("tls-only")));
        // - RoninOS's key refused while another source is down: apt prints the signature's errors
        //   and no "Failed to fetch" for the source that's down, so it is never hidden as offline
        QVERIFY(!refreshFailedForNetwork(aptOutput("badkey-nonet")));
        // audit of main 16d13ae: should apt also print a "Failed to fetch" for the source that's down
        // beside a refused signature, the signature still decides: a real failure, never offline
        QVERIFY(!refreshFailedForNetwork(aptOutput("badkey")
                                         + "W: Failed to fetch http://apt.example.com/dists/stable/InRelease  Could not connect to apt.example.com:80 (203.0.113.7), connection timed out\n"));
        QVERIFY(!refreshFailedForNetwork(aptOutput("nonet")
                                         + "W: OpenPGP signature verification failed: https://github.com/holypandadev/RoninOS/releases/latest/download ./ InRelease: Sub-process /usr/bin/sqv returned an error code (1)\n"));
        QVERIFY(!refreshFailedForNetwork(aptOutput("nonet")
                                         + "W: GPG error: https://github.com/holypandadev/RoninOS/releases/latest/download ./ InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 0E98404D386FA1D9\n"));
        // review of lab/roninhub-audit8: behind a portal, a source with only Release and Release.gpg gets
        // the portal's page checked as a signature: the same host's fetch failed for the portal, so
        // still offline
        QVERIFY(refreshFailedForNetwork(aptOutput("portal")
                                        + "W: OpenPGP signature verification failed: http://127.0.0.1:8080/debian trixie Release: Sub-process /usr/bin/sqv returned an error code (1)\n"));
        // review of #52: only that same source, never another one on the same host (github.com has many)
        QVERIFY(!refreshFailedForNetwork(
            "W: OpenPGP signature verification failed: https://github.com/holypandadev/RoninOS/releases/latest/download ./ InRelease: Sub-process /usr/bin/sqv returned an error code (1)\n"
            "W: Failed to fetch https://github.com/someone/else/releases/latest/download/./InRelease  Could not connect to github.com:443 (140.82.114.3), connection timed out\n"));
        QVERIFY(!refreshFailedForNetwork(
            "W: OpenPGP signature verification failed: https://github.com/a/apt ./ InRelease: Sub-process /usr/bin/sqv returned an error code (1)\n"
            "W: Failed to fetch https://github.com/a/apt-extra/./InRelease  Connection timed out\n"));
    }

    // review of #52: a removed source's lists go with it. The names are apt's own (apt 3.0).
    void a_source_url_gives_the_name_apt_keeps_its_lists_under()
    {
        QCOMPARE(aptListPrefix("http://deb.debian.org/debian"), QStringLiteral("deb.debian.org_debian_"));
        QCOMPARE(aptListPrefix("http://deb.debian.org/debian/"), QStringLiteral("deb.debian.org_debian_"));
        QCOMPARE(aptListPrefix("http://127.0.0.1:8123"), QStringLiteral("127.0.0.1:8123_"));
        QCOMPARE(aptListPrefix("https://me:secret@x.example/a_b~c"), QStringLiteral("x.example_a%5fb%7ec_"));
        QCOMPARE(aptListPrefix("file:/srv/repo"), QStringLiteral("_srv_repo_"));
        QCOMPARE(aptListPrefix("file:///srv/repo"), QStringLiteral("_srv_repo_"));
        QCOMPARE(aptListPrefix(""), QString());
    }

    void sources_list_parsing()
    {
        auto s = parseSourceFile("/etc/apt/sources.list.d/steam-stable.list",
                                 "# comment\ndeb [arch=amd64,i386 signed-by=/usr/share/keyrings/steam.gpg] https://repo.steampowered.com/steam/ stable steam\n"
                                 "deb-src [arch=amd64 signed-by=/usr/share/keyrings/steam.gpg] https://repo.steampowered.com/steam/ stable steam\n");
        QCOMPARE(s.size(), 2);  // every entry: a failure or a keyring can be on any of them
        QCOMPARE(s[0].url, QStringLiteral("https://repo.steampowered.com/steam/"));
        QCOMPARE(s[0].keyring, QStringLiteral("/usr/share/keyrings/steam.gpg"));
        QCOMPARE(s[0].file, QStringLiteral("/etc/apt/sources.list.d/steam-stable.list"));
        s = parseSourceFile("/etc/apt/sources.list.d/vscode.sources",
                            "Types: deb\nURIs: https://packages.microsoft.com/repos/code\nSuites: stable\nComponents: main\n"
                            "Architectures: amd64\nSigned-By: /usr/share/keyrings/microsoft.gpg\n");
        QCOMPARE(s.size(), 1);
        QCOMPARE(s[0].url, QStringLiteral("https://packages.microsoft.com/repos/code"));
        QCOMPARE(s[0].keyring, QStringLiteral("/usr/share/keyrings/microsoft.gpg"));
        // shipped disabled: updates nothing, so it isn't a source
        QVERIFY(parseSourceFile("/x/thirdparty.list", "# deb http://127.0.0.1:9/thirdparty ./\n").isEmpty());
        QVERIFY(parseSourceFile("/x/off.sources", "Types: deb\nURIs: http://x/y\nEnabled: no\n").isEmpty());
        QVERIFY(parseSourceFile("/x/empty.list", "just words\n").isEmpty());
    }

    void every_entry_of_a_list_file_counts()
    {
        const auto s = parseSourceFile("/etc/apt/sources.list.d/multi.list",
                                       "deb [signed-by=/usr/share/keyrings/a.gpg] https://a.example/apt stable main\n"
                                       "deb [signed-by=/usr/share/keyrings/b.gpg] https://b.example/apt stable main\n");
        QCOMPARE(s.size(), 2);
        QCOMPARE(s[1].url, QStringLiteral("https://b.example/apt"));
        QCOMPARE(s[1].keyring, QStringLiteral("/usr/share/keyrings/b.gpg"));
        // the second one failing is still that file failing
        const auto f = failedSources("Err:3 https://b.example/apt stable InRelease\n  Could not resolve 'b.example'\n", s);
        QCOMPARE(f.size(), 1);
        QCOMPARE(f[0].file, QStringLiteral("/etc/apt/sources.list.d/multi.list"));
    }

    // A RoninOS mirror that also appears in an outside file: its failure is RoninOS's too, so the
    // check can't pass it off as an outside source being skipped.
    void a_failed_url_belongs_to_every_source_using_it()
    {
        const QList<AptSource> s{{"/etc/apt/sources.list.d/backports.list", "https://mirror.example/roninos", {}},
                                 {"/etc/apt/sources.list.d/roninos.list", "https://mirror.example/roninos/", {}}};
        const auto f = failedSources("Err:1 https://mirror.example/roninos stable InRelease\n  Could not connect to mirror.example\n", s);
        QCOMPARE(f.size(), 2);
        QCOMPARE(f[0].file, QStringLiteral("/etc/apt/sources.list.d/backports.list"));
        QCOMPARE(f[1].file, QStringLiteral("/etc/apt/sources.list.d/roninos.list"));
    }

    void only_external_sources_are_listed()
    {
        QVERIFY(isExternalSourceFile("steam-stable.list"));
        QVERIFY(isExternalSourceFile("vscode.sources"));
        QVERIFY(!isExternalSourceFile("roninos.list"));
        QVERIFY(!isExternalSourceFile("roninos-test.list"));
        QVERIFY(!isExternalSourceFile("debian.sources"));
        QVERIFY(!isExternalSourceFile("steam.list.save"));
        QVERIFY(!isExternalSourceFile("x.list.dpkg-old"));
    }

    void new_sources_are_found()
    {
        QCOMPARE(newFiles({"a.list", "b.list"}, {"a.list", "b.list", "steam-stable.list", "steam-beta.list"}),
                 (QStringList{"steam-stable.list", "steam-beta.list"}));
        QVERIFY(newFiles({"a.list"}, {"a.list"}).isEmpty());
    }

    void failed_sources_from_apt_update_output()
    {
        const QList<AptSource> sources{{"/s/roninos.list", "http://127.0.0.1:8766/latest/", {}},
                                       {"/s/dead.list", "http://127.0.0.1:9/dead", {}},
                                       {"/s/badsig.list", "http://127.0.0.1:8769/bad/", "/k/wrong.pgp"}};
        const QString out = QStringLiteral(
            "Hit:1 http://127.0.0.1:8766/latest ./ InRelease\n"
            "Ign:2 http://127.0.0.1:9/dead ./ InRelease\n"
            "Err:2 http://127.0.0.1:9/dead ./ InRelease\n"
            "  Could not connect to 127.0.0.1:9 (127.0.0.1). - connect (111: Connection refused)\n"
            "Get:3 http://127.0.0.1:8769/bad ./ InRelease [1234 B]\n"
            "Err:3 http://127.0.0.1:8769/bad ./ InRelease\n"
            "  The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 0123456789ABCDEF\n"
            "W: GPG error: http://127.0.0.1:8769/bad ./ InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 0123456789ABCDEF\n"
            "E: The repository 'http://127.0.0.1:8769/bad ./ InRelease' is not signed.\n"
            "W: Failed to fetch http://127.0.0.1:9/dead/./InRelease  Could not connect to 127.0.0.1:9 (127.0.0.1). - connect (111: Connection refused)\n"
            "W: Some index files failed to download. They have been ignored, or old ones used instead.\n");
        const QList<SkippedSource> f = failedSources(out, sources);
        QCOMPARE(f.size(), 2);
        QCOMPARE(f[0].file, QStringLiteral("/s/dead.list"));
        QCOMPARE(f[0].reason, QStringLiteral("couldn't be reached"));
        QCOMPARE(f[1].file, QStringLiteral("/s/badsig.list"));
        QCOMPARE(f[1].reason, QStringLiteral("its signature isn't valid"));
        QVERIFY(failedSources("Hit:1 http://127.0.0.1:8766/latest ./ InRelease\nReading package lists...\n", sources).isEmpty());
        QCOMPARE(sourceStem("/etc/apt/sources.list.d/google-chrome.sources"), QStringLiteral("google-chrome"));
        QCOMPARE(skippedSentence("thirdparty-app", f[0]),
                 QStringLiteral("Skipped updates from thirdparty-app (127.0.0.1): its source couldn't be reached."));
    }
};

QTEST_GUILESS_MAIN(TstAptSources)
#include "tst_aptsources.moc"
