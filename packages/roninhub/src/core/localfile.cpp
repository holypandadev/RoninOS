#include "localfile.h"

#include <QStandardPaths>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QUrl>
#include <QtEndian>
#include <algorithm>

FileKind detectKind(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly))
        return FileKind::Unknown;
    const QByteArray head = f.read(512);
    if (head.startsWith("!<arch>\ndebian-binary"))
        return FileKind::Deb;
    if (head.startsWith("\x7f" "ELF") && head.size() >= 11 && head.mid(8, 2) == "AI") {
        if (head.at(10) == 2)
            return FileKind::AppImage;
        if (head.at(10) == 1)
            return FileKind::OldAppImage;
        return FileKind::Unknown;
    }
    // a keyfile: comments and blank lines may come before the group
    for (const QByteArray &line : head.split('\n')) {
        const QByteArray l = line.trimmed();
        if (l.isEmpty() || l.startsWith('#'))
            continue;
        if (l == "[Flatpak Ref]")
            return FileKind::FlatpakRef;
        break;
    }
    if (path.endsWith(QLatin1String(".flatpak"), Qt::CaseInsensitive))
        return FileKind::FlatpakBundle;  // libflatpak checks the content when it reads the bundle
    return FileKind::Unknown;
}

QHash<QString, QString> parseControl(const QString &text)
{
    QHash<QString, QString> out;
    QString key;
    for (const QString &line : text.split(QLatin1Char('\n'))) {
        if (line.isEmpty())
            continue;
        if ((line.startsWith(QLatin1Char(' ')) || line.startsWith(QLatin1Char('\t'))) && !key.isEmpty()) {
            out[key] += QLatin1Char('\n') + line.trimmed();
            continue;
        }
        const qsizetype colon = line.indexOf(QLatin1Char(':'));
        if (colon <= 0)
            continue;
        key = line.left(colon);
        out.insert(key, line.mid(colon + 1).trimmed());
    }
    return out;
}

bool addsAptSource(const QStringList &dataPaths, const QHash<QString, QByteArray> &scripts)
{
    for (const QString &p : dataPaths) {
        QString path = p;
        if (path.startsWith(QLatin1String("./")))
            path = path.mid(1);
        if (path == QLatin1String("/etc/apt/sources.list")
            || (path.startsWith(QLatin1String("/etc/apt/sources.list.d/")) && path.length() > 24 && !path.endsWith(QLatin1Char('/'))))
            return true;
    }
    for (const QByteArray &s : scripts)
        if (s.contains("/etc/apt/sources.list") || s.contains("add-apt-repository")
            || s.contains("Dir::Etc::sourceparts") || s.contains("Dir::Etc::sourcelist"))  // the path from apt-config
            return true;
    return false;
}

QStringList simulatedInstalls(const QString &simulation, const QString &self)
{
    static const QRegularExpression inst(QStringLiteral("^Inst (\\S+)"));
    QStringList out;
    for (const QString &line : simulation.split(QLatin1Char('\n'))) {
        const auto m = inst.match(line);
        if (m.hasMatch() && m.captured(1) != self && !out.contains(m.captured(1)))
            out << m.captured(1);
    }
    return out;
}

QStringList missingFromSimulation(const QString &simulation)
{
    // " pkg : Depends: libfoo1 (>= 2) but it is not installable"
    static const QRegularExpression dep(QStringLiteral("(?:Pre)?Depends: (.+?)(?: but .*)?$"));
    QStringList out;
    for (const QString &line : simulation.split(QLatin1Char('\n'))) {
        const auto m = dep.match(line);
        if (m.hasMatch())
            out << m.captured(1).trimmed();
    }
    return out;
}

QStringList simulatedRemovals(const QString &simulation)
{
    static const QRegularExpression remv(QStringLiteral("^(?:Remv|Purg) ([^\\s:]+)"), QRegularExpression::MultilineOption);
    QStringList out;
    for (auto it = remv.globalMatch(simulation); it.hasNext();)
        out << it.next().captured(1);
    out.removeDuplicates();
    return out;
}

