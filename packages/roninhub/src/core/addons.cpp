#include "addons.h"

#include <QHash>
#include <memory>
#include <glib.h>

namespace {
using Keys = std::unique_ptr<GKeyFile, decltype(&g_key_file_unref)>;
Keys keysOf(const QByteArray &metadata)
{
    Keys k(g_key_file_new(), g_key_file_unref);
    g_key_file_load_from_data(k.get(), metadata.constData(), gsize(metadata.size()), G_KEY_FILE_NONE, nullptr);
    return k;
}
QString value(const Keys &k, const char *group, const char *key)
{
    g_autofree char *v = g_key_file_get_string(k.get(), group, key, nullptr);
    return v ? QString::fromUtf8(v).trimmed() : QString();
}
bool isOn(const Keys &k, const char *group, const char *key) { return value(k, group, key) == QLatin1String("true"); }
} // namespace

QList<AddonPoint> addonPoints(const QByteArray &metadata, const QString &ownBranch, bool runtime)
{
    QList<AddonPoint> out;
    const Keys k = keysOf(metadata);
    g_auto(GStrv) groups = g_key_file_get_groups(k.get(), nullptr);
    for (char **g = groups; g && *g; ++g) {
        const QString group = QString::fromUtf8(*g);
        if (!group.startsWith(QLatin1String("Extension ")))
            continue;
        AddonPoint p;
        p.name = group.mid(10).section(QLatin1Char('@'), 0, 0).trimmed();   // "name@tag": the same one twice
        p.versions = value(k, *g, "versions").split(QLatin1Char(';'), Qt::SkipEmptyParts);
        const QString version = value(k, *g, "version");
        if (p.versions.isEmpty())
            p.versions = {version.isEmpty() ? ownBranch : version};
        p.subdirectories = isOn(k, *g, "subdirectories");
        p.automatic = !isOn(k, *g, "no-autodownload");
        p.conditional = !value(k, *g, "download-if").isEmpty() || !value(k, *g, "enable-if").isEmpty();
        p.runtime = runtime;
        if (!p.name.isEmpty())
            out << p;
    }
    return out;
}

bool runsOtherPrograms(const QByteArray &metadata)
{
    return value(keysOf(metadata), "Context", "features").split(QLatin1Char(';')).contains(QStringLiteral("multiarch"));
}

QList<FlatpakAddon> matchAddons(const QList<AddonPoint> &points, const QList<RuntimeRef> &refs, const QString &arch, bool gameLayers)
{
    QHash<QString, QList<const RuntimeRef *>> byId;
    for (const RuntimeRef &r : refs)
        if (r.arch == arch)
            byId[r.id] << &r;
    QList<FlatpakAddon> out;
    QStringList done;
    for (const AddonPoint &p : points) {   // the app's own first
        if (p.conditional || (p.runtime && !gameLayers))
            continue;
        QStringList ids;
        if (p.subdirectories) {
            for (auto it = byId.cbegin(); it != byId.cend(); ++it)
                if (it.key().startsWith(p.name + QLatin1Char('.')))
                    ids << it.key();
        } else if (byId.contains(p.name)) {
            ids << p.name;
        }
        ids.sort();
        for (const QString &id : std::as_const(ids)) {
            if (done.contains(id))
                continue;
            const auto all = byId.value(id);
            FlatpakAddon a;
            for (const QString &version : p.versions) {
                for (const RuntimeRef *r : all) {
                    if (r->branch != version || (!a.ref.isEmpty() && !r->installed) || a.installed)
                        continue;
                    // one already installed wins over another that would work too
                    a.ref = QStringLiteral("runtime/%1/%2/%3").arg(id, arch, version);
                    a.installed = r->installed;
                    a.remote = r->remote;
                }
            }
            if (a.ref.isEmpty())
                continue;
            a.id = id;
            a.automatic = p.automatic && a.installed;
            done << id;
            out << a;
        }
    }
    return out;
}
