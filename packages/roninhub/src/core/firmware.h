#pragma once
#include <QList>
#include <QString>
#include <memory>

#include "job.h"

// A newer firmware for a piece of this PC (its BIOS, a disk, a dock, a mouse), as fwupd offers it.
struct FirmwareUpdate {
    QString device;   // fwupd's id for it
    QString name, vendor;
    QString from, to;
    QString news;     // what the maker says of it: safe markup (safeDescription)
    qint64 size = 0;
    bool restart = false;     // it goes in while the PC restarts
    bool encryption = false;  // an encrypted disk can ask for its recovery key after it
};

struct IFirmware {
    virtual ~IFirmware() = default;
    // Blocks, so never on the UI thread. refresh: get the list of firmwares again first.
    // *ok: false when it couldn't be read (what was known stays).
    virtual QList<FirmwareUpdate> updates(bool refresh, bool *ok) = 0;
    virtual Job *install(const FirmwareUpdate &update) = 0;
    virtual bool restartNeeded() const { return false; }  // the last one installed waits for a restart
};

// What `fwupdmgr get-updates --json` says: only what can be installed from here, the newest of each.
QList<FirmwareUpdate> parseFirmwareUpdates(const QByteArray &json, bool *ok);
// What went wrong, for the person: fwupdmgr's own words are for whoever wrote it.
QString firmwareFailure(const QByteArray &json, const QString &name);
// `fwupdmgr get-devices --json`, after an install: the device waits for a restart.
bool firmwareWaitsForRestart(const QByteArray &json, const QString &device);
// The same: why fwupd left the device as it was (on battery, say), for the person; empty when it didn't.
QString firmwareHeldBack(const QByteArray &json, const FirmwareUpdate &update);

// fwupd through its own program. It asks no password for firmware signed by its maker.
class FwupdFirmware : public IFirmware
{
public:
    explicit FwupdFirmware(const QString &program = QStringLiteral("fwupdmgr")) : m_program(program) {}
    QList<FirmwareUpdate> updates(bool refresh, bool *ok) override;
    Job *install(const FirmwareUpdate &update) override;
    bool restartNeeded() const override { return *m_restart; }

private:
    QString m_program;
    std::shared_ptr<bool> m_restart = std::make_shared<bool>(false);   // a job may outlive this
};