QStringList relationNames(const QString &field)
{
    static const QRegularExpression separator(QStringLiteral("[,|]"));
    static const QRegularExpression name(QStringLiteral("^\\s*([a-z0-9][a-z0-9+.-]*)"));
    QStringList out;
    for (const QString &part : field.split(separator, Qt::SkipEmptyParts))
        if (const auto m = name.match(part); m.hasMatch())
            out << m.captured(1);
    return out;
}

QStringList lostWith(const QStringList &removed, const QHash<QString, QString> &fields, const QSet<QString> &keep)
{
    const QStringList provides = relationNames(fields.value(QStringLiteral("Provides")));
    const QStringList replaces = relationNames(fields.value(QStringLiteral("Replaces")));
    QStringList out;
    for (const QString &p : removed)
        if (!provides.contains(p) || !replaces.contains(p) || keep.contains(p) || p.startsWith(QLatin1String("roninos-"))
            || p.startsWith(QLatin1String("linux-image-")))
            out << p;
    return out;
}

QString nameList(const QStringList &names)
{
    if (names.size() < 2)
        return names.join(QString());
    return QStringList(names.mid(0, names.size() - 1)).join(QStringLiteral(", ")) + QStringLiteral(" and ") + names.last();
}

namespace {

// Lines of one keyfile group, key -> value.
QHash<QString, QString> keyfileGroup(const QByteArray &keyfile, const QString &group)
{
    QHash<QString, QString> out;
    bool in = false;
    for (const QByteArray &raw : keyfile.split('\n')) {
        const QString line = QString::fromUtf8(raw).trimmed();
        if (line.startsWith(QLatin1Char('['))) {
            in = line == QLatin1Char('[') + group + QLatin1Char(']');
            continue;
        }
        const qsizetype eq = line.indexOf(QLatin1Char('='));
        if (in && eq > 0 && !line.startsWith(QLatin1Char('#')))
            out.insert(line.left(eq).trimmed(), line.mid(eq + 1).trimmed());
    }
    return out;
}

QStringList listValue(const QString &v)
{
    QStringList out = v.split(QLatin1Char(';'), Qt::SkipEmptyParts);
    for (auto &s : out)
        s = s.trimmed();
    return out;
}

QString folderWords(const QString &fs)
{
    static const QHash<QString, QString> xdg = {
        {QStringLiteral("xdg-download"), QStringLiteral("your Downloads folder")},
        {QStringLiteral("xdg-documents"), QStringLiteral("your Documents folder")},
        {QStringLiteral("xdg-pictures"), QStringLiteral("your Pictures folder")},
        {QStringLiteral("xdg-music"), QStringLiteral("your Music folder")},
        {QStringLiteral("xdg-videos"), QStringLiteral("your Videos folder")},
        {QStringLiteral("xdg-desktop"), QStringLiteral("your Desktop folder")},
        {QStringLiteral("home"), QStringLiteral("all your files")},
        {QStringLiteral("host"), QStringLiteral("all files on this computer")},
        {QStringLiteral("host-os"), QStringLiteral("the system's programs")},
        {QStringLiteral("host-etc"), QStringLiteral("the system's settings")},
        {QStringLiteral("xdg-config"), QStringLiteral("the settings of your apps")},
        {QStringLiteral("xdg-data"), QStringLiteral("the data of your apps")},
        {QStringLiteral("xdg-cache"), QStringLiteral("the temporary files of your apps")},
        {QStringLiteral("xdg-config/kdeglobals"), QStringLiteral("the desktop's colours and fonts")},
        {QStringLiteral("xdg-config/gtk-3.0"), QStringLiteral("the desktop's colours and fonts")},
        {QStringLiteral("xdg-config/gtk-4.0"), QStringLiteral("the desktop's colours and fonts")},
        {QStringLiteral("xdg-run/gvfs"), QStringLiteral("files on network drives and phones")},
        {QStringLiteral("xdg-run/gvfsd"), QStringLiteral("files on network drives and phones")},
        {QStringLiteral("xdg-run/pipewire-0"), QStringLiteral("the PC's sound and video streams")},
    };
    // where the rest of those are: said as the folder it is
    static const QHash<QString, QString> places = {
        {QStringLiteral("xdg-config"), QStringLiteral("the folder ~/.config/")},
        {QStringLiteral("xdg-data"), QStringLiteral("the folder ~/.local/share/")},
        {QStringLiteral("xdg-cache"), QStringLiteral("the folder ~/.cache/")},
        {QStringLiteral("xdg-run"), QStringLiteral("what other programs share in ")},
    };
    const QString base = fs.section(QLatin1Char('/'), 0, 0);
    if (xdg.contains(fs))
        return xdg.value(fs);
    if (places.contains(base) && fs != base)
        return places.value(base) + fs.section(QLatin1Char('/'), 1);
    if (xdg.contains(base) && base.startsWith(QLatin1String("xdg-")))
        return xdg.value(base).chopped(QStringLiteral(" folder").size()) + QStringLiteral(" folder ") + fs.section(QLatin1Char('/'), 1);
    if (fs.startsWith(QLatin1String("~/")))
        return QStringLiteral("the folder ") + fs;
    return fs;  // an absolute path or something new: say it as it is
}

// Whether a bus policy lets the app talk to `name`, by that name or a wildcard ("org.freedesktop.*").
bool reaches(const QStringList &names, const QString &name)
{
    return std::any_of(names.cbegin(), names.cend(), [&name](const QString &n) {
        return n == name || (n.endsWith(QLatin1String(".*")) && (name + QLatin1Char('.')).startsWith(n.chopped(1)));
    });
}

// The names a bus policy lets the app talk to or own; "see" and "none" give it nothing.
QStringList busNames(const QByteArray &metadata, const QString &group)
{
    QStringList out;
    const auto policy = keyfileGroup(metadata, group);
    for (auto it = policy.cbegin(); it != policy.cend(); ++it)
        if (it.value() == QLatin1String("talk") || it.value() == QLatin1String("own"))
            out << it.key();
    return out;
}

// What a list of the [Context] group gives: "!x" is taken away, "if:x:condition" is x at times.
QStringList given(const QString &value)
{
    QStringList out;
    for (const QString &v : listValue(value))
        if (!v.startsWith(QLatin1Char('!')))
            out << (v.startsWith(QLatin1String("if:")) ? v.section(QLatin1Char(':'), 1, 1) : v);
    return out;
}

bool anyBut(const QStringList &all, const QStringList &known)
{
    return std::any_of(all.cbegin(), all.cend(), [&known](const QString &v) { return !known.contains(v); });
}

} // namespace

