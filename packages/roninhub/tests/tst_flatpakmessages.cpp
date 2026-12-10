// What RoninHub tells the user when Flatpak fails, from Flatpak's own error text.
#include <QtTest>

#include "flatpakbackend.h"

class TestFlatpakMessages : public QObject
{
    Q_OBJECT
private slots:
    void outOfSpaceIsNotANetworkProblem()
    {
        // The live session in a 6 GB VM, installing GNOME Calculator (2026-12-10).
        const QString full = QStringLiteral("While pulling runtime/org.gnome.Platform/x86_64/51 from remote flathub: "
                                            "Writing content object: min-free-space-size 500MB would be exceeded, at least 99.1 MB requested");
        QCOMPARE(flatpakFailureMessage(full, QStringLiteral("Calculator")),
                 QStringLiteral("There isn't enough free space to install Calculator."));
        QCOMPARE(flatpakFailureMessage(QStringLiteral("Error writing to file: No space left on device"), QStringLiteral("Krita")),
                 QStringLiteral("There isn't enough free space to install Krita."));
    }

    void networkAndOtherFailures()
    {
        QCOMPARE(flatpakFailureMessage(QStringLiteral("While fetching https://dl.flathub.org/repo/summary: Could not resolve hostname"), QStringLiteral("Krita")),
                 QStringLiteral("Couldn't download Krita. Check your internet connection."));
        QCOMPARE(flatpakFailureMessage(QStringLiteral("Something else went wrong"), QStringLiteral("Krita")),
                 QStringLiteral("Couldn't install Krita. Try again later."));
    }
};

QTEST_GUILESS_MAIN(TestFlatpakMessages)
#include "tst_flatpakmessages.moc"
