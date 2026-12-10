#include <QtTest>

#include "gpu.h"

// Graphics cards from `lspci -nnk`, which Nvidia driver suits each, and the Secure Boot state.
class TstGpu : public QObject
{
    Q_OBJECT
    static QString sample()
    {
        return QStringLiteral(
            "00:02.0 VGA compatible controller [0300]: Intel Corporation Alder Lake-S GT1 [UHD Graphics 730] [8086:4692] (rev 0c)\n"
            "\tSubsystem: ASUSTeK Computer Inc. Device [1043:8882]\n"
            "\tKernel driver in use: i915\n"
            "\tKernel modules: i915, xe\n"
            "00:1f.3 Audio device [0403]: Intel Corporation Alder Lake-S HD Audio Controller [8086:7ad0] (rev 11)\n"
            "\tKernel driver in use: snd_hda_intel\n"
            "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA102 [GeForce RTX 3080] [10de:2206] (rev a1)\n"
            "\tSubsystem: eVga.com. Corp. Device [3842:3897]\n"
            "\tKernel driver in use: nouveau\n"
            "\tKernel modules: nouveau\n"
            "01:00.1 Audio device [0403]: NVIDIA Corporation GA102 High Definition Audio Controller [10de:1aef] (rev a1)\n"
            "\tKernel driver in use: snd_hda_intel\n"
            "03:00.0 VGA compatible controller [0300]: Advanced Micro Devices, Inc. [AMD/ATI] Navi 21 [Radeon RX 6800/6800 XT / 6900 XT] [1002:73bf] (rev c1)\n"
            "\tKernel driver in use: amdgpu\n"
            "04:00.0 3D controller [0302]: NVIDIA Corporation GP107M [GeForce MX350] [10de:1c94] (rev a1)\n"
            "05:00.0 VGA compatible controller [0300]: Red Hat, Inc. Virtio 1.0 GPU [1af4:1050] (rev 01)\n"
            "\tKernel driver in use: virtio-pci\n");
    }

private slots:
    void finds_display_controllers_only()
    {
        const QList<Gpu> gpus = parseLspci(sample());
        QCOMPARE(gpus.size(), 5);
        QCOMPARE(gpus[0].vendor, QStringLiteral("intel"));
        QCOMPARE(gpus[0].name, QStringLiteral("Intel UHD Graphics 730"));
        QCOMPARE(gpus[0].driver, QStringLiteral("i915"));
        QCOMPARE(gpus[1].vendor, QStringLiteral("nvidia"));
        QCOMPARE(gpus[1].name, QStringLiteral("GeForce RTX 3080"));
        QCOMPARE(gpus[1].chip, QStringLiteral("GA102"));
        QCOMPARE(gpus[1].driver, QStringLiteral("nouveau"));
        QCOMPARE(gpus[2].vendor, QStringLiteral("amd"));
        QCOMPARE(gpus[2].name, QStringLiteral("AMD Radeon RX 6800/6800 XT / 6900 XT"));
        QCOMPARE(gpus[2].driver, QStringLiteral("amdgpu"));
        QCOMPARE(gpus[3].name, QStringLiteral("GeForce MX350"));
        QCOMPARE(gpus[3].driver, QString());  // no driver bound
        QCOMPARE(gpus[4].vendor, QStringLiteral("other"));
        QCOMPARE(gpus[4].name, QStringLiteral("Red Hat, Inc. Virtio 1.0 GPU"));
    }

    // Turing and newer: the open modules ("nvidia"); Maxwell, Pascal, Volta: the older branch
    // ("nvidia-legacy"); Kepler and older: none, nouveau stays.
    void nvidia_driver_follows_the_chip_generation_data()
    {
        QTest::addColumn<QString>("chip");
        QTest::addColumn<uint>("device");
        QTest::addColumn<QString>("flavour");
        QTest::newRow("Turing TU116") << "TU116" << 0x2182u << "nvidia";
        QTest::newRow("Ampere GA102") << "GA102" << 0x2206u << "nvidia";
        QTest::newRow("Ada AD102") << "AD102" << 0x2684u << "nvidia";
        QTest::newRow("Blackwell GB202") << "GB202" << 0x2b85u << "nvidia";
        QTest::newRow("Hopper GH100") << "GH100" << 0x2330u << "nvidia";
        QTest::newRow("laptop GA107M") << "GA107M" << 0x25a2u << "nvidia";
        QTest::newRow("Volta GV100") << "GV100" << 0x1d81u << "nvidia-legacy";
        QTest::newRow("Pascal GP106") << "GP106" << 0x1c03u << "nvidia-legacy";
        QTest::newRow("Maxwell GM107") << "GM107" << 0x1380u << "nvidia-legacy";
        QTest::newRow("Kepler GK104") << "GK104" << 0x1180u << "";
        QTest::newRow("Fermi GF108") << "GF108" << 0x0de1u << "";
        QTest::newRow("no name, new id") << "" << 0x2c02u << "nvidia";
        QTest::newRow("no name, old id") << "" << 0x1180u << "";
    }
    void nvidia_driver_follows_the_chip_generation()
    {
        QFETCH(QString, chip);
        QFETCH(uint, device);
        QFETCH(QString, flavour);
        QCOMPARE(nvidiaFlavour(chip, device), flavour);
    }

    void parsed_cards_carry_their_flavour()
    {
        const QList<Gpu> gpus = parseLspci(sample());
        QCOMPARE(gpus[0].flavour, QString());
        QCOMPARE(gpus[1].flavour, QStringLiteral("nvidia"));
        QCOMPARE(gpus[3].flavour, QStringLiteral("nvidia-legacy"));
    }

    // The SecureBoot EFI variable: four attribute bytes, then 1 (on) or 0 (off). Missing: off (BIOS boot).
    void secure_boot_from_the_efi_variable()
    {
        QVERIFY(secureBootOn(QByteArray("\x06\x00\x00\x00\x01", 5)));
        QVERIFY(!secureBootOn(QByteArray("\x06\x00\x00\x00\x00", 5)));
        QVERIFY(!secureBootOn({}));
    }
};

QTEST_GUILESS_MAIN(TstGpu)
#include "tst_gpu.moc"