QStringList plainPermissions(const QByteArray &metadata)
{
    QStringList out;
    auto add = [&](const QString &s) {
        if (!out.contains(s))
            out << s;
    };
    const auto ctx = keyfileGroup(metadata, QStringLiteral("Context"));
    const QStringList shared = given(ctx.value(QStringLiteral("shared")));
    const QStringList sockets = given(ctx.value(QStringLiteral("sockets")));
    const QStringList devices = given(ctx.value(QStringLiteral("devices")));
    const QStringList features = given(ctx.value(QStringLiteral("features")));
    if (shared.contains(QLatin1String("network")))
        add(QStringLiteral("Use the internet"));
    if (sockets.contains(QLatin1String("x11")))
        add(QStringLiteral("Show windows with X11, which lets it see other apps' windows"));
    if (sockets.contains(QLatin1String("pulseaudio")))
        add(QStringLiteral("Play and record sound"));
    if (sockets.contains(QLatin1String("cups")))
        add(QStringLiteral("Print"));
    if (sockets.contains(QLatin1String("ssh-auth")))
        add(QStringLiteral("Use your SSH keys"));
    if (sockets.contains(QLatin1String("gpg-agent")))
        add(QStringLiteral("Use your GPG keys"));
    if (sockets.contains(QLatin1String("pcsc")))
        add(QStringLiteral("Use smart cards"));
    if (sockets.contains(QLatin1String("session-bus")))
        add(QStringLiteral("Talk to any app you have open"));
    if (sockets.contains(QLatin1String("system-bus")))
        add(QStringLiteral("Talk to any system service"));
    if (devices.contains(QLatin1String("all")))
        add(QStringLiteral("Use all devices, such as cameras and game controllers"));
    else {
        if (devices.contains(QLatin1String("dri")))
            add(QStringLiteral("Use the graphics card"));
        if (devices.contains(QLatin1String("input")))
            add(QStringLiteral("Use game controllers and other input devices"));
        if (devices.contains(QLatin1String("kvm")))
            add(QStringLiteral("Run virtual machines"));
        if (devices.contains(QLatin1String("usb")))
            add(QStringLiteral("Use USB devices"));
    }
    if (!given(keyfileGroup(metadata, QStringLiteral("USB Devices")).value(QStringLiteral("enumerable-devices"))).isEmpty())
        add(QStringLiteral("Ask to use some USB devices"));
    for (QString fs : listValue(ctx.value(QStringLiteral("filesystems")))) {
        if (fs.startsWith(QLatin1Char('!')))
            continue;  // a folder taken away, not given
        bool readOnly = false;
        if (fs.endsWith(QLatin1String(":ro"))) {
            readOnly = true;
            fs.chop(3);
        } else if (fs.endsWith(QLatin1String(":rw")) || fs.endsWith(QLatin1String(":create"))) {
            fs = fs.section(QLatin1Char(':'), 0, 0);
        }
        add((readOnly ? QStringLiteral("Read ") : QStringLiteral("Read and change ")) + folderWords(fs));
    }
    // What matters most by its name, and the rest in general: what isn't named is never passed over, or an app that
    // has only that would read as having nothing (review 25 Dec).
    using Words = QList<QPair<QString, QString>>;
    static const QString outside = QStringLiteral("Run programs outside its sandbox"), passwords = QStringLiteral("Use the passwords saved on this PC");
    static const Words onSession{{QStringLiteral("org.freedesktop.Flatpak"), outside},
                                 {QStringLiteral("org.freedesktop.systemd1"), outside},   // it starts whatever it is told to
                                 {QStringLiteral("org.freedesktop.secrets"), passwords},
                                 {QStringLiteral("org.gnome.keyring"), passwords},
                                 {QStringLiteral("org.kde.kwalletd5"), passwords},
                                 {QStringLiteral("org.kde.kwalletd6"), passwords},
                                 {QStringLiteral("org.freedesktop.impl.portal.PermissionStore"), QStringLiteral("Change what other apps are allowed to do")},
                                 {QStringLiteral("ca.desrt.dconf"), QStringLiteral("Change the desktop's settings")}};
    static const Words onSystem{{QStringLiteral("org.freedesktop.UDisks2"), QStringLiteral("Manage the PC's disks")},
                                {QStringLiteral("org.freedesktop.NetworkManager"), QStringLiteral("See and change the network connections")},
                                {QStringLiteral("org.bluez"), QStringLiteral("Use Bluetooth")}};
    const auto say = [&add](QStringList names, const Words &words, const QString &rest) {
        for (const auto &[name, what] : words)
            if (reaches(names, name))
                add(what);
        for (const auto &[name, what] : words)
            names.removeAll(name);
        if (!names.isEmpty())   // a wildcard is here too: it reaches more than what is named
            add(rest);
    };
    say(busNames(metadata, QStringLiteral("Session Bus Policy")), onSession, QStringLiteral("Talk to other apps and the desktop"));
    say(busNames(metadata, QStringLiteral("System Bus Policy")), onSystem, QStringLiteral("Talk to other system services"));
    if (features.contains(QLatin1String("bluetooth")))
        add(QStringLiteral("Use Bluetooth"));
    // its own windows (wayland; X11 only where there is no Wayland) and what every X11 app shares give it nothing more
    QStringList ordinaryShared{QStringLiteral("network")};
    if (sockets.contains(QLatin1String("x11")) || sockets.contains(QLatin1String("fallback-x11")))
        ordinaryShared << QStringLiteral("ipc");
    static const QStringList saidSockets{QStringLiteral("x11"), QStringLiteral("fallback-x11"), QStringLiteral("wayland"), QStringLiteral("pulseaudio"),
                                         QStringLiteral("cups"), QStringLiteral("ssh-auth"), QStringLiteral("gpg-agent"), QStringLiteral("pcsc"),
                                         QStringLiteral("session-bus"), QStringLiteral("system-bus")};
    static const QStringList saidDevices{QStringLiteral("all"), QStringLiteral("dri"), QStringLiteral("input"), QStringLiteral("kvm"), QStringLiteral("usb")};
    static const QStringList saidFeatures{QStringLiteral("bluetooth"), QStringLiteral("multiarch"), QStringLiteral("per-app-dev-shm")};
    if (anyBut(shared, ordinaryShared) || anyBut(sockets, saidSockets) || anyBut(devices, saidDevices) || anyBut(features, saidFeatures))
        add(QStringLiteral("Use other parts of this PC"));
    return out;
}

