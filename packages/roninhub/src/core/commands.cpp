#include "commands.h"

#include <QProcess>

int ProcessCommands::run(const QString &program, const QStringList &args, QString *out)
{
    QProcess p;
    p.setStandardInputFile(QProcess::nullDevice());  // nothing run here reads from RoninHub
    p.start(program, args);
    if (!p.waitForStarted(2000) || !p.waitForFinished(5000)) {
        p.kill();
        p.waitForFinished(500);
        return -1;
    }
    if (out)
        *out = QString::fromUtf8(p.readAllStandardOutput());
    return p.exitStatus() == QProcess::NormalExit ? p.exitCode() : -1;
}
