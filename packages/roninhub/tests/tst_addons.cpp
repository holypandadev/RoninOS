#include <QtTest>

#include "addons.h"
#include "flatpakbackend.h"

// Which version of an add-on an app takes. The metadata is Steam's and its runtime's, shortened.
class TstAddons : public QObject
{
    Q_OBJECT
    const QByteArray steam = "[Application]\nname=com.valvesoftware.Steam\nruntime=org.freedesktop.Platform/x86_64/26.08\n"
                             "[Context]\nfeatures=bluetooth;devel;multiarch;\n"
                             "[Extension com.valvesoftware.Steam.CompatibilityTool]\nno-autodownload=true\nsubdirectories=true\nversion=stable\nversions=stable;beta;test\n"
                             "[Extension org.freedesktop.Platform.GL32]\nno-autodownload=true\nsubdirectories=true\ndownload-if=active-gl-driver\nversions=26.08;1.4\n";
    const QByteArray runtime = "[Runtime]\nname=org.freedesktop.Platform\n"
                               "[Extension org.freedesktop.Platform.VulkanLayer]\nversion=26.08\nsubdirectories=true\nno-autodownload=true\n"
                               "[Extension org.freedesktop.Platform.VAAPI.Intel]\nno-autodownload=true\ndownload-if=have-intel-gpu\n";
    const QByteArray lutris = "[Context]\nfeatures=devel;multiarch;\n[Extension org.freedesktop.Platform.VulkanLayer.MangoHud]\nversion=26.08\n";
    static RuntimeRef ref(const char *id, const char *branch, bool installed = false, const char *arch = "x86_64")
    {
        return {QString::fromLatin1(id), QString::fromLatin1(arch), QString::fromLatin1(branch), QStringLiteral("flathub"), installed};
    }
    QList<RuntimeRef> offered() const
    {
        return {ref("org.freedesktop.Platform.VulkanLayer.MangoHud", "21.08"), ref("org.freedesktop.Platform.VulkanLayer.MangoHud", "26.08", false, "aarch64"),
                ref("org.freedesktop.Platform.VulkanLayer.MangoHud", "26.08"), ref("org.freedesktop.Platform.VulkanLayer.old", "21.08"),
                ref("org.freedesktop.Platform.VAAPI.Intel", "26.08"), ref("org.freedesktop.Platform.GL32.default", "26.08"),
                ref("com.valvesoftware.Steam.CompatibilityTool.Proton-GE", "test"), ref("com.valvesoftware.Steam.CompatibilityTool.Proton-GE", "stable"),
                ref("com.valvesoftware.Steam.CompatibilityToolbox", "stable")};
    }
    static QStringList refs(const QList<FlatpakAddon> &addons)
    {
        QStringList out;
        for (const FlatpakAddon &a : addons)
            out << a.ref + (a.installed ? QStringLiteral(" installed") : QString()) + (a.automatic ? QStringLiteral(" automatic") : QString());
        return out;
    }

private slots:
    void the_version_that_works_and_no_other()
    {
        const auto points = addonPoints(steam, "stable", false) + addonPoints(runtime, "26.08", true);
        QCOMPARE(refs(matchAddons(points, offered(), "x86_64", true)),
                 QStringList({"runtime/com.valvesoftware.Steam.CompatibilityTool.Proton-GE/x86_64/stable",
                              "runtime/org.freedesktop.Platform.VulkanLayer.MangoHud/x86_64/26.08"}));
        // an app that isn't for games gets only its own
        QCOMPARE(refs(matchAddons(points, offered(), "x86_64", false)),
                 QStringList({"runtime/com.valvesoftware.Steam.CompatibilityTool.Proton-GE/x86_64/stable"}));
        QVERIFY(runsOtherPrograms(steam) && !runsOtherPrograms(runtime));
    }
    void installed_ones()
    {
        const auto points = addonPoints(steam, "stable", false) + addonPoints(runtime, "26.08", true);
        // the old version of another platform doesn't count
        auto have = offered();
        have << ref("org.freedesktop.Platform.VulkanLayer.MangoHud", "24.08", true);
        QVERIFY(!refs(matchAddons(points, have, "x86_64", true)).join(' ').contains("installed"));
        have << ref("org.freedesktop.Platform.VulkanLayer.MangoHud", "26.08", true) << ref("com.valvesoftware.Steam.CompatibilityTool.Proton-GE", "test", true);
        QCOMPARE(refs(matchAddons(points, have, "x86_64", true)),
                 QStringList({"runtime/com.valvesoftware.Steam.CompatibilityTool.Proton-GE/x86_64/test installed",
                              "runtime/org.freedesktop.Platform.VulkanLayer.MangoHud/x86_64/26.08 installed"}));
    }
    // Lutris brings MangoHud itself: shown once, and not to remove
    void one_that_comes_with_the_app()
    {
        const auto points = addonPoints(lutris, "stable", false) + addonPoints(runtime, "26.08", true);
        auto have = offered();
        QCOMPARE(refs(matchAddons(points, have, "x86_64", true)), QStringList("runtime/org.freedesktop.Platform.VulkanLayer.MangoHud/x86_64/26.08"));
        have << ref("org.freedesktop.Platform.VulkanLayer.MangoHud", "26.08", true);
        QCOMPARE(refs(matchAddons(points, have, "x86_64", true)), QStringList("runtime/org.freedesktop.Platform.VulkanLayer.MangoHud/x86_64/26.08 installed automatic"));
    }
    void its_own_branch_when_it_names_none()
    {
        const auto points = addonPoints("[Extension org.example.App.Plugin]\nsubdirectories=true\nno-autodownload=true\n", "beta", false);
        QCOMPARE(points.size(), 1);
        QCOMPARE(points.first().versions, QStringList("beta"));
        QCOMPARE(addonPoints("not a file", "x", false).size(), 0);
    }
    // On in the app it was asked for and no other, and gone without a trace when it goes.
    void turned_on_for_one_app_and_undone()
    {
        QTemporaryDir dir;
        qputenv("RONINHUB_FLATPAK_USER_INSTALLATION", QFile::encodeName(dir.path()));
        const auto unset = qScopeGuard([] { qunsetenv("RONINHUB_FLATPAK_USER_INSTALLATION"); });
        FlatpakBackend b;
        const auto read = [&](const QString &app) {
            QFile f(dir.path() + "/overrides/" + app);
            return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
        };
        b.setAppVariable("org.example.Game", "MANGOHUD", "1");
        QCOMPARE(read("org.example.Game"), QByteArray("[Environment]\nMANGOHUD=1\n"));
        QCOMPARE(b.appVariable("org.example.Game", "MANGOHUD"), QStringLiteral("1"));
        QCOMPARE(QDir(dir.path() + "/overrides").entryList(QDir::Files), QStringList("org.example.Game"));
        QCOMPARE(b.appVariable("org.example.Other", "MANGOHUD"), QString());
        b.setAppVariable("org.example.Game", "MANGOHUD", {});
        QVERIFY(!QFile::exists(dir.path() + "/overrides/org.example.Game"));
        // what the person had set there stays
        const QByteArray theirs = "[Context]\nfilesystems=/games;\n\n[Environment]\nLANG=C\n";
        QFile f(dir.path() + "/overrides/org.example.Game");
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(theirs);
        f.close();
        b.setAppVariable("org.example.Game", "MANGOHUD", "1");
        QVERIFY(read("org.example.Game").contains("LANG=C\nMANGOHUD=1"));
        b.setAppVariable("org.example.Game", "MANGOHUD", {});
        QCOMPARE(read("org.example.Game"), theirs);
        b.setAppVariable("../../evil", "MANGOHUD", "1");
        QVERIFY(!QFile::exists(dir.path() + "/../evil"));
    }
};
QTEST_GUILESS_MAIN(TstAddons)
#include "tst_addons.moc"
