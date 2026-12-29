// What RoninHub tells the user when Flatpak fails, from Flatpak's own error text.
#include <gio/gio.h>   // before Qt: GLib has names Qt makes macros of

#include <QThread>
#include <QtTest>

#include "flatpakbackend.h"
#include "job.h"

// GLib's own, watched: what the backend cancels a job with, whether it is still there, and whether it was used once gone.
static GCancellable *watched = nullptr;
static QAtomicInt gone, usedOnceGone;
extern "C" GCancellable *g_cancellable_new(void)
{
    watched = G_CANCELLABLE(g_object_new(G_TYPE_CANCELLABLE, nullptr));
    g_object_weak_ref(G_OBJECT(watched), [](gpointer, GObject *) { gone = 1; }, nullptr);
    return watched;
}
extern "C" void g_cancellable_cancel(GCancellable *cancellable)
{
    if (cancellable == watched && gone)
        usedOnceGone = 1;
}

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

    // Cancel pressed as the install ends: its thread is done with Flatpak, and the window hasn't heard of it yet.
    void aJobIsCancelledAsItEnds()
    {
        QTemporaryDir dir;
        QFile notAFolder(dir.path() + "/flatpak");   // Flatpak can't open it: the job ends at once
        QVERIFY(notAFolder.open(QIODevice::WriteOnly));
        notAFolder.close();
        qputenv("RONINHUB_FLATPAK_INSTALLATION", QFile::encodeName(notAFolder.fileName()));
        FlatpakBackend flatpak;
        Job *job = flatpak.install("app/org.example.App/x86_64/stable", "flathub", "App", {});
        QThread::msleep(500);
        QVERIFY(!job->isFinished());
        QVERIFY(job->canCancel());
        job->cancel();
        QVERIFY2(!usedOnceGone, "the job was cancelled with memory already freed");
        QTRY_VERIFY(job->isFinished());
        QVERIFY(!job->ok());
        delete job;
        QVERIFY(gone);   // nor is it kept for good
    }
};

QTEST_GUILESS_MAIN(TestFlatpakMessages)
#include "tst_flatpakmessages.moc"
