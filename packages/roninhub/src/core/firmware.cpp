#include "firmware.h"
#include "boundedrun.h"
#include "catalog.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QStandardPaths>

namespace {

bool has(const QJsonObject &o, const char *key, const char *flag)
{
    return o.value(QLatin1String(key)).toArray().contains(QJsonValue(QLatin1String(flag)));
}

// its words in English, whatever the desktop's language: some are looked for below
QStringList inEnglish(const QString &program, const QStringList &args) { return QStringList{QStringLiteral("LC_ALL=C.UTF-8"), program} + args; }

} // namespace

QList<FirmwareUpdate> parseFirmwareUpdates(const QByteArray &json, bool *ok)
{
    QList<FirmwareUpdate> out;
    const QJsonObject root = QJsonDocument::fromJson(json).object();
    *ok = root.value(QStringLiteral("Devices")).isArray();
    for (const QJsonValue &v : root.value(QStringLiteral("Devices")).toArray()) {
        const QJsonObject device = v.toObject();
        // locked: something has to be turned on in the BIOS first
        if (!has(device, "Flags", "updatable") || has(device, "Flags", "locked"))
            continue;
        for (const QJsonValue &r : device.value(QStringLiteral("Releases")).toArray()) {   // newest first
            const QJsonObject release = r.toObject();
            if (!has(release, "Flags", "is-upgrade") || has(release, "Flags", "blocked-approval") || has(release, "Flags", "blocked-version"))
                continue;
            FirmwareUpdate u;
            u.device = device.value(QStringLiteral("DeviceId")).toString();
            u.name = device.value(QStringLiteral("Name")).toString();
            u.vendor = device.value(QStringLiteral("Vendor")).toString();
            u.from = device.value(QStringLiteral("Version")).toString();
            u.to = release.value(QStringLiteral("Version")).toString();
            u.news = safeDescription(release.value(QStringLiteral("Description")).toString());
            u.size = release.value(QStringLiteral("Size")).toInteger();
            u.restart = has(device, "Flags", "needs-reboot") || has(device, "Flags", "needs-shutdown");
            u.encryption = has(device, "Flags", "affects-fde");
            if (u.name.isEmpty())
                u.name = release.value(QStringLiteral("Name")).toString();
            if (!u.device.isEmpty() && !u.to.isEmpty())
                out << u;
            break;
        }
    }
    return out;
}

QString firmwareFailure(const QByteArray &json, const QString &name)
{
    const QString said = QJsonDocument::fromJson(json).object().value(QStringLiteral("Error")).toObject().value(QStringLiteral("Message")).toString();
    const auto says = [&said](const char *words) { return said.contains(QLatin1String(words), Qt::CaseInsensitive); };
    if (says("external power") || says("AC power") || says("power source"))
        return QStringLiteral("Connect your PC to power to update %1.").arg(name);
    if (says("battery"))
        return QStringLiteral("The battery is too low to update %1. Charge it first.").arg(name);
    if (says("obtain auth") || says("not authorized") || says("authentication"))
        return QStringLiteral("%1 wasn't updated: it needs an administrator's password.").arg(name);
    if (says("resolve") || says("connect") || says("download") || says("network") || says("timed out"))
        return QStringLiteral("Couldn't download the update for %1. Check your internet connection.").arg(name);
    return QStringLiteral("Couldn't update %1. Try again later.").arg(name);
}

constexpr int needsReboot = 4;   // FWUPD_UPDATE_STATE_NEEDS_REBOOT

bool firmwareWaitsForRestart(const QByteArray &json, const QString &device)
{
    for (const QJsonValue &v : QJsonDocument::fromJson(json).object().value(QStringLiteral("Devices")).toArray()) {
        const QJsonObject d = v.toObject();
        if (d.value(QStringLiteral("DeviceId")).toString() == device)
            return d.value(QStringLiteral("UpdateState")).toInt() == needsReboot || has(d, "Flags", "needs-reboot") || has(d, "Flags", "needs-shutdown");
    }
    return false;
}

