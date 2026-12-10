#pragma once
#include <QByteArray>
#include <QList>
#include <QString>

// A graphics card, as `lspci -nnk` describes it.
struct Gpu {
    QString vendor;   // "nvidia", "amd", "intel" or "other"
    QString name;     // what people know it as: "GeForce RTX 3080", "AMD Radeon RX 6800"
    QString chip;     // the chip's codename when lspci gives one: "GA102"
    QString driver;   // kernel driver in use: "nouveau", "nvidia", "amdgpu", "i915"; empty when none
    QString flavour;  // the RoninOS driver it should get: "nvidia", "nvidia-legacy" or none
};

QList<Gpu> parseLspci(const QString &lspciNnk);
QString nvidiaFlavour(const QString &chip, uint deviceId);
bool secureBootOn(const QByteArray &efiVariable);