qint64 elfEnd(const QByteArray &header)
{
    if (header.size() < 64 || !header.startsWith("\x7f" "ELF"))
        return 0;
    const bool is64 = header.at(4) == 2;
    const bool little = header.at(5) == 1;
    const auto *d = reinterpret_cast<const uchar *>(header.constData());
    auto u16 = [&](int off) { return little ? qFromLittleEndian<quint16>(d + off) : qFromBigEndian<quint16>(d + off); };
    auto u32 = [&](int off) { return little ? qFromLittleEndian<quint32>(d + off) : qFromBigEndian<quint32>(d + off); };
    auto u64 = [&](int off) { return little ? qFromLittleEndian<quint64>(d + off) : qFromBigEndian<quint64>(d + off); };
    const quint64 shoff = is64 ? u64(0x28) : u32(0x20);
    const quint64 entsize = is64 ? u16(0x3A) : u16(0x2E);
    const quint64 num = is64 ? u16(0x3C) : u16(0x30);
    // checked before adding, so a huge offset can't wrap round to a small end
    const quint64 limit = quint64(1) << 40;
    if (shoff > limit || entsize * num > limit)
        return 0;
    return qint64(shoff + entsize * num);
}

QString appImageSlug(const QString &fileName)
{
    QString stem = QFileInfo(fileName).fileName();
    if (stem.endsWith(QLatin1String(".appimage"), Qt::CaseInsensitive))
        stem.chop(9);
    QString out;
    for (const QChar c : stem) {
        const bool ok = (c >= QLatin1Char('a') && c <= QLatin1Char('z')) || (c >= QLatin1Char('A') && c <= QLatin1Char('Z'))
                        || (c >= QLatin1Char('0') && c <= QLatin1Char('9')) || c == QLatin1Char('.') || c == QLatin1Char('_')
                        || c == QLatin1Char('-');
        const QChar use = ok ? c : QLatin1Char('-');
        if (use == QLatin1Char('-') && out.endsWith(QLatin1Char('-')))
            continue;
        out += use;
    }
    while (!out.isEmpty() && (out.startsWith(QLatin1Char('-')) || out.startsWith(QLatin1Char('.'))))
        out.remove(0, 1);
    while (!out.isEmpty() && (out.endsWith(QLatin1Char('-')) || out.endsWith(QLatin1Char('.'))))
        out.chop(1);
    return out.isEmpty() ? QStringLiteral("app") : out.left(100);
}

