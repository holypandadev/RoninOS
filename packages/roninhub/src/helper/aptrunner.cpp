#include "aptrunner.h"

#include <QProcessEnvironment>

namespace {
QProcessEnvironment aptEnv()
{
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("DEBIAN_FRONTEND"), QStringLiteral("noninteractive"));
    env.insert(QStringLiteral("APT_LISTCHANGES_FRONTEND"), QStringLiteral("none"));
    env.insert(QStringLiteral("LC_ALL"), QStringLiteral("C.UTF-8"));
    env.remove(QStringLiteral("LANGUAGE"));  // gettext reads it before C.UTF-8 (review 20 Dec)
    return env;
}

QString aptGet() { return qEnvironmentVariable("RONINHUB_APT_GET", QStringLiteral("/usr/bin/apt-get")); }
} // namespace

AptRunner::AptRunner(QObject *parent) : QObject(parent) {}

bool AptRunner::isRunning() const { return m_proc && m_proc->state() != QProcess::NotRunning; }
void AptRunner::cancel()
{
    if (isRunning())
        m_proc->terminate();
}

void AptRunner::start(const QStringList &args, AptMode mode, const QString &dir)
{
    m_mode = mode;
    m_buffer.clear();
    m_tail.clear();
    delete m_proc;
    m_proc = new QProcess(this);
    m_proc->setProcessEnvironment(aptEnv());
    if (!dir.isEmpty())
        m_proc->setWorkingDirectory(dir);
    m_proc->setProcessChannelMode(QProcess::MergedChannels);
    // DPkg::Lock::Timeout: apt open in a terminal holds the lock for a while; wait, don't fail.
    QStringList full = {QStringLiteral("-q"), QStringLiteral("-o"), QStringLiteral("APT::Status-Fd=1"),
                        QStringLiteral("-o"), QStringLiteral("DPkg::Lock::Timeout=120"),
                        QStringLiteral("-o"), QStringLiteral("Dpkg::Options::=--force-confdef"),
                        QStringLiteral("-o"), QStringLiteral("Dpkg::Options::=--force-confold")};
    full += args;
    connect(m_proc, &QProcess::readyRead, this, [this] {
        m_buffer += m_proc->readAll();
        qsizetype nl;
        while ((nl = m_buffer.indexOf('\n')) >= 0) {
            const QString line = QString::fromUtf8(m_buffer.left(nl));
            m_buffer.remove(0, nl + 1);
            if (auto p = parseAptStatus(line, m_mode))
                emit progress(p->percent, p->phase);
            else {
                m_tail += line + QLatin1Char('\n');
                if (m_tail.size() > 8000)
                    m_tail = m_tail.right(8000);
            }
        }
    });
    connect(m_proc, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        emit finished(status == QProcess::NormalExit && code == 0, m_tail);
    });
    m_proc->start(aptGet(), full);
}

QString AptRunner::simulate(const QStringList &args, int *exitCode)
{
    QProcess p;
    p.setProcessEnvironment(aptEnv());
    p.setProcessChannelMode(QProcess::MergedChannels);  // apt's "E:" lines say why a simulation failed
    p.start(aptGet(), QStringList{QStringLiteral("-s"), QStringLiteral("-q")} + args);
    const bool done = p.waitForFinished(120000);
    if (!done) {   // a simulation that hangs is a failure, never "nothing to do"
        p.kill();
        p.waitForFinished(2000);
    }
    if (exitCode)
        *exitCode = done && p.exitStatus() == QProcess::NormalExit ? p.exitCode() : -1;
    return QString::fromUtf8(p.readAllStandardOutput());
}