QString firmwareHeldBack(const QByteArray &json, const FirmwareUpdate &update)
{
    for (const QJsonValue &v : QJsonDocument::fromJson(json).object().value(QStringLiteral("Devices")).toArray()) {
        const QJsonObject d = v.toObject();
        if (d.value(QStringLiteral("DeviceId")).toString() != update.device)
            continue;
        if (d.value(QStringLiteral("Version")).toString() != update.from || d.value(QStringLiteral("UpdateState")).toInt() == needsReboot)
            return {};
        for (const QJsonValue &p : d.value(QStringLiteral("Problems")).toArray()) {
            const QString problem = p.toString();
            if (problem == QLatin1String("update-pending"))   // a disk that has it already, until the restart
                continue;
            if (problem == QLatin1String("require-ac-power"))
                return QStringLiteral("Connect your PC to power to update %1.").arg(update.name);
            if (problem.endsWith(QLatin1String("power-too-low")))
                return QStringLiteral("The battery is too low to update %1. Charge it first.").arg(update.name);
            return QStringLiteral("Couldn't update %1. Try again later.").arg(update.name);
        }
    }
    return {};
}

QList<FirmwareUpdate> FwupdFirmware::updates(bool refresh, bool *ok)
{
    *ok = true;
    if (QStandardPaths::findExecutable(m_program).isEmpty())
        return {};   // no fwupd: nothing to say
    int code = -1;
    if (refresh)   // offline or fetched a while ago: the list it has is good
        boundedRun(QStringLiteral("env"), inEnglish(m_program, {QStringLiteral("refresh"), QStringLiteral("--json")}), 20000, 1 << 20, &code);
    const QByteArray json = boundedRun(QStringLiteral("env"), inEnglish(m_program, {QStringLiteral("get-updates"), QStringLiteral("--json")}), 20000, 8 << 20, &code);
    return parseFirmwareUpdates(json, ok);
}

Job *FwupdFirmware::install(const FirmwareUpdate &update)
{
    auto *job = new Job;
    *m_restart = false;
    // No parent, and no way to cancel it: closing RoninHub halfway must not stop a firmware going in.
    const auto start = [program = m_program](const QStringList &args, QObject *context, std::function<void(bool, const QByteArray &)> done) {
        auto *p = new QProcess;
        QObject::connect(p, &QProcess::finished, context, [p, done](int code, QProcess::ExitStatus status) {
            done(status == QProcess::NormalExit && code == 0, p->readAllStandardOutput());
        });
        QObject::connect(p, &QProcess::finished, p, &QObject::deleteLater);
        QObject::connect(p, &QProcess::errorOccurred, context, [p, done](QProcess::ProcessError e) {
            if (e == QProcess::FailedToStart) {
                p->deleteLater();
                done(false, {});
            }
        });
        p->setStandardErrorFile(QProcess::nullDevice());
        p->start(QStringLiteral("env"), inEnglish(program, args));
    };
    start({QStringLiteral("update"), update.device, QStringLiteral("--assume-yes"), QStringLiteral("--json"), QStringLiteral("--no-reboot-check")}, job,
          [job, update, start, restart = m_restart](bool ok, const QByteArray &said) {
              if (!ok) {
                  job->finish(false, firmwareFailure(said, update.name));
                  return;
              }
              // it ends well too with a device fwupd holds back (a laptop on battery), left as it was
              start({QStringLiteral("get-devices"), QStringLiteral("--json")}, job, [job, update, restart](bool, const QByteArray &devices) {
                  if (const QString why = firmwareHeldBack(devices, update); !why.isEmpty()) {
                      job->finish(false, why);
                      return;
                  }
                  *restart = update.restart || firmwareWaitsForRestart(devices, update.device);
                  job->finish(true);
              });
          });
    return job;
}