QString quoteExecArg(const QString &arg)
{
    QString q;
    for (const QChar c : arg) {
        if (c == QLatin1Char('"') || c == QLatin1Char('`') || c == QLatin1Char('$') || c == QLatin1Char('\\'))
            q += QLatin1Char('\\');
        q += c;
    }
    q.replace(QLatin1Char('%'), QStringLiteral("%%"));
    // the string-level escape: every backslash written twice
    q.replace(QLatin1Char('\\'), QStringLiteral("\\\\"));
    return QLatin1Char('"') + q + QLatin1Char('"');
}

namespace {

// Exec= without its first word (the program inside the AppImage), as written in the file.
QString execArguments(const QString &exec)
{
    const QString e = exec.trimmed();
    qsizetype i = 0;
    if (e.startsWith(QLatin1Char('"'))) {
        for (i = 1; i < e.size(); ++i) {
            if (e.at(i) == QLatin1Char('\\'))
                ++i;
            else if (e.at(i) == QLatin1Char('"'))
                break;
        }
        ++i;
    } else {
        while (i < e.size() && !e.at(i).isSpace())
            ++i;
    }
    return e.mid(i).trimmed();
}

QString escapeString(const QString &s)
{
    QString out = s;
    out.replace(QLatin1Char('\\'), QStringLiteral("\\\\"));
    out.replace(QLatin1Char('\n'), QStringLiteral("\\n"));
    return out;
}

} // namespace

