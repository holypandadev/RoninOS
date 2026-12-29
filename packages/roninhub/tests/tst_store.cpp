#include <QtTest>

#include "firmware.h"
#include "storetext.h"

// Words for the store's codes, and fwupd's answers (get-updates.json is its own, from its test device).
class TstStore : public QObject
{
    Q_OBJECT
    QTemporaryDir dir;
    static QByteArray fixture()
    {
        QFile f(QStringLiteral(FIXTURES "/fwupd/get-updates.json"));
        return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
    }
    // A fwupdmgr that notes how it was called and says what the test wants.
    QString fakeFwupd(const QByteArray &script)
    {
        const QString path = dir.path() + "/fwupdmgr";
        QFile::remove(path);
        QFile f(path);
        if (!f.open(QIODevice::WriteOnly))
            return {};
        f.write("#!/bin/sh\necho \"$*\" >> \"" + dir.path().toUtf8() + "/calls\"\n" + script);
        f.close();
        f.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        return path;
    }
    QStringList calls()
    {
        QFile f(dir.path() + "/calls");
        return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()).split('\n', Qt::SkipEmptyParts) : QStringList{};
    }
private slots:
    void init() { QFile::remove(dir.path() + "/calls"); }
    void licences_read_as_words_data()
    {
        QTest::addColumn<QString>("spdx");
        QTest::addColumn<QString>("words");
        QTest::newRow("proprietary") << "LicenseRef-proprietary" << "Proprietary";
        QTest::newRow("proprietary with its page") << "LicenseRef-proprietary=https://www.spotify.com/legal/" << "Proprietary";
        QTest::newRow("or later") << "GPL-3.0-or-later" << "GPL 3.0 or later";
        QTest::newRow("plus") << "GPL-2.0+" << "GPL 2.0 or later";
        QTest::newRow("only") << "LGPL-2.1-only" << "LGPL 2.1";
        QTest::newRow("no version") << "MIT" << "MIT";
        QTest::newRow("clause") << "BSD-3-Clause" << "BSD 3-Clause";
        QTest::newRow("both") << "GPL-2.0-or-later AND MIT" << "GPL 2.0 or later and MIT";
        QTest::newRow("either") << "(MIT OR Apache-2.0)" << "MIT or Apache 2.0";
        QTest::newRow("exception") << "GPL-3.0-only WITH GCC-exception-3.1" << "GPL 3.0";
        QTest::newRow("many") << "GPL-2.0-only AND MIT AND Apache-2.0 AND OFL-1.1" << "Several licences";
        QTest::newRow("its own") << "LicenseRef-scancode-something=https://example.org" << "Its own licence";
        QTest::newRow("none") << "" << "";
    }
    void licences_read_as_words()
    {
        QFETCH(QString, spdx);
        QFETCH(QString, words);
        QCOMPARE(readableLicence(spdx), words);
    }
    void only_what_an_update_adds_is_new()
    {
        const QStringList had{"Use the internet", "Read and change your Downloads folder"};
        QCOMPARE(newPermissions(had, had), QStringList{});
        QCOMPARE(newPermissions(had, {"Use the internet"}), QStringList{});   // one less
        QCOMPARE(newPermissions(had, had + QStringList{"Run programs outside its sandbox"}), QStringList{"Run programs outside its sandbox"});
        QCOMPARE(newPermissions(had, {"Read your Downloads folder"}), QStringList{});   // less than before
        QCOMPARE(newPermissions({"Read your Downloads folder"}, {"Read and change your Downloads folder"}), QStringList{"Read and change your Downloads folder"});
        QCOMPARE(newPermissions({"Read and change all your files"}, {"Read and change your Music folder", "Read the folder ~/Games"}), QStringList{});
        QCOMPARE(newPermissions({"Read all your files"}, {"Read and change your Music folder"}), QStringList{"Read and change your Music folder"});
        QCOMPARE(newPermissions({"Read and change all your files"}, {"Read all files on this computer"}), QStringList{"Read all files on this computer"});
        QCOMPARE(newPermissions({"Use all devices, such as cameras and game controllers"}, {"Use the graphics card"}), QStringList{});
        QCOMPARE(newPermissions({"Use all devices, such as cameras and game controllers"}, {"Use USB devices"}), QStringList{});
    }

    void firmware_is_the_newest_that_can_go_in()
    {
        bool ok = false;
        const auto list = parseFirmwareUpdates(fixture(), &ok);
        QVERIFY(ok);
        QCOMPARE(list.size(), 1);
        QVERIFY(list[0].name.startsWith("Integrated Webcam"));
        QCOMPARE(list[0].from, QStringLiteral("1.2.2"));
        QCOMPARE(list[0].to, QStringLiteral("1.2.4"));   // 1.2.3 is offered too
        QVERIFY(list[0].news.contains("flux capacitor"));
        QVERIFY(!list[0].restart);
        // a BIOS: goes in at a restart, and can upset an encrypted disk
        QByteArray bios = fixture().replace("\"can-verify\",", "\"needs-reboot\", \"affects-fde\",");
        QVERIFY(parseFirmwareUpdates(bios, &ok)[0].restart);
        QVERIFY(parseFirmwareUpdates(bios, &ok)[0].encryption);
        QVERIFY(parseFirmwareUpdates(fixture().replace("\"can-verify\",", "\"locked\","), &ok).isEmpty());
        QVERIFY(parseFirmwareUpdates(fixture().replace("\"is-upgrade\"", "\"is-downgrade\""), &ok).isEmpty());
        QVERIFY(parseFirmwareUpdates("{\"Devices\": []}", &ok).isEmpty());
        QVERIFY(ok);
        parseFirmwareUpdates("{\"Error\": {\"Message\": \"Failed to connect to daemon\"}}", &ok);
        QVERIFY(!ok);   // not read is not "nothing to update"
        parseFirmwareUpdates("", &ok);
        QVERIFY(!ok);
    }
    void firmware_failures_say_what_to_do()
    {
        const auto why = [](const char *said) { return firmwareFailure(QByteArray("{\"Error\":{\"Message\":\"") + said + "\"}}", "the dock"); };
        QVERIFY(why("Cannot install update without external power unless forced").contains("Connect your PC to power"));
        QVERIFY(why("Cannot install update when system battery is not at least 10%").contains("battery is too low"));
        QVERIFY(why("Failed to obtain auth").contains("administrator's password"));
        QVERIFY(why("failed to download file: Could not resolve host").contains("internet connection"));
        QCOMPARE(why("fu_plugin_write 0x3"), QStringLiteral("Couldn't update the dock. Try again later."));
    }
    void firmware_goes_in_through_fwupd()
    {
        const QByteArray list = QStringLiteral(FIXTURES "/fwupd/get-updates.json").toUtf8();
        FwupdFirmware fw(fakeFwupd("case \"$1\" in get-updates) cat '" + list + "' ;; get-devices) echo '{\"Devices\":[{\"DeviceId\":\"08d460be0f1f9f128413f816022a6439e0078018\",\"UpdateState\":4}]}' ;; esac\n"));
        bool ok = false;
        const auto offered = fw.updates(false, &ok);
        QVERIFY(ok);
        QCOMPARE(offered.size(), 1);
        QCOMPARE(calls(), QStringList{"get-updates --json"});   // the list isn't fetched again unasked
        std::unique_ptr<Job> job(fw.install(offered[0]));
        QVERIFY(!job->canCancel());   // stopping it halfway could break the part
        QTRY_VERIFY(job->isFinished());
        QVERIFY(job->ok());
        QVERIFY(fw.restartNeeded());   // it said so only once it was in
        QCOMPARE(calls().at(1), QStringLiteral("update 08d460be0f1f9f128413f816022a6439e0078018 --assume-yes --json --no-reboot-check"));
        fw.updates(true, &ok);
        QCOMPARE(calls().mid(3), (QStringList{"refresh --json", "get-updates --json"}));
    }
    void a_failed_firmware_says_why_and_asks_for_no_restart()
    {
        FwupdFirmware fw(fakeFwupd("echo '{\"Error\":{\"Message\":\"Failed to obtain auth\"}}'; exit 1\n"));
        FirmwareUpdate bios;
        bios.device = "abc";
        bios.name = "System Firmware";
        bios.restart = true;
        std::unique_ptr<Job> job(fw.install(bios));
        QTRY_VERIFY(job->isFinished());
        QVERIFY(!job->ok());
        QVERIFY(job->message().contains("password"));
        QVERIFY(!fw.restartNeeded());
    }
    // fwupdmgr also ends well when fwupd holds the device back: it is left out without a word, exit code 0 and
    // nothing said (fwupdmgr 2.0.20, laptop taken off the charger between the check and the click).
    void firmware_fwupd_held_back_is_not_called_updated_data()
    {
        QTest::addColumn<QByteArray>("problem");
        QTest::addColumn<bool>("restart");
        QTest::addColumn<QString>("why");
        QTest::newRow("a BIOS, on battery") << QByteArray("require-ac-power") << true << "Connect your PC to power to update System Firmware.";
        QTest::newRow("a mouse, its battery low") << QByteArray("power-too-low") << false << "The battery is too low to update System Firmware. Charge it first.";
        QTest::newRow("the lid closed") << QByteArray("lid-is-closed") << true << "Couldn't update System Firmware. Try again later.";
    }
    void firmware_fwupd_held_back_is_not_called_updated()
    {
        QFETCH(QByteArray, problem);
        QFETCH(bool, restart);
        QFETCH(QString, why);
        FwupdFirmware fw(fakeFwupd("case \"$1\" in get-devices) echo '{\"Devices\":[{\"DeviceId\":\"abc\",\"Version\":\"1.0\",\"Flags\":[\"internal\",\"updatable-hidden\","
                                   "\"needs-reboot\"],\"Problems\":[\"" + problem + "\"]}]}' ;; esac\n"));
        FirmwareUpdate bios;
        bios.device = "abc";
        bios.name = "System Firmware";
        bios.from = "1.0";
        bios.to = "1.1";
        bios.restart = restart;
        std::unique_ptr<Job> job(fw.install(bios));
        QTRY_VERIFY(job->isFinished());
        QVERIFY(!job->ok());
        QCOMPARE(job->message(), why);
        QVERIFY(!fw.restartNeeded());
    }
    void a_firmware_that_went_in_counts_as_such_whatever_its_device_says_next()
    {
        const auto installs = [this](const QByteArray &device) {
            FwupdFirmware fw(fakeFwupd("case \"$1\" in get-devices) echo '{\"Devices\":[" + device + "]}' ;; esac\n"));
            FirmwareUpdate u;
            u.device = "abc";
            u.from = "1.0";
            u.to = "1.1";
            std::unique_ptr<Job> job(fw.install(u));
            return QTest::qWaitFor([&] { return job->isFinished(); }) && job->ok();
        };
        QVERIFY(installs("{\"DeviceId\":\"abc\",\"Version\":\"1.1\",\"Problems\":[\"power-too-low\"]}"));
        QVERIFY(installs("{\"DeviceId\":\"abc\",\"Version\":\"1.0\",\"Problems\":[\"update-pending\"]}"));   // a disk's, until the restart
        QVERIFY(installs("{\"DeviceId\":\"abc\",\"Version\":\"1.0\",\"Problems\":[\"require-ac-power\"],\"UpdateState\":4}"));
        QVERIFY(installs(""));   // a dock that is starting again
    }
    void a_pc_without_fwupd_offers_nothing()
    {
        bool ok = false;
        QVERIFY(FwupdFirmware("/nowhere/fwupdmgr").updates(true, &ok).isEmpty());
        QVERIFY(ok);
    }
};

QTEST_GUILESS_MAIN(TstStore)
#include "tst_store.moc"
