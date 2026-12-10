#include "gpu.h"

#include <QRegularExpression>
#include <QStringList>

namespace {

// "<slot> <class name> [0300]: <description> [vvvv:dddd] (rev xx)"
const QRegularExpression deviceLine(QStringLiteral("^\\S+ [^\\[]*\\[(03(?:00|02|80))\\]: (.*) \\[([0-9a-f]{4}):([0-9a-f]{4})\\]"));

QString vendorFor(const QString &id)
{
    if (id == QLatin1String("10de"))
        return QStringLiteral("nvidia");
    if (id == QLatin1String("1002"))
        return QStringLiteral("amd");
    if (id == QLatin1String("8086"))
        return QStringLiteral("intel");
    return QStringLiteral("other");
}

// The description without its vendor: "Navi 21 [Radeon RX 6800]" from "Advanced Micro Devices, Inc. [AMD/ATI] Navi 21 [...]".
QString withoutVendor(QString d, const QString &vendor)
{
    static const QStringList prefixes = {QStringLiteral("NVIDIA Corporation "), QStringLiteral("Advanced Micro Devices, Inc. [AMD/ATI] "),
                                         QStringLiteral("Advanced Micro Devices, Inc. "), QStringLiteral("Intel Corporation ")};
    if (vendor != QLatin1String("other"))
        for (const QString &p : prefixes)
            if (d.startsWith(p))
                return d.mid(p.size());
    return d;
}

} // namespace

QString nvidiaFlavour(const QString &chip, uint deviceId)
{
    static const QRegularExpression code(QStringLiteral("^(TU|GA|AD|GB|GH|GM|GP|GV)\\d"));
    const auto m = code.match(chip);
    if (!m.hasMatch())
        return chip.isEmpty() && deviceId >= 0x1e00 ? QStringLiteral("nvidia") : QString();  // unnamed: too new for the id list
    const QString family = m.captured(1);
    if (family == QLatin1String("GM") || family == QLatin1String("GP") || family == QLatin1String("GV"))
        return QStringLiteral("nvidia-legacy");
    return QStringLiteral("nvidia");
}

QList<Gpu> parseLspci(const QString &text)
{
    QList<Gpu> out;
    Gpu *current = nullptr;
    for (const QString &line : text.split(QLatin1Char('\n'))) {
        if (!line.startsWith(QLatin1Char('\t')) && !line.isEmpty()) {
            current = nullptr;
            const auto m = deviceLine.match(line);
            if (!m.hasMatch())
                continue;
            Gpu g;
            g.vendor = vendorFor(m.captured(3));
            const QString rest = withoutVendor(m.captured(2), g.vendor);
            // A marketing name in brackets at the end, after the chip's codename.
            static const QRegularExpression named(QStringLiteral("^(.*?)\\s*\\[([^\\]]+)\\]$"));
            const auto n = named.match(rest);
            QString marketing = n.hasMatch() ? n.captured(2) : rest;
            g.chip = n.hasMatch() ? n.captured(1).section(QLatin1Char(' '), -1) : QString();
            if (g.vendor == QLatin1String("amd"))
                g.name = QStringLiteral("AMD ") + marketing;
            else if (g.vendor == QLatin1String("intel"))
                g.name = QStringLiteral("Intel ") + marketing;
            else if (g.vendor == QLatin1String("nvidia"))
                g.name = marketing;
            else
                g.name = m.captured(2);
            if (g.vendor == QLatin1String("nvidia"))
                g.flavour = nvidiaFlavour(g.chip, m.captured(4).toUInt(nullptr, 16));
            out << g;
            current = &out.last();
        } else if (current && line.trimmed().startsWith(QLatin1String("Kernel driver in use:"))) {
            current->driver = line.section(QLatin1Char(':'), 1).trimmed();
        }
    }
    return out;
}

bool secureBootOn(const QByteArray &efiVariable)
{
    return efiVariable.size() >= 5 && efiVariable.at(4) == 1;
}