QString makeLauncher(const QString &embeddedDesktop, const QString &appImagePath, const QString &iconPath)
{
    static const QRegularExpression kept(
        QStringLiteral("^(Name|GenericName|Comment|Keywords)(\\[[A-Za-z0-9_@.-]+\\])?$|^(Categories|Terminal|StartupWMClass|StartupNotify|X-AppImage-Version)$"));
    QStringList lines{QStringLiteral("[Desktop Entry]"), QStringLiteral("Type=Application")};
    QString exec;
    bool inEntry = false;
    for (const QString &raw : embeddedDesktop.split(QLatin1Char('\n'))) {
        const QString line = raw.trimmed();
        if (line.startsWith(QLatin1Char('['))) {
            inEntry = line == QLatin1String("[Desktop Entry]");
            continue;
        }
        const qsizetype eq = line.indexOf(QLatin1Char('='));
        if (!inEntry || eq <= 0 || line.startsWith(QLatin1Char('#')))
            continue;
        const QString key = line.left(eq).trimmed();
        const QString value = line.mid(eq + 1).trimmed();
        if (key == QLatin1String("Exec"))
            exec = value;
        else if (kept.match(key).hasMatch())
            lines << key + QLatin1Char('=') + value;
    }
    if (!lines.join(QLatin1Char('\n')).contains(QLatin1String("\nName=")))
        lines << QStringLiteral("Name=") + QFileInfo(appImagePath).completeBaseName();
    const QString args = execArguments(exec);
    lines << QStringLiteral("Exec=") + quoteExecArg(appImagePath) + (args.isEmpty() ? QString() : QLatin1Char(' ') + args);
    lines << QStringLiteral("TryExec=") + escapeString(appImagePath);
    lines << QStringLiteral("Icon=") + (iconPath.isEmpty() ? QStringLiteral("application-x-executable") : escapeString(iconPath));
    lines << QStringLiteral("X-RoninHub-AppImage=") + escapeString(appImagePath);
    return lines.join(QLatin1Char('\n')) + QLatin1Char('\n');
}

// Larger is better up to 512 px; the size is the biggest number in the path ("256x256", "logo_256").
static int iconScore(const QString &path)
{
    if (path.endsWith(QLatin1String(".svg")))
        return 1000;
    static const QRegularExpression number(QStringLiteral("(\\d+)"));
    int best = 1;
    for (auto it = number.globalMatch(path); it.hasNext();) {
        const int n = it.next().captured(1).toInt();
        if (n <= 512 && n > best)
            best = n;
    }
    return best;
}

QString debIconMember(const QStringList &paths, const QString &iconName, const QString &package)
{
    // Only "./" paths, as dpkg-deb lists them: a name from a hostile .deb could otherwise reach tar as an option.
    auto isImage = [](const QString &p) {
        return p.startsWith(QLatin1String("./")) && (p.endsWith(QLatin1String(".png")) || p.endsWith(QLatin1String(".svg")));
    };
    // a path in the launcher: that file
    if (iconName.startsWith(QLatin1Char('/'))) {
        const QString member = QLatin1Char('.') + iconName;
        return paths.contains(member) && isImage(member) ? member : QString();
    }
    auto pick = [](const QStringList &candidates) {
        QString best;
        for (const QString &c : candidates)
            if (best.isEmpty() || iconScore(c) > iconScore(best))
                best = c;
        return best;
    };
    // a theme name: the icon theme or pixmaps
    QStringList themed;
    if (!iconName.isEmpty())
        for (const QString &p : paths)
            if (isImage(p) && (p.startsWith(QLatin1String("./usr/share/icons/")) || p.startsWith(QLatin1String("./usr/share/pixmaps/")))
                && QFileInfo(p).completeBaseName() == iconName)
                themed << p;
    if (!themed.isEmpty())
        return pick(themed);
    // installed by its scripts from its own folder (Google Chrome: /opt/google/chrome/product_logo_256.png)
    const QString word = (iconName.isEmpty() ? package : iconName).section(QLatin1Char('-'), -1);
    if (word.isEmpty())
        return {};
    QStringList logos;
    for (const QString &p : paths) {
        const QString base = QFileInfo(p).fileName().toLower();
        if (isImage(p) && p.contains(word) && (base.contains(QLatin1String("logo")) || base.contains(QLatin1String("icon"))))
            logos << p;
    }
    return pick(logos);
}

QString sanitizedIconSuffix(const QByteArray &data)
{
    if (data.isEmpty() || data.size() > 512 * 1024)
        return {};
    if (data.startsWith(QByteArray("\x89PNG\r\n\x1a\n", 8))) {
        if (data.size() < 24 || data.mid(12, 4) != "IHDR")
            return {};
        const quint32 w = qFromBigEndian<quint32>(data.constData() + 16), h = qFromBigEndian<quint32>(data.constData() + 20);
        return w >= 1 && h >= 1 && w <= 1024 && h <= 1024 ? QStringLiteral("png") : QString();
    }
    const QByteArray text = data.toLower();
    const QByteArray head = text.left(4096).trimmed();
    if (!head.startsWith("<svg") && !(head.startsWith("<?xml") && head.contains("<svg")))
        return {};
    for (const char *bad : {"<script", "<foreignobject", "<!entity", "javascript:", "@import"})
        if (text.contains(bad))
            return {};
    // references only inside the file (href="#id", url(#id)); no event handlers
    static const QRegularExpression outside(QStringLiteral(R"((href\s*=\s*["']\s*[^#"'\s])|(url\(\s*["']?\s*[^#"'\s)])|(\son[a-z]+\s*=))"));
    if (outside.match(QString::fromUtf8(text)).hasMatch())
        return {};
    return QStringLiteral("svg");
}

bool refIconUrlAllowed(const QString &url)
{
    const QUrl u(url, QUrl::StrictMode);
    return u.isValid() && u.scheme() == QLatin1String("https") && !u.host().isEmpty();
}

QString keepIcon(const QByteArray &data, const QString &id)
{
    const QString ext = sanitizedIconSuffix(data);
    if (ext.isEmpty() || id.isEmpty() || id.contains(QLatin1Char('/')))
        return {};
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation) + QStringLiteral("/roninhub/files");
    QDir().mkpath(dir);
    for (const char *old : {".png", ".svg"})
        QFile::remove(dir + QLatin1Char('/') + id + QLatin1String(old));
    QFile f(dir + QLatin1Char('/') + id + QLatin1Char('.') + ext);
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate) || f.write(data) != data.size())
        return {};
    return f.fileName();
}

QString downgradedFrom(const QString &simulation, const QString &self)
{
    if (!simulation.contains(QLatin1String("will be DOWNGRADED")))
        return {};
    // "Inst bat [0.24.0] (0.23.0 /path/bat_0.23.0_amd64.deb)": the installed version in brackets
    static const QRegularExpression inst(QStringLiteral("^Inst (\\S+) \\[([^\\]]+)\\]"), QRegularExpression::MultilineOption);
    for (auto it = inst.globalMatch(simulation); it.hasNext();) {
        const auto m = it.next();
        if (m.captured(1) == self)
            return m.captured(2);
    }
    return {};
}
